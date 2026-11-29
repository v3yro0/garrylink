using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Text.Json;
using GLink.Hosting;
using GLink.Networking;

namespace GLink;

internal sealed class HostedProcess(string executable)
{
    private readonly object sync = new();
    private readonly Queue<string> log = new();
    private Process? child;
    private HostReady? ready;
    private string? probe;
    private long probeTime;
    public string? RecentProbe { get { lock (sync) return Environment.TickCount64 - probeTime < 90000 ? probe : null; } }
    private HostPlayers? players;
    private string? diagnostic;
    private string phase = "Stopped";

    public (string Phase, HostReady? Ready, HostPlayers? Players, string Log, string? Detail) Snapshot()
    {
        lock (sync)
        {
            if (child?.HasExited == true && phase == "Running")
                phase = $"Server exited ({child.ExitCode})";
            return (phase, phase == "Running" ? ready : null, phase == "Running" ? players : null,
                string.Join("\n", log), diagnostic);
        }
    }

    public async Task Start(HostStart configuration)
    {
        if (child is { HasExited: false }) throw new InvalidOperationException("A local GLink server is already active.");
        child?.Dispose();
        child = null;
        if (!File.Exists(executable)) throw new FileNotFoundException("Keep GLink.Server.exe next to GLink.exe.");

        // This catches common port conflicts before running the child. Its successful bind remains authoritative.
        var probe = new TcpListener(IPAddress.Any, configuration.Configuration.Port) { ExclusiveAddressUse = true };
        try { probe.Start(); }
        catch (SocketException ex) { throw new IOException($"TCP port {configuration.Configuration.Port} is already occupied or unavailable.", ex); }
        finally { probe.Stop(); }

        var startup = new TaskCompletionSource<HostReady>(TaskCreationOptions.RunContinuationsAsynchronously);
        var process = new Process
        {
            StartInfo = new ProcessStartInfo(executable)
            {
                WorkingDirectory = Path.GetDirectoryName(executable)!,
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardInput = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true
            },
            EnableRaisingEvents = true
        };
        process.StartInfo.ArgumentList.Add("--managed");
        process.OutputDataReceived += (_, update) => ReadOutput(update.Data, configuration, startup);
        process.ErrorDataReceived += (_, update) =>
        {
            if (update.Data is not null) Record(update.Data, true);
        };
        process.Exited += (_, _) => startup.TrySetException(new IOException("The server exited before reporting readiness."));
        lock (sync)
        {
            phase = "Starting";
            probe = null;
            ready = null;
            players = null;
            diagnostic = null;
            log.Clear();
        }

        try
        {
            process.Start();
            child = process;
            process.BeginOutputReadLine();
            process.BeginErrorReadLine();
            await process.StandardInput.WriteLineAsync(JsonSerializer.Serialize(configuration, Protocol.Json));
            await process.StandardInput.FlushAsync();
            var confirmed = await startup.Task.WaitAsync(TimeSpan.FromSeconds(20));
            if (process.HasExited) throw new IOException("The server exited during startup.");
            lock (sync) { ready = confirmed; phase = "Running"; }
        }
        catch (Exception ex)
        {
            if (child == process) await Stop();
            else process.Dispose();
            lock (sync) phase = "Start failed";
            throw new IOException(ex is TimeoutException ? "The server timed out before it reported readiness." : ex.Message, ex);
        }
    }

    public async Task Stop()
    {
        var process = child;
        if (process is null) return;
        var forced = false;
        try
        {
            if (!process.HasExited)
            {
                lock (sync) phase = "Stopping";
                try { process.StandardInput.Close(); }
                catch (IOException) { }
                try { await process.WaitForExitAsync().WaitAsync(TimeSpan.FromSeconds(8)); }
                catch (TimeoutException)
                {
                    if (!process.HasExited) { process.Kill(); forced = true; }
                    await process.WaitForExitAsync();
                }
            }
        }
        finally
        {
            child = null;
            process.Dispose();
            lock (sync)
            {
                ready = null;
                players = null;
                phase = forced ? "Stopped after shutdown timed out" : "Stopped";
            }
        }
    }

    private void ReadOutput(string? line, HostStart configuration, TaskCompletionSource<HostReady> startup)
    {
        if (line is null) return;
        try
        {
            if (line.StartsWith("GLINK_READY ", StringComparison.Ordinal))
            {
                var value = JsonSerializer.Deserialize<HostReady>(line.AsSpan(12), Protocol.Json);
                if (value?.Port == configuration.Configuration.Port && Protocol.IsToken(value.Fingerprint))
                    startup.TrySetResult(value);
                return;
            }
            if (line.StartsWith("GLINK_STATUS ", StringComparison.Ordinal))
            {
                var value = JsonSerializer.Deserialize<HostPlayers>(line.AsSpan(13), Protocol.Json);
                if (value?.Maximum == configuration.Configuration.MaxPlayers &&
                    value.Players >= 0 && value.Players <= value.Maximum)
                    lock (sync) players = value;
                return;
            }
            if (line.StartsWith("GLINK_REACHABILITY ", StringComparison.Ordinal))
            {
                lock (sync) { probe=line[19..Math.Min(260,line.Length)]; probeTime=Environment.TickCount64; }
                return;
            }
            Record(line, false);
        }
        catch (JsonException) { Record("Invalid status message from GLink.Server.exe.", true); }
    }

    private void Record(string line, bool isError)
    {
        lock (sync)
        {
            var safe = line.Length > 400 ? line[..400] : line;
            if (isError && (diagnostic is null || safe.Contains("bind", StringComparison.OrdinalIgnoreCase) ||
                safe.Contains("already in use", StringComparison.OrdinalIgnoreCase))) diagnostic = safe;
            log.Enqueue(safe);
            if (log.Count > 60) log.Dequeue();
        }
    }
}
