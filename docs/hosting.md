# Gameplay hosts and discovery

GLink Server runs the shared simulation. It issues its own authorized HTTPS sessions for the world, chat and presence. The server needs only GLink Server and its TLS certificate. Players use their normal Garry's Mod installations to open a local map and render the shared state over it.

## Set up a gameplay host

1. Run **Connect to Garry's Mod** or **Update** in GLink setup to install the per-user launcher.
2. Press **Right Shift** in Garry's Mod, then choose **Add Server** from Home, LAN, or Internet. Set the name, description, port, capacity, map and visibility. **Start Server** starts Hosting Manager as needed. **Set session password** opens a masked Windows prompt. GLink generates and stores a password on the first start if you leave it unset.
3. Start the server and wait for **Running**. The host game joins through an authenticated loopback session. Select **Dedicated hosting** first to run the server without joining. The panel shows the assigned local IP addresses, port, real session count, TLS fingerprint and console output. Restart applies the form's current values. Cancel closes the form. Stop Server or closing Hosting Manager shuts down the child process.
4. Share the session password with invited players. LAN players can discover the host or enter its address. Use **Open Hosting Manager** in setup, then **Show password** to retrieve the generated password. Direct Connect uses the active local manager's fingerprint when you connect to your own host.
5. Join from a single-player game. GLink verifies the host BSP when a digest is available, loads the selected map if necessary and enters the shared world. Move with WASD and jump with Space. Use the normal Sandbox Q menu to spawn props. The optional commands `glink_prop_spawn` and `glink_prop_push` can be bound to free keys. Press **Right Shift** and use **Leave shared world** to return to the local view.

Hosting Manager saves the confirmed configuration per installation. Windows protects both the password and the generated TLS private key under the current account. Restart reuses the certificate until it is due for renewal. The Bridge stores confirmed peer identities under the current Windows account, outside the game data directory. A certificate change requires review before reconnecting. Verify an unexpected change with the host before accepting it.

Each game runs its native movement and local Sandbox physics. The server validates owner snapshots, assigns shared prop IDs, and distributes the current state to participants. Clients render the other participants and their props. Each owner can publish six basic Sandbox physics props, with 48 shared props per server. Physgun handling and collision simulation run in the owner’s game. Remote props are visual replicas. Use `glink_status` for roster, latency, snapshot frequency, frame time and replica count.

Aim the Physgun at a remote prop or spawned ragdoll and hold primary fire. Hold Use while moving the mouse to rotate it and press secondary fire while holding it to request freezing. Press Reload while aiming at it to unfreeze. The server grants one controller at a time. The owner’s game applies the approved movement and continues simulating collisions. Control ends on release, timeout, deletion or disconnect.

### Serve a host content pack

Set `GLINK_CONTENT_GMA` to an explicitly prepared content-only GMA v3 archive up to 16 MiB in the environment inherited by Hosting Manager or the standalone server. Set `GLINK_CONTENT_HAS_MAP=1` if it includes the selected BSP. The **Addons** page offers the archive to authenticated participants. Each player can approve it independently. The Bridge checks the advertised SHA-256 and the game checks the archive allowlist and file checksums before mounting. Content policy and supported file types are described in the compatibility guide.

To share loose content, set `GLINK_CONTENT_ROOT` to an export directory containing Source-relative `models/`, `materials/`, `sound/` and `maps/` files. The server packages the directory automatically. Export only files you intend to share. The server rejects executable files, linked paths, duplicate case-insensitive paths and archives over 16 MiB. GLink resolves declared Workshop dependencies through Steam, lists the required packs for approval, then retrieves dependencies before the requested item.

### Collision and shared NPCs

Hosting Manager loads the matching physical BSP from the game’s `garrysmod/maps` directory when present. A standalone server can set `GLINK_WORLD_BSP` alongside `GLINK_MAP` and `GLINK_MAP_SHA256`. The server verifies the BSP digest before using world brushes to limit weapon traces.

