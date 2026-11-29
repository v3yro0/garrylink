using System.Diagnostics;
using System.Text.Json;
using GLink.Networking;
using GLink.Hosting;

namespace GLink.Bridge;

internal sealed class Mailbox(string directory)
{
    private readonly string requestPath = Path.Combine(directory, "request.json");
    private readonly string statePath = Path.Combine(directory, "state.json");
    private readonly string lease = Protocol.RandomToken();
    private readonly string installManifest = Path.GetFullPath(Path.Combine(directory,"..","..","..","addons","glink","glink-install.json"));
    private RemoteSession? remote;
    private Process? gameProcess;

    private Process? FindGame()
    {
        var root = Path.GetFullPath(Path.Combine(directory, "..", "..", "..", "..")) + Path.DirectorySeparatorChar;
        foreach (var name in new[] { "gmod", "gmod_win64", "hl2" })
        foreach (var process in Process.GetProcessesByName(name))
        {
            try
            {
                if (process.MainModule?.FileName.StartsWith(root, OperatingSystem.IsWindows() ?
                    StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal) == true) return process;
            }
            catch (Exception ex) when (ex is InvalidOperationException or System.ComponentModel.Win32Exception or NotSupportedException) { }
            process.Dispose();
        }
        return null;
    }
    private Discovery browser = null!;
    private string? expectedPin;
    private bool allowLanTrust;
    private string? trustKey;
    private string[] interfaces = [];
    private long nextScan;
    private LocalState state = new("", "idle");
    private readonly RequestBudget requestBudget = new(10,10000);
    private long lastPoll;
    private bool reconnect;
    private int failedPolls;
    private bool reportedWriteFailure;
    private string? nativeHostProof;
    private CancellationTokenSource? worldStop;
    private Task? worldTask;

    public async Task Run(CancellationToken stopping)
    {
        using var discoveryStop = CancellationTokenSource.CreateLinkedTokenSource(stopping);
        browser = new Discovery(directory, lease);
        var discovery = browser.Run(discoveryStop.Token);
        try
        {
            var managedInstall=File.Exists(installManifest);
            while (!stopping.IsCancellationRequested && (!managedInstall || File.Exists(installManifest)))
            {
                if (gameProcess?.HasExited == true)
                {
                    await ClearRemote();
                    state = new("", "idle");
                }
                var command = ReadRequest();
                if (command is not null && command.Lease == lease && Allowed(command) && requestBudget.Accept(command.Id))
                {
                    try { await Apply(command, stopping); }
                    catch (Exception ex) when (!stopping.IsCancellationRequested &&
                        ex is IOException or UnauthorizedAccessException or HttpRequestException or JsonException or InvalidOperationException
                            or ArgumentException or OperationCanceledException)
                    {
                        var stage = remote?.Stage ?? (command.Action is "begin" or "test" ? "certificate" : state.Stage);
                        var presented = stage == "certificate" ? remote?.PresentedPin : null;
                        var reason = stage == "certificate" ? remote?.CertificateError : null;
                        var review = command.Action is "test" or "begin" && allowLanTrust &&
                            (remote?.LanPeer == true || remote?.SystemTrusted == true) && presented is not null && presented != expectedPin;
                        if (remote?.Connected == true)
                            state = state with { Id=command.Id!, Error=SafeError(ex,stage) };
                        else
                        {
                            await ClearRemote();
                            state = new(command.Id!, "error", Error: reason ?? SafeError(ex, stage), Stage: stage,
                                PresentedPin: presented, ExpectedPin: expectedPin, CanReview: review);
                        }
                    }
                }
                else if (remote?.Connected == true && Stopwatch.GetElapsedTime(lastPoll).TotalSeconds >= 2)
                {
                    lastPoll = Stopwatch.GetTimestamp();
                    try
                    {
                        var (status, ping) = await remote.Poll(stopping);
                        failedPolls = 0;
                        state = state with { Status = status, PingMs = ping, Reconnecting = false };
                    }
                    catch (Exception ex) when (!stopping.IsCancellationRequested && reconnect && failedPolls < 3 &&
                        ex is HttpRequestException or OperationCanceledException)
                    {
                        failedPolls++;
                        state = state with { Reconnecting = true };
                    }
                    catch (Exception ex) when (!stopping.IsCancellationRequested &&
                        ex is IOException or HttpRequestException or JsonException or InvalidOperationException or OperationCanceledException)
                    {
                        await ClearRemote();
                        state = state with { Phase = "error", Error = SafeError(ex), Status = null, PingMs = null, Reconnecting = false };
                    }
                }
                WriteState();
                await Task.Delay(250, stopping);
            }
        }
        finally
        {
            discoveryStop.Cancel();
            await ClearRemote();
            try { await discovery; }
            catch (OperationCanceledException) when (discoveryStop.IsCancellationRequested) { }
        }
    }

