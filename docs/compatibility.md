# Addon compatibility

| Content or behavior | Status | What this build can verify |
| --- | --- | --- |
| Workshop subscriptions and mounted addons | Supported | Local inventory identifies subscription, download and mount state. |
| Folder-based addons | Supported | Local inventory detects folder entries. |
| BSP maps | Partially supported | Mounted inventory and SHA-256 checks up to 64 MiB. A compatible endpoint can publish a hash to compare locally. |
| Player models | Partially supported | Local diagnostic checks whether the active model file is mounted. |
| Player and weapon appearance | Partial | Model, skin, bodygroups, player color, hold type and native sequence travel with each player. A missing model uses an animated stock fallback and is restored when its content becomes available. |
| Materials, textures and sounds | Partial | AddonShare detects missing referenced assets. Native local-player, weapon and owned-prop sounds carry deduplicated event IDs. Map materials already loaded by Source can require a reload. |
| Props, weapons and player combat | Partial | Owned Q-menu physics props replicate. The server validates aim, hit bounds, weapon cadence, damage, death and timed respawn for five stock weapons. A matching server-side BSP limits hits against static world brushes. |
| NPCs and ragdolls | Partial | Zombies, Fast Zombies and Headcrabs spawned by any participant chase and attack from shared server state. Other native NPCs use local game AI. Up to 24 named physics-bone transforms can be sent in ragdoll-root space. Spawned ragdoll props support remote Physgun control. |
| AddonShare | Partial | Participants exchange Workshop inventories. Declared dependencies are resolved recursively and queued for approval. Operators can offer a prepared GMA or export loose assets from a designated folder through authenticated HTTPS. |
| Content policy | Content only | GMA v3 up to 128 MiB for Workshop and 16 MiB for host content. Supports model assets, VMT/VTF, WAV/MP3 and simple BSPs. The asset policy rejects embedded BSP packages, scripted map entities, unsafe paths, conflicting files, Lua and native modules. |
| Maps | Partial | Native avatars and props use installed maps. Game-side BSP verification is bounded to 256 MiB. The legacy standalone crate simulation retains its original flatgrass geometry. |
| Scripted gamemodes, weapons and vehicles | Untested | Each game runs its own installed scripts. Automatic execution of code from peers is unsupported. |
