using System.Security.Cryptography;
using System.Text.Json;
using GLink.Hosting;
using GLink.Networking;

namespace GLink;

internal sealed class HostingWindow : Form
{
    private readonly GameInstallation game;
    private readonly HostProfile profile;
    private readonly HostedProcess server;
    private readonly FileStream leaseFile;
    private readonly Bitmap logo;
    private readonly string lease = Protocol.RandomToken();
    private readonly System.Windows.Forms.Timer timer = new() { Interval = 250 };
    private readonly Label status = new() { Dock = DockStyle.Fill };
    private readonly TextBox log = new() { Dock = DockStyle.Fill, Multiline = true, ReadOnly = true,
        ScrollBars = ScrollBars.Vertical, BorderStyle = BorderStyle.FixedSingle };
    private readonly GlassButton stop = new("Stop Server", 105);
    private HostConfiguration configuration;
    private string? lastRequest, error;
    private string notice = "Open Add Server in Garry's Mod to configure and start the server.";
    private string[] localAddresses = [];
    private long nextAddressScan;
    private string? networkDiagnostics;
    private bool busy, closing, allowClose;
    private readonly RequestBudget requests = new(6,10000);

    public HostingWindow(GameInstallation game, bool automatic = false)
    {
        this.game = game;
        profile = new HostProfile(game.Root, game.Data);
        configuration = profile.Read();
        try
        {
            leaseFile = new FileStream(Path.Combine(profile.Mailbox, "manager.lock"), FileMode.OpenOrCreate,
                FileAccess.ReadWrite, FileShare.None, 1, FileOptions.DeleteOnClose);
        }
        catch (IOException ex) { throw new IOException("Hosting Manager is already open for this game installation.", ex); }
        server = new HostedProcess(Path.Combine(AppContext.BaseDirectory, "GLink.Server.exe"));

        Text = "GLink Hosting Manager";
        ClientSize = new Size(570, 345);
        StartPosition = FormStartPosition.CenterScreen;
        if (automatic) WindowState = FormWindowState.Minimized;
        Font = new Font("Segoe UI", 9);
        ForeColor = GlassButton.Ink;
        BackColor = Color.FromArgb(227, 240, 249);
        using (var stream = typeof(HostingWindow).Assembly.GetManifestResourceStream("Payload/materials/glink/logo.png")!)
        using (var source = new Bitmap(stream))
            logo = new Bitmap(source);

        var layout = new TableLayoutPanel { Dock = DockStyle.Fill, Padding = new Padding(12), ColumnCount = 1, RowCount = 3 };
        layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 57));
        layout.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
        layout.RowStyles.Add(new RowStyle(SizeType.Absolute, 36));
        layout.Controls.Add(status, 0, 0);
        layout.Controls.Add(log, 0, 1);
        var tools = new FlowLayoutPanel { Dock = DockStyle.Fill };
        var minimize = new GlassButton("Minimize", 95);
        var showPassword = new GlassButton("Show password", 125);
        minimize.Click += (_, _) => WindowState = FormWindowState.Minimized;
        showPassword.Click += (_, _) =>
        {
            try
            {
                if (profile.HasPassword)
                    GlassChrome.Show(this, logo, "GLink session password", profile.Password(), false);
                else
                    SetPassword();
            }
            catch (Exception ex) when (ex is IOException or CryptographicException or UnauthorizedAccessException)
            { GlassChrome.Show(this, logo, "Cannot read password", ex.Message, false); }
        };
        stop.Click += async (_, _) => await Perform(new(lease, Protocol.RandomToken(), "stop", null),true);
        tools.Controls.AddRange([minimize, stop, showPassword]);
        layout.Controls.Add(tools, 0, 2);
        Controls.Add(layout);
        GlassChrome.Attach(this, logo, null);
        Shown += (_, _) =>
        {
            SaveConfigurationPreview();
            Publish();
            timer.Start();
        };
        bool managedInstall = File.Exists(Path.Combine(game.Target,"glink-install.json"));
        timer.Tick += async (_, _) =>
        {
            if (closing) return;
            if (managedInstall && !File.Exists(Path.Combine(game.Target,"glink-install.json"))) { Close(); return; }
            var request = ReadRequest();
            if (!busy && request is not null && request.Lease == lease &&
                request.Action is "stop" or "password" or "show" or "start" or "restart" &&
                requests.Accept(request.Id)) await Perform(request);
            Publish();
        };
        FormClosing += OnWindowClosing;
    }

    public static bool ActivateExisting(GameInstallation game)
    {
        var directory = Path.Combine(game.Data, "hosting");
        try
        {
            var path = Path.Combine(directory, "state.json");
            GameInstallation.SafePath(path);
            using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete);
            if (stream.Length > 64 * 1024) return false;
            var state = JsonSerializer.Deserialize<HostState>(stream, Protocol.Json);
            if (state is null || state.SecurityPolicy!=1 || !Protocol.IsToken(state.Lease) ||
                Math.Abs(DateTimeOffset.UtcNow.ToUnixTimeSeconds() - state.Time) > 5) return false;
            AtomicFile.Write(Path.Combine(directory, "request.json"), JsonSerializer.SerializeToUtf8Bytes(
                new HostRequest(state.Lease!, Protocol.RandomToken(), "show", null), Protocol.Json));
            return true;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException) { return false; }
    }

    private void SaveConfigurationPreview()
    {
        try { profile.PublishConfiguration(configuration); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }

    private HostRequest? ReadRequest()
    {
        return LocalIpc.Read<HostRequest>(Path.Combine(profile.Mailbox,"request.json"),8192);
    }

    private async Task Perform(HostRequest request,bool native = false)
    {
        if (busy || closing) return;
        busy = true;
        lastRequest = request.Id;
        error = null;
        Publish();
        try
        {
            if (request.Action == "stop")
            {
                if (!native && !await NativeApproval.Ask("Stop this GarryLink server?"))
                    throw new InvalidOperationException("Stopping the server was declined in Windows.");
                await server.Stop();
                LocalHostIdentity.Clear(game.Root);
                notice = "Server stopped.";
                return;
            }
            if (request.Action == "password")
            {
                notice = SetPassword() ? "Password saved for the next start." : "Password entry cancelled.";
                return;
            }
            if (request.Action == "show")
            {
                WindowState = FormWindowState.Normal;
                Activate();
                return;
            }
            if (request.Action is not ("start" or "restart") || request.Configuration is null)
                throw new InvalidOperationException("Invalid hosting action.");
            if (request.Configuration.Problem() is { } problem) throw new InvalidOperationException(problem);
            var chosen = request.Configuration;
            if (!await NativeApproval.Ask($"Allow GarryLink to {request.Action} this server?\n\n{chosen.Name}\n{chosen.Visibility} | TCP {chosen.Port} | {chosen.Map}\nMaximum players {chosen.MaxPlayers}"))
                throw new InvalidOperationException("Hosting was declined in Windows.");
            if (!profile.HasPassword) profile.SetPassword(Protocol.RandomToken());
            var password = profile.Password();
            if (!HostConfiguration.ValidPassword(password)) throw new InvalidOperationException("Set a valid session password.");
            if (request.Action == "restart") await server.Stop();
            var path = Path.Combine(game.Mod, "maps", chosen.Map + ".bsp");
            var hash = await Task.Run(() =>
            {
                LocalIpc.CheckPath(path);
                if (!File.Exists(path)) return Protocol.IsToken(request.MapSha256) ? request.MapSha256 : null;
                using var source = File.OpenRead(path);
                return Convert.ToHexString(SHA256.HashData(source)).ToLowerInvariant();
            });
            var key = Protocol.RandomToken();
            await server.Start(new HostStart(chosen, password, profile.Certificate, hash, key, File.Exists(path) ? path : null));
            var ready = server.Snapshot().Ready ?? throw new IOException("The server exited during startup.");
            try { LocalHostIdentity.Publish(game.Root, ready.Fingerprint,key); }
            catch { await server.Stop(); throw; }
            networkDiagnostics = chosen.Visibility == "Internet" ? await Task.Run(HostProfile.NetworkDiagnostics) : null;
            configuration = chosen;
            profile.Save(chosen);
            SaveConfigurationPreview();
            notice = chosen.Visibility == "Internet" ?
                "Internet reachability unverified. Public listings require a configured directory, publisher credential and reachable address." :
                "Check the server console for LAN discovery status. Remote reachability depends on the local network.";
        }
        catch (Exception ex) when (ex is IOException or InvalidOperationException or UnauthorizedAccessException or
            CryptographicException or System.ComponentModel.Win32Exception)
        {
            error = ex.Message;
        }
        finally { busy = false; Publish(); }
    }

    private bool SetPassword()
    {
        using var dialog = new Form
        {
            Text = "GLink session password", ClientSize = new Size(430, 167), Font = Font,
            ForeColor = ForeColor, BackColor = BackColor, StartPosition = FormStartPosition.CenterScreen, TopMost = true,
            ShowInTaskbar = false
        };
        var body = new TableLayoutPanel { Dock = DockStyle.Fill, Padding = new Padding(12), ColumnCount = 1, RowCount = 3 };
        body.RowStyles.Add(new RowStyle(SizeType.Absolute, 27));
        body.RowStyles.Add(new RowStyle(SizeType.Percent, 100));
        body.RowStyles.Add(new RowStyle(SizeType.Absolute, 35));
        var caption = new Label { Text = "Session password (12–256 characters)", AutoSize = true };
        var input = new TextBox { UseSystemPasswordChar = true, Dock = DockStyle.Top, MaxLength = 256,
            AccessibleName = "Session password" };
        var cancel = new GlassButton("Cancel", 85) { DialogResult = DialogResult.Cancel };
        var save = new GlassButton("Save Password", 130, true) { DialogResult = DialogResult.OK, Enabled = false };
        input.TextChanged += (_, _) => save.Enabled = HostConfiguration.ValidPassword(input.Text);
        var actions = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.RightToLeft };
        actions.Controls.AddRange([cancel, save]);
        body.Controls.Add(caption, 0, 0);
        body.Controls.Add(input, 0, 1);
        body.Controls.Add(actions, 0, 2);
        dialog.Controls.Add(body);
        dialog.ActiveControl = input;
        dialog.AcceptButton = save;
        dialog.CancelButton = cancel;
        GlassChrome.Attach(dialog, logo, null);
        if (dialog.ShowDialog(this) != DialogResult.OK) return false;
        profile.SetPassword(input.Text);
        return true;
    }

    private void Publish()
    {
        if (allowClose) return;
        var child = server.Snapshot();
        if (child.Ready is not null && Environment.TickCount64 >= nextAddressScan)
        {
            localAddresses = HostProfile.Addresses();
            nextAddressScan = Environment.TickCount64 + 10_000;
        }
        var addresses = child.Ready is null ? [] : localAddresses;
        var reachability = child.Ready is null ? null : server.RecentProbe;
        status.Text = child.Ready is null ? child.Phase + "\n" + (error ?? notice) :
            $"{child.Phase} | {addresses[0]}:{child.Ready.Port} | Players {child.Players?.Players.ToString() ?? "—"}/{configuration.MaxPlayers}\n{error ?? reachability ?? notice}";
        if (child.Players?.Roster is { Length: > 0 } roster)
            status.Text += "\n" + string.Join(", ", roster.Select(player => player.Nickname));
        stop.Enabled = !busy && child.Ready is not null;
        var windowsLog = child.Log.Replace("\n", Environment.NewLine);
        if (log.Text != windowsLog)
        {
            log.Text = windowsLog;
            log.SelectionStart = log.TextLength;
            log.ScrollToCaret();
        }
        var state = new
        {
            lease, securityPolicy=1, time = DateTimeOffset.UtcNow.ToUnixTimeSeconds(), config = configuration,
            phase = child.Phase, port = child.Ready?.Port, fingerprint = child.Ready?.Fingerprint,
            players = child.Players?.Players, roster = child.Players?.Roster, addresses, log = child.Log, detail = child.Detail,
            passwordSet = profile.HasPassword, busy, lastRequest, error, notice, reachability, networkDiagnostics
        };
        try { LocalIpc.CheckPath(profile.Mailbox); AtomicFile.Write(Path.Combine(profile.Mailbox, "state.json"), JsonSerializer.SerializeToUtf8Bytes(state, Protocol.Json)); }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
    }

    private async void OnWindowClosing(object? sender, FormClosingEventArgs e)
    {
        if (allowClose) return;
        e.Cancel = true;
        if (closing || busy) return;
        closing = true;
        timer.Stop();
        try { await server.Stop(); }
        finally
        {
            allowClose = true;
            try { LocalHostIdentity.Clear(game.Root); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
            try { File.Delete(Path.Combine(profile.Mailbox, "state.json")); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
            leaseFile.Dispose();
            timer.Dispose();
            logo.Dispose();
            Close();
        }
    }

    private sealed record HostState(string? Lease, long Time, int SecurityPolicy);
    private sealed record HostRequest(string Lease, string Id, string Action, HostConfiguration? Configuration, string? MapSha256 = null);
}