    private async Task Apply(LocalRequest request, CancellationToken stopping)
    {
        switch (request.Action)
        {
            case "begin":
            case "test":
                if (remote?.Connected == true) throw new InvalidOperationException("Leave the current session before connecting.");
                expectedPin = null;
                var endpoint = $"{request.Host?.Trim('[', ']').ToLowerInvariant()}:{request.Port}";
                var identity = "direct|" + endpoint;
                var manual = Protocol.NormalizeFingerprint(request.Pin);
                var isPublic = request.ListingId is not null;
                string? directoryPin = null;
                if (isPublic)
                {
                    var listing = browser.Resolve(request.Origin ?? "", request.ListingId!, request.Host, request.Port);
                    directoryPin = Protocol.NormalizeFingerprint(listing.Fingerprint);
                    identity = "directory|" + new Uri(request.Origin!).GetLeftPart(UriPartial.Authority) + "|" + request.ListingId;
                    if (manual is not null && manual != directoryPin)
                        throw new InvalidOperationException("The supplied pin conflicts with the authenticated directory listing.");
                }
                var store = new TrustedIdentity(directory, identity);
                var saved = store.Read();
                if (request.LocalIdentity && (request.Host != "127.0.0.1" || manual is null || isPublic ||
                    !IsManagedCertificate(request.Port, manual)))
                    throw new InvalidOperationException("The local Hosting Manager no longer confirms this port and certificate.");
                var reviewed = request.RetryOf is not null && request.RetryOf == state.Id && state.CanReview &&
                    trustKey == identity && manual is not null && state.PresentedPin == manual;
                if (request.RetryOf is not null && !reviewed)
                    throw new InvalidOperationException("Certificate review expired. Connect again.");
                trustKey = identity;
                allowLanTrust = !isPublic && !request.LocalIdentity;
                if (isPublic && saved is not null && saved != directoryPin)
                {
                    if (directoryPin is null) throw new InvalidOperationException("The directory removed this server's trusted identity.");
                    if (!reviewed)
                    {
                        state = new(request.Id!, "error", Error: "The authenticated directory reports a changed server certificate.",
                            Stage: "certificate", ExpectedPin: saved, PresentedPin: directoryPin, CanReview: true);
                        break;
                    }
                }
                expectedPin = isPublic ? directoryPin : reviewed || request.LocalIdentity ? manual : saved ?? manual;
                if (!isPublic && !reviewed && !request.LocalIdentity && saved is not null && manual is not null && manual != saved)
                {
                    state = new(request.Id!, "error", Error: "The fingerprint you entered differs from the remembered identity.",
                        Stage: "certificate", ExpectedPin: saved, PresentedPin: manual, CanReview: true);
                    break;
                }
                string fingerprint = expectedPin is null ? "Windows certificate validation (or a separate identity review)." : expectedPin;
                var approval = $"Allow GarryLink to {(request.Action=="test" ? "test" : "connect to")} this server?\n\n{endpoint}\n\nExpected TLS identity\n{fingerprint}";
                if (reviewed) approval += "\n\nThis action accepts the certificate under review.\nPrevious expected identity: "+(state.ExpectedPin ?? "none");
                var approved = NativeApproval.Ask(approval,stopping);
                if (!await ReportProgress(request.Id!,approved,stopping,"approval"))
                    throw new InvalidOperationException("Connection was declined in the Windows approval dialog.");
                await ClearRemote();
                remote = new RemoteSession(request.Host, request.Port, expectedPin, request.Adapter);
                var (challenge, latency) = await ReportProgress(request.Id!, remote.Begin(stopping), stopping);
                if (request.Action=="begin" && request.LocalIdentity && OperatingSystem.IsWindows())
                    nativeHostProof=LocalHostIdentity.Proof(GameRoot,expectedPin!,challenge.Nonce);
                if (!request.LocalIdentity && expectedPin is not null && expectedPin != store.Read()) store.Save(expectedPin);
                if (request.Action == "test")
                {
                    await ClearRemote();
                    state = new(request.Id!, "tested", Challenge: challenge, PingMs: latency);
                }
                else state = new(request.Id!, "challenge", Challenge: challenge, PingMs: latency);
                reconnect = request.Reconnect;
                failedPolls = 0;
                break;
            case "join":
                if (remote is null || state.Phase != "challenge" || request.Parent != state.Id)
                    throw new InvalidOperationException("The connection challenge is stale. Connect again.");
                if (!Protocol.IsNickname(request.Nickname) || (request.Proof is not null && !Protocol.IsToken(request.Proof)))
                    throw new InvalidOperationException("Invalid nickname or authentication proof.");
                var ping = state.PingMs;
                var proof=nativeHostProof ?? request.Proof;
                nativeHostProof=null;
                var joined = await ReportProgress(request.Id!, remote.Join(request.Nickname!, proof, stopping), stopping);
                gameProcess = FindGame();
                lastPoll = Stopwatch.GetTimestamp();
                state = new(request.Id!, "connected", Status: joined.Status, SessionId: joined.SessionId,
                    PingMs: ping, Stage: "initializing", HostSimulation: joined.HostSimulation);
                if (joined.Status.WorldMap is { } map)
                {
                    worldStop = CancellationTokenSource.CreateLinkedTokenSource(stopping);
                    worldTask = new WorldPump(directory, joined.SessionId, map, remote, joined.Status.WorldPolling).Run(worldStop.Token);
                }
                break;
            case "chat":
                if (remote?.Connected != true || !Protocol.IsChat(request.Text))
                    throw new InvalidOperationException("Chat requires an active session and a valid message.");
                try
                {
                    var preview=string.Concat(request.Text!.Select(c => char.GetUnicodeCategory(c)==System.Globalization.UnicodeCategory.Format ?
                        $"\\u{(int)c:X4}" : c.ToString()));
                    if (!await AwaitSensitive("Send this message to the connected GarryLink server?\n\n"+preview,stopping))
                        throw new InvalidOperationException("Chat was declined in Windows.");
                    var roster = await remote.Chat(request.Text!, stopping);
                    state = state with { Id = request.Id!, Status = roster, Error = null, Reconnecting = false };
                }
                catch (Exception ex) when (!stopping.IsCancellationRequested &&
                    ex is IOException or HttpRequestException or JsonException or InvalidOperationException or OperationCanceledException)
                {
                    state = state with { Id = request.Id!, Error = SafeError(ex) };
                }
                break;
            case "disconnect":
                await ClearRemote();
                state = new(request.Id!, "idle");
                break;
            case "content":
            case "workshop":
                try
                {
                    if (remote?.Connected != true) throw new InvalidOperationException("Connect to a server before approving downloads.");
                    if (request.Action == "workshop")
                    {
                        if (!await AwaitSensitive("Allow the official GarryLink AddonShare flow to install Steam Workshop item " +
                            request.Text + "?\n\nOnly verified content archives are accepted.",stopping))
                            throw new InvalidOperationException("Workshop content was declined in Windows.");
                        state = state with {Id=request.Id!,Error=null};
                        break;
                    }
                    if (remote?.Connected != true || state.Status?.Content is not { } manifest ||
                        !string.Equals(manifest.Sha256,request.Text,StringComparison.OrdinalIgnoreCase))
                        throw new InvalidOperationException("The active host did not offer this archive.");
                    if (!await AwaitSensitive($"Download and validate this archive from the connected host?\n\nSHA-256 {manifest.Sha256}\nSize {manifest.Bytes:N0} bytes",stopping))
                        throw new InvalidOperationException("Host content was declined in Windows.");
                    var data = await remote.Download(manifest,stopping);
                    LocalIpc.CheckPath(directory);
                    AtomicFile.Write(Path.Combine(directory, "content-" + manifest.Sha256.ToLowerInvariant() + ".dat"),data);
                    state = state with { Id=request.Id!, Error=null };
                }
                catch (Exception ex) when (!stopping.IsCancellationRequested &&
                    ex is IOException or UnauthorizedAccessException or HttpRequestException or InvalidOperationException or OperationCanceledException)
                {
                    state = state with { Id=request.Id!, Error=SafeError(ex) };
                }
                break;
            default:
                throw new InvalidOperationException("Unsupported local action.");
        }
    }