With a collision BSP loaded, any participant can spawn a Zombie, Fast Zombie or Headcrab from the Q menu. The server selects a visible target, advances the NPC and applies melee damage. Clients render the same NPC state. This simulation covers the supported Q-menu NPCs and static world brushes. Source navigation graphs, map-scripted NPCs, moving BSP submodels and displacement meshes are outside the simulation.

## LAN

Select **LAN** in Add Server to answer local IPv4 discovery on UDP port 27021. On the client, open **LAN**, click **Refresh** and approve the Windows dialog. The list uses the actual local responder and measures discovery delay over UDP. The [headless server](networking.md) can also publish LAN discovery.

IPv4 broadcast usually stays within the local subnet. Use **Direct Connect** across routed networks and VPNs that don't carry broadcast. LAN replies are discovery hints. Direct Connect checks the live TLS certificate before sending an authorization proof. On first use, a private peer with a self-signed certificate prompts for confirmation. First-use trust depends on recognizing the host and trusting the local network. An optional fingerprint from a trusted channel can authenticate that first connection independently.

LAN discovery uses UDP 27021. Sessions use HTTPS on the configured TCP hosting port. If a discovered server times out, use **Test Connection** and **Copy Diagnostic Report**. TCP failures point to address, routing, firewall or network isolation. TLS failures point to the handshake or certificate verification.

## Public directory

Choose **Internet** when hosting. The server starts locally even when the directory is offline. Automatic registration sends a heartbeat every 30 seconds. The master connects back to the observed numeric IP and hosting port, verifies the TLS leaf, and checks a fresh challenge using the publisher credential. Only a successful probe creates a self-registered listing. Listings expire after 90 seconds. Hosting Manager shows the last probe, active Windows firewall profiles and NAT guidance. A successful probe from a loopback directory verifies only the local route.

### Deploy the master

1. Use a public host with Node.js supporting `node:sqlite` and partial TLS trust chains. The integration fixture used Node 27. Expose the HTTPS listener directly so the master sees each publisher’s actual socket address. A forwarding proxy changes that address.
2. Set `GLINK_MASTER_BIND` to the public interface, `GLINK_MASTER_PORT` to the HTTPS port, `GLINK_MASTER_CERT` and `GLINK_MASTER_KEY` to PEM paths, and `GLINK_MASTER_DB` to a writable SQLite path. Keep the private key outside the release folder.
3. Set `GLINK_MASTER_SELF_REGISTER=1` and run `node master/server.mjs`. For the legacy pre-authorized heartbeat route, supply distinct 64-hex publisher credentials in `GLINK_MASTER_TOKENS`. Those listings authenticate the publisher. Only the self-registration route verifies inbound reachability.
4. After the deployment is reachable, the repository owner can publish `directory.json` in the root of the official repository’s main branch. The file contains an `origin` field with the actual HTTPS origin and optionally a `pin` field with the directory leaf SHA-256. The shipped build contains the repository metadata location. No production server address was available during testing.
5. Players can leave the directory field blank. Bridge reads the repository metadata over standard HTTPS. Operators can override it through `GLINK_DIRECTORY_URL` and optionally `GLINK_DIRECTORY_PIN`. Existing Internet browser overrides continue to work. Managed Windows hosts generate a per-directory publishing credential under the current account. Headless deployments on other platforms can provide a persistent `GLINK_DIRECTORY_TOKEN`. To use legacy pre-authorized registration also set `GLINK_PUBLIC_HOST`.

### Diagnose an Internet host

- **Inbound TLS verified** identifies the exact IP and TCP port the directory reached and the server certificate it authenticated.
- **Inbound TLS failed** lists the observed IP. Forward the selected TCP port to the address displayed by Hosting Manager and inspect inbound firewall rules for GLink.Server.exe. UDP 27021 serves LAN discovery only. A firewall profile being enabled does not determine a particular rule’s result.
- **Upstream NAT** can be investigated by comparing the directory-observed IP with the router’s WAN address. An interface or WAN address in 100.64.0.0/10 is consistent with carrier-grade NAT. Only the network operator can confirm its configuration.
- **Directory unavailable** indicates a missing deployment, invalid bootstrap or failed HTTPS connection. LAN and Direct IP continue to work.
