# Changelog

## 0.1.7

- Added native Windows approval for connections, trust changes, hosting, discovery, message submission and content downloads.
- Removed the local-host signing command from GLua IPC. Hardened request parsing, scoped LAN discovery and added TLS and directory registration checks.
- Made Windows sign-in startup opt-in. Managed companions retire when the installed addon is removed.
- Fixed Right Shift open and close handling and preserved the C menu and glink_ui entry points.

## 0.1.6 Alpha

- Custom player replicas keep their skins, bodygroups and colors. A visible animated stock model fills in while missing content is unavailable.
- Physics control uses a server-issued lease with stale-owner sample rejection and local prediction. Physgun controls include rotation, freeze and reload to unfreeze remote props and spawned ragdolls.
- Ragdolls use named physics-bone transforms relative to their root.
- Player and NPC gameplay rules apply equally to hosts and members. Validated shots synchronize damage, impacts, blood and pain or death sounds.

## 0.1.5 Alpha

- Added server-side world-brush hit validation, shared AI for three host-spawned NPC types, declared Workshop dependency resolution and loose asset exports.

- Kept world membership alive independently of game frames and reduced repeated idle uploads. Native player and prop replicas interpolate between buffered samples.
- Added player animation fallbacks, custom model and bodygroup handling, Physgun visuals, deduplicated sound events, limited stock-weapon combat, ragdoll bones and hostile NPC targets.
- Host and Play detects the current map. Matching BSPs can be checked before loading. Approved content-only Workshop archives can be shared between participants.
- Added automatic directory configuration, inbound TLS reachability checks, firewall and NAT diagnostics. LAN discovery uses median TCP connect times.
- Removed the default F9 and F10 hooks. Right Shift and normal Q-menu prop spawning remain available.
- Removed G-Man from my brain. (idk how he got there)

## 0.1.4 Alpha

- Direct Connect authenticates the local Hosting Manager automatically and offers first-use confirmation for private LAN peers. Confirmed identities are protected by Windows. Certificate changes show both fingerprints.
- Internet discovery binds the live TLS peer to an authenticated publisher listing. Players can join a listed server without entering a host fingerprint.
- Advanced fingerprint input accepts hex pairs separated by spaces, colons or hyphens. Connection errors distinguish certificate dates, hostname or chain validation, and fingerprint mismatch.

## 0.1.3 Alpha

- Starting a host in-game joins the host through a signed loopback challenge. Dedicated hosting remains available.
- Native movement, camera and weapon rendering stay under game control. The independent server distributes participant appearance, animation and owner-controlled Sandbox physics prop snapshots.
- LAN discovery groups addresses by server instance, measures TCP connection latency and supports manual interface selection. Direct Connect can remember explicitly confirmed TLS certificates.
- Use `glink_status` for the independent participant roster and replication measurements.

## 0.1.2 Alpha

- Right Shift opens GLink in-game. Setup installs a per-user launcher for the Bridge and Hosting Manager.
- Dropdown options stay inside the form. Hosting lists installed maps and identifies the supported shared simulation map.
- Private hosting generates credentials on demand. LAN discovery starts after HTTPS is listening.
- Direct Connect reports real network and world stages, copies diagnostics, and resumes the authenticated session after loading the required map.

## 0.1.1 Alpha

- Added the server hosting panel to Home, LAN, and Internet, with a separate Windows Hosting Manager.
- Added protected reusable TLS keys, protected saved passwords, live server output, and start, stop and restart controls.
- Added occupied-port detection, process and player-cap enforcement, and verified readiness reporting.

## 0.1.0 Alpha

- Added portable Windows setup with Steam library detection, per-file checksums and managed install, repair, update and uninstall.
- Added the supported in-game menu entry and modular glass VGUI, including the development component lab.
- Added persistent saved servers and settings, mounted map inventory and local checksums, addon inventory, and local diagnostics.
- Removed simulated production server and session results.
- Added independently authorized HTTPS sessions, bridge-based Direct Connect, measured latency and playtime, chat, history, and map manifest comparison.
- Added the local single-player camera and protocol TestBot.
- Added LAN discovery, the HTTPS and SQLite public directory service, and browser filtering, selection and reporting.
- Added an independent flatgrass world with GLink authorization, server-controlled movement, jumping, shared crates and bounded physics.