    private async Task<bool> AwaitSensitive(string detail,CancellationToken stop)
    {
        var confirmation=NativeApproval.Ask(detail,stop);
        while (!confirmation.IsCompleted)
        {
            stop.ThrowIfCancellationRequested();
            WriteState();
            if (remote?.Connected==true && Stopwatch.GetElapsedTime(lastPoll).TotalSeconds>=2)
            {
                lastPoll=Stopwatch.GetTimestamp();
                try { await remote.Poll(stop); }
                catch (Exception ex) when (!stop.IsCancellationRequested && ex is IOException or HttpRequestException or OperationCanceledException) { }
            }
            await Task.WhenAny(confirmation,Task.Delay(250,stop));
        }
        return await confirmation;
    }

    private bool IsManagedCertificate(int port, string pin)
    {
        var path = Path.Combine(directory, "..", "hosting", "state.json");
        LocalIpc.CheckPath(path);
        using var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
        if (file.Length > 131072) return false;
        var status = JsonSerializer.Deserialize<ManagerState>(file, Protocol.Json);
        return status is { Phase: "Running" } && status.Port == port &&
            Math.Abs(DateTimeOffset.UtcNow.ToUnixTimeSeconds() - (double)status.Time) <= 5 &&
            string.Equals(status.Fingerprint, pin, StringComparison.OrdinalIgnoreCase) &&
            OperatingSystem.IsWindows() && LocalHostIdentity.Matches(GameRoot,pin);
    }

