# Networking feasibility

Single-player Garry's Mod runs separate server and client Lua realms. The server runs simulation and physics, while the client renders and handles prediction. GLua's `net` API communicates between peers in an engine session. It doesn't give an ordinary addon a transport to an independent IP endpoint. [Facepunch realms](https://wiki.facepunch.com/gmod/States) · [Facepunch net API](https://wiki.facepunch.com/gmod/net)

GLua HTTP is asynchronous and provides a viable discovery path to a public HTTPS directory. The game restricts private destinations. Facepunch documents its private HTTP opt-in for dedicated servers only, so stock client HTTP cannot be the LAN, Hamachi or Radmin transport. It is also a poor fit for high-frequency movement updates. [Facepunch HTTP API](https://wiki.facepunch.com/gmod/Global.HTTP)

GLink now uses a separate companion for the independent HTTPS session protocol. GLua and the companion exchange bounded JSON messages in `garrysmod/data/glink/bridge`. GLua sends a challenge proof computed in memory. The companion holds remote bearer tokens in memory and validates either the server's trusted certificate or its supplied SHA-256 fingerprint. The local mailbox is writable by local addon code. Run the bridge in a game profile with trusted addons.

## Local test endpoint

The development server binds to loopback and generates a temporary TLS certificate. Run each executable in a separate console:

```powershell
$env:GLINK_SESSION_PASSWORD = '<development test password>'
& .\GLink.Server.exe --dev
& .\GLink.Bridge.exe 'C:\Path\To\GarrysMod'
```

In GLink, use `127.0.0.1`, port `27020`, the test password, and confirm the first-use certificate prompt or supply the printed SHA-256 fingerprint. The default endpoint only accepts traffic from the same computer.

To run automated protocol checks against this development endpoint from the repository:

```powershell
dotnet run --project testing/TestBot/GLink.TestBot.csproj -c Release -- https://127.0.0.1:27020/ '<printed SHA-256 fingerprint>'
```

Windows GUI users can configure a server with [Hosting Manager](hosting.md). For a headless Windows server, `GLink.Server.exe` defaults to loopback and generates a protected persistent TLS certificate. It prints a fresh strong password to its own console if one was omitted. Set `GLINK_BIND` and `GLINK_PORT` to customize the listener. Explicit certificates (`GLINK_CERTIFICATE` and optional `GLINK_CERTIFICATE_PASSWORD`) and passwords (`GLINK_SESSION_PASSWORD`, at least 12 characters) remain supported. Set `GLINK_LAN=1` to enable discovery, `GLINK_SERVER_NAME` to set the display name, or `GLINK_MAP` and `GLINK_MAP_SHA256` together to publish a BSP checksum. Clients need a route to the configured listener.

The bridge can retry transient interruptions while the GLink session token remains valid. Expired sessions require fresh GLink authorization. The latency graph measures HTTPS request round trips. World updates carry input axes, view yaw and bounded actions. The server sends authoritative snapshots back through the bridge. [Shared world setup](hosting.md)
