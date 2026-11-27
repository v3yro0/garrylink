
# GarryLink (GLink)

### An alternative multiplayer ecosystem for Garry's Mod.

![Status](https://img.shields.io/badge/Status-Alpha-orange?style=flat-square)
![Platform](https://img.shields.io/badge/Platform-Windows-blue?style=flat-square)
![Price](https://img.shields.io/badge/Price-Free-green?style=flat-square)
![License](https://img.shields.io/badge/License-MIT-blue?style=flat-square)

> "If others can't fix it, do it yourself."

## What is GarryLink?

GarryLink is an experimental independent multiplayer framework built specifically for Garry's Mod.

Unlike traditional GMod server managers, GarryLink uses its own server infrastructure and networking bridge to synchronize gameplay between separate local game instances.

GarryLink is integrated directly into Garry's Mod, featuring a classic translucent Aero-inspired interface, built-in AddonShare, server hosting, discovery, diagnostics and more.

One installation. One interface. One ecosystem.

> [!WARNING]
> GarryLink is currently in Alpha. Expect bugs, missing features, synchronization issues and limited compatibility.

---

## Features

### Multiplayer

- Independent GLink server infrastructure
- Bidirectional player synchronization
- Basic prop and physics synchronization
- LAN server discovery
- Internet server browser
- Direct IP connections
- Saved servers
- Integrated Hosting Manager
- TLS-encrypted networking

### AddonShare (Experimental)

- Automatic local addon detection
- Workshop ID detection
- Mounted addon status
- Addon inventory
- Server-specific addon profiles
- Planned automatic authorized content synchronization

### Interface

- Integrated Garry's Mod UI
- Classic Aero and Source VGUI styling
- Adjustable window opacity
- Right Shift shortcut
- Network diagnostics
- Hidden secrets and Easter eggs

### Installation

- Portable Windows setup utility
- Automatic GMod installation detection
- One-click installation
- Update functionality
- Repair functionality
- Uninstallation support

---

## Download

GarryLink is completely free.

Public downloads will be available on the Releases page.

[View Releases](https://github.com/v3yro0/garrylink/releases)

---

## Installation

1. Download the latest GarryLink release.
2. Extract the release archive.
3. Launch `GLink.exe`.
4. Select your Garry's Mod installation if it is not automatically detected.
5. Click **Connect to Garry's Mod**.
6. Launch Garry's Mod and load a supported Sandbox map.

That's it.

### Opening GarryLink

Simply press:

**Right Shift**

Alternatively, open the Garry's Mod developer console and enter:

```text
glink_ui
```

### Hosting a server

1. Open GarryLink.
2. Access the server hosting interface.
3. Configure your server.
4. Start the server.
5. Have another GarryLink participant connect.

Internet hosting may require additional network configuration.

---

## Architecture

GarryLink does not use a traditional Source dedicated server for its experimental multiplayer sessions.

```mermaid
flowchart TD
    S[GLink Server]
    S <--> B1[GLink Bridge]
    S <--> B2[GLink Bridge]
    B1 <--> G1[GMod Player 1]
    B2 <--> G2[GMod Player 2]
```

| Component | Purpose |
|---|---|
| GLink.exe | Installation and management |
| GLink.Bridge.exe | Networking connector |
| GLink.Server.exe | Independent multiplayer server |
| GLua Integration | In-game interface and gameplay replication |
| AddonShare | Addon and content management |

---

## Development Status

| Feature | Status |
|---|---|
| Installation | Working |
| In-game UI | Working |
| Server hosting | Working |
| LAN discovery | Working |
| Player visibility | Working |
| Player movement | Experimental |
| Basic prop synchronization | Working |
| Physics synchronization | Experimental |
| Player animations | Needs improvement |
| Custom playermodels | Needs improvement |
| AddonShare inventory | Working |
| Automatic addon downloads | Experimental |
| Combat synchronization | In development |
| Sound synchronization | In development |
| NPC synchronization | In development |
| Linux support | Planned |
| Android support | Under consideration |

---

## Known Issues

<details>
<summary>Click to view current Alpha limitations</summary>

- Remote player movement may appear laggy.
- Some characters may remain in an A-pose.
- Custom playermodels may use fallback models.
- Missing assets may appear as ERROR models.
- Physgun and Gravity Gun visuals may be incorrect.
- Physgun beams may not synchronize.
- Some gameplay sounds are not replicated.
- Opening menus may cause unexpected disconnections.
- Player damage and NPC interactions are incomplete.
- Full addon compatibility is not guaranteed.
- Gameplay testing is currently focused on gm_flatgrass.

These issues will be addressed throughout Alpha development.

</details>

---

## Roadmap

- [x] Original OpenSync concept
- [x] Standalone installation utility
- [x] Integrated GarryLink interface
- [x] Independent server infrastructure
- [x] LAN server discovery
- [x] First successful multiplayer connection
- [x] Bidirectional player visibility
- [x] Basic shared physics
- [ ] Improved animations
- [ ] Reliable model synchronization
- [ ] Stable movement interpolation
- [ ] Combat and sound synchronization
- [ ] Expanded map compatibility
- [ ] Complete AddonShare integration
- [ ] Automatic GitHub updates
- [ ] Linux support
- [ ] Beta release
- [ ] GarryLink 1.0

---

## Where It All Started

GarryLink began on November 26, 2026, as a rough concept drawn in ibisPaint on a phone inside a KFC.

Originally called **OpenSync**, the concept contained only four basic controls:

- IP address
- Port
- Connect
- Disconnect

Within roughly 24 hours, that drawing evolved into an experimental application capable of synchronizing players and basic physics between two physical computers.

On November 27, 2026, GarryLink achieved its first successful multiplayer gameplay session.

From hand-drawn pixels to independent multiplayer infrastructure.

---

## Development Team

| Role | Member |
|---|---|
| Founder & Lead Developer | v3yro0 |
| Concept & Co-development assistance | ChatGPT |
| Programming & UI implementation assistance | OpenAI Codex |
| Alpha/Beta Testing | Community and friends |

GarryLink is an AI-assisted independent development project.

---

## Frequently Asked Questions

<details>
<summary>Is GarryLink free?</summary>

Yes. GarryLink is intended to remain free.

</details>

<details>
<summary>Is GarryLink a traditional addon?</summary>

No. GarryLink combines in-game GLua integration with external networking infrastructure.

</details>

<details>
<summary>Do I need to install AddonShare separately?</summary>

No. AddonShare is included with GarryLink.

</details>

<details>
<summary>Does GarryLink replace Source multiplayer?</summary>

No. GarryLink provides a separate experimental multiplayer system. Native Garry's Mod multiplayer remains available.

</details>

<details>
<summary>Does every map and addon work?</summary>

Not yet. GarryLink is experimental and compatibility is being expanded throughout development.

</details>

<details>
<summary>Are there any secrets?</summary>

Maybe.

</details>

---

## Report a Bug

Found something broken?

[Open a GitHub Issue](https://github.com/v3yro0/garrylink/issues)

Please include:

- GarryLink version
- Operating system
- Current map
- Expected behavior
- Actual behavior
- Relevant screenshots
- GLink diagnostic report

Never include passwords or private credentials.

---

## Disclaimer

GarryLink is an unofficial community project.

It is not affiliated with Valve, Facepunch Studios or Steam.

GarryLink does not distribute Garry's Mod itself. Users are responsible for obtaining game software and addon content lawfully.

---

## Development Philosophy

> "If others can't fix it, do it yourself."

> "Imagining is harder than creating."

— v3yro0, 2026

---

<p align="center">
  <b>GarryLink</b><br>
  External infrastructure. Native-feeling experience.<br><br>
  Made with creativity, persistence and AI.<br><br>
  Removed G-Man from my brain. (idk how he got there)
</p>

ps glink isnt released cause its under beta maintenance, either 0.1.5 or 0.1.6 will be the release