    private string GameRoot => Path.GetFullPath(Path.Combine(directory,"..","..","..",".."));

    private sealed record ManagerState(string? Phase, int? Port, string? Fingerprint, long Time);

    private async Task<T> ReportProgress<T>(string id, Task<T> operation, CancellationToken stopping, string? stage = null)
    {
        while (!operation.IsCompleted)
        {
            stopping.ThrowIfCancellationRequested();
            state = new(id, "progress", Stage: stage ?? remote!.Stage);
            WriteState();
            await Task.WhenAny(operation, Task.Delay(200, stopping));
        }
        return await operation;
    }

    private async Task ClearRemote()
    {
        nativeHostProof=null;
        gameProcess?.Dispose();
        gameProcess = null;
        if (remote is null) return;
        if (worldStop is not null)
        {
            worldStop.Cancel();
            try { await worldTask!; }
            catch (OperationCanceledException) when (worldStop.IsCancellationRequested) { }
            worldStop.Dispose();
            worldStop = null;
            worldTask = null;
        }
        using (remote)
        {
            try { await remote.Leave(); }
            catch (Exception ex) when (ex is IOException or HttpRequestException or OperationCanceledException) { }
        }
        remote = null;
    }

    private LocalRequest? ReadRequest() => LocalIpc.Read<LocalRequest>(requestPath,8192);

