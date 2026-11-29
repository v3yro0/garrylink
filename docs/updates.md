# Signed GarryLink releases

The portable release includes `tools/Update-GLink.ps1`. Run it from PowerShell 7 with Garry’s Mod and any running GarryLink companions closed. Obtain the maintainer’s ECDSA P-256 public key from a channel you already trust. Downloads are verified against that key.

```powershell
./tools/Update-GLink.ps1 -PortableDirectory . -TrustedPublicKey C:/keys/garrylink.pem -Tag v0.1.5-alpha
./tools/Update-GLink.ps1 -PortableDirectory . -TrustedPublicKey C:/keys/garrylink.pem -Rollback
```

The updater compares the installed executables against the verified ZIP and replaces the files that changed. It saves their predecessors for local rollback. Game settings and saved servers live in the game’s data folder. After updating or rolling back the portable executables, launch the corresponding Setup to synchronize the installed addon. For the same version, use **Repair**. The game’s Setup applies its own version checks.

The maintainer publishes the ZIP, `release.json` and `release.sig` as release assets in the official GitHub repository. The JSON contains `version` and the ZIP’s hex `sha256`. Sign the exact UTF‑8 JSON bytes with ECDSA P-256 and SHA-256, in 64-byte IEEE P1363 format. A maintainer can test a signed package locally using `-Package`, `-Manifest` and `-Signature`. Rollback and verified replacement were tested with a disposable signing key.
