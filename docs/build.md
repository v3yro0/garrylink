# Build GarryLink 0.1.7

Use the .NET 8 SDK on Windows for the portable x64 build. From the repository root, publish all three executables to the same empty output directory.

```powershell
$projects = 'server/GLink.Server.csproj', 'bridge/GLink.Bridge.csproj', 'setup/GLink.Setup.csproj'
foreach ($project in $projects) {
    dotnet publish $project -c Release -r win-x64 --self-contained true `
        -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true `
        -p:EnableCompressionInSingleFile=true -p:DebugType=none `
        -p:DebugSymbols=false -o artifacts/portable
    if ($LASTEXITCODE) { throw "Publish failed for $project" }
}
```

The Setup executable embeds the addon and logo. Keep the three executables together. Include the project license, runtime licenses, README, changelog, security policy and documentation. The portable release also includes the Node HTTPS master and optional signed updater. Keep build caches, fixture output, keys, credentials and personal or game data outside every archive.

Use the supplied SHA-256 list to check release executables. The separate distribution checksum lists both archives. The signed updater requires a release manifest signed by a trusted project maintainer. SHA-256 checksums alone do not authenticate a distributor.

Use the managed launcher and loopback TestBot under `testing/` for fixture testing. Keep automation-only builds apart from published runtime files.