    private static bool Allowed(LocalRequest request) => request.Action switch
    {
        "begin" or "test" => request.Port is >=1 and <=65535 &&
            Protocol.IsHost(request.Host?.Trim('[',']')) && request.Pin?.Length is null or <=128 &&
            request.Origin?.Length is null or <=512 && request.Adapter?.Length is null or <=45 &&
            (request.RetryOf is null || Protocol.IsToken(request.RetryOf)) &&
            (request.ListingId is null || Protocol.IsToken(request.ListingId)),
        "join" => Protocol.IsToken(request.Parent) && Protocol.IsNickname(request.Nickname) &&
            (request.Proof is null || Protocol.IsToken(request.Proof)),
        "chat" => Protocol.IsChat(request.Text),
        "disconnect" => true,
        "content" => Protocol.IsToken(request.Text),
        "workshop" => request.Text is {Length:>=1 and <=20} && request.Text[0]!='0' && request.Text.All(char.IsAsciiDigit),
        _ => false
    };

    private void WriteState()
    {
        var temp = statePath + "." + Guid.NewGuid().ToString("N") + ".pending";
        if (Environment.TickCount64 >= nextScan)
        {
            nextScan = Environment.TickCount64 + 10000;
            try { interfaces = Discovery.Interfaces(); }
            catch (System.Net.NetworkInformation.NetworkInformationException) { interfaces = []; }
        }
        var envelope = new { lease, tlsPolicy = 2, worldPolicy = 2, securityPolicy = 1, interfaces, time = DateTimeOffset.UtcNow.ToUnixTimeSeconds(), state };
        var bytes = JsonSerializer.SerializeToUtf8Bytes(envelope, Protocol.Json);
        try
        {
            LocalIpc.CheckPath(directory);
            using (var file = new FileStream(temp, FileMode.CreateNew)) file.Write(bytes);
            File.Move(temp, statePath, true);
            reportedWriteFailure = false;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            // GMod may hold the previous state file open during a read on Windows.
            if (!reportedWriteFailure) Console.Error.WriteLine("Mailbox state write postponed: " + ex.Message);
            reportedWriteFailure = true;
        }
        finally
        {
            try { File.Delete(temp); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        }
    }

    private static string SafeError(Exception ex, string? stage = null) => ex switch
    {
        OperationCanceledException when stage == "connecting" =>
            "The TCP connection timed out. Check the selected IP address, TCP port, firewall and network isolation.",
        OperationCanceledException when stage == "certificate" => "TCP connected, but the TLS handshake timed out.",
        OperationCanceledException => "The server stopped responding during " + (stage switch
        {
            "authenticating" => "session authentication.",
            "challenge" => "the GLink challenge.",
            "initializing" => "session initialization.",
            _ => "the request."
        }),
        HttpRequestException { HttpRequestError: HttpRequestError.NameResolutionError } => "The host name could not be resolved.",
        HttpRequestException { InnerException: System.Net.Sockets.SocketException socket } when stage == "connecting" =>
            $"TCP connection failed ({socket.SocketErrorCode}). Check the address, hosting port and firewall.",
        HttpRequestException when stage == "certificate" =>
            "TLS negotiation failed before the peer certificate could be verified.",
        HttpRequestException when stage == "connecting" => "Could not open TCP to the selected IP address and port.",
        HttpRequestException => "The HTTPS connection was interrupted.",
        JsonException => "The remote endpoint returned invalid protocol data.",
        _ => ex.Message
    };

    private sealed record LocalRequest(string? Id, string? Lease, string? Action, string? Host, int Port,
        string? Pin, string? Parent, string? Nickname, string? Proof, bool Reconnect, string? Text, string? Adapter = null, string? Origin = null, string? ListingId = null, string? RetryOf = null, bool LocalIdentity = false);
    private sealed record LocalState(string Id, string Phase, Challenge? Challenge = null, SessionStatus? Status = null,
        string? SessionId = null, int? PingMs = null, string? Error = null, bool Reconnecting = false, string? Stage = null, string? PresentedPin = null, string? ExpectedPin = null,
        bool CanReview = false, bool HostSimulation = false);
}
