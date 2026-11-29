# GarryLink security

## Supported builds

The security update starts at **0.1.7**. Close older companions before updating an existing installation. GarryLink runs under the signed-in Windows account and uses no Windows service, scheduled task or elevation step. Windows sign-in startup requires the Setup checkbox.

## Report a vulnerability

Use GitHub private vulnerability reporting if the repository has enabled it, or contact the maintainer privately. Include the affected version, expected behavior, observed impact and a minimal description. Remove session proofs, tokens, player data, private keys and local file paths from the report. [GarryLink security reporting](https://github.com/v3yro0/garrylink/security)

## What Windows approval covers

Approve the exact endpoint or fingerprint, hosting configuration, directory operation, message, or content item in the separate Windows dialog. GarryLink derives the local Host and Play proof in the Bridge after TLS succeeds. The local host secret is protected under the current Windows account. A known server identity change requires fresh consent.

The Garry’s Mod data mailbox is writable by addons. Its lease correlates requests with a running companion. It offers no proof of which Lua addon created them. Strict schemas, field validation, local rate limits and native approval govern authority. Addons in the same Lua realm can still interfere with the UI, change live gameplay samples and interrupt an approved session. GarryLink cannot isolate a malicious program already running as the same Windows user.

## Network and content

By default discovery is initiated through Refresh and separately approved. LAN discovery uses scoped IPv4 UDP and filters replies to local subnets. Exact fingerprints previously approved for an endpoint are checked against the presented TLS leaf. Unpinned connections use platform chain, name and revocation checks. Explicit leaf pins use date, server usage and exact SHA-256 checks.

AddonShare asks for native permission before a host archive or Workshop item is downloaded. It checks archive structure, content checksums, paths, executable types and conflicting mounted files before mounting. Use trusted addons and content. GarryLink checks its own install flow. Other addons have access to the game’s own Workshop and filesystem APIs.

Operators running an Internet directory should expose its HTTPS listener directly. Keep publisher and TLS keys private. Pre-authorized publication requires an operator token. If self-registration is enabled, the service verifies inbound TLS and a publisher proof from the advertised port on the publishing socket’s address.
