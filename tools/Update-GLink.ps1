#Requires -Version 7.2
[CmdletBinding(DefaultParameterSetName='Local')]
param(
    [Parameter(Mandatory)][string]$PortableDirectory,
    [Parameter(Mandatory)][string]$TrustedPublicKey,
    [Parameter(Mandatory,ParameterSetName='Local')][string]$Package,
    [Parameter(Mandatory,ParameterSetName='Local')][string]$Manifest,
    [Parameter(Mandatory,ParameterSetName='Local')][string]$Signature,
    [Parameter(Mandatory,ParameterSetName='GitHub')][ValidatePattern('^v[0-9]+\.[0-9]+\.[0-9]+(-alpha)?$')][string]$Tag,
    [Parameter(Mandatory,ParameterSetName='Rollback')][switch]$Rollback
)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path -LiteralPath $PortableDirectory).Path
$allowed = @('GLink.exe','GLink.Bridge.exe','GLink.Server.exe')
$backup = Join-Path $root '.glink-update-backup'
$temporary = $null
$guard = [IO.File]::Open((Join-Path $root '.glink-update.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
try {
    foreach ($component in $allowed) {
        $installed = Get-Item -LiteralPath (Join-Path $root $component)
        if ($installed.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked components are unsupported.' }
    }
    if (Test-Path -LiteralPath $backup) {
        if ((Get-Item -LiteralPath $backup).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked backup directory.' }
        if (Test-Path -LiteralPath (Join-Path $backup 'transaction.json')) {
            $transaction = Get-Content -LiteralPath (Join-Path $backup 'transaction.json') -Raw | ConvertFrom-Json
            $complete = Join-Path $backup 'completed'
            if (!$Rollback -and !(Test-Path -LiteralPath $complete)) {
                throw 'An update was interrupted. Run with -Rollback to restore the previous files.'
            }
            if ($Rollback) {
              foreach ($component in $transaction) {
                if ($component -cnotin $allowed) { throw 'Invalid backup component.' }
                $source = Get-Item -LiteralPath (Join-Path $backup $component)
                if ($source.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Linked backup component.' }
                $next = Join-Path $root ('.restore-' + $component)
                [IO.File]::Copy($source.FullName,$next,$true)
                [IO.File]::Move($next,(Join-Path $root $component),$true)
              }
              [IO.File]::Delete((Join-Path $backup 'transaction.json'))
              [IO.File]::Delete($complete)
              Write-Output 'Restored the previous portable executables.'
              return
            }
        }
    }
    if ($Rollback) { throw 'There is no saved update to roll back.' }

    # Keep executable replacement on the same volume. The signed manifest is verified before extraction.
    $temporary = Join-Path $root ('.glink-stage-' + [guid]::NewGuid().ToString('N'))
    $null = New-Item -ItemType Directory -Path $temporary
    if ($Tag) {
        $base = 'https://github.com/v3yro0/garrylink/releases/download/' + $Tag
        $name = 'GLink-' + $Tag.Substring(1) + '-win-x64.zip'
        $Package = Join-Path $temporary $name
        $Manifest = Join-Path $temporary 'release.json'
        $Signature = Join-Path $temporary 'release.sig'
        Invoke-WebRequest "$base/release.json" -OutFile $Manifest -TimeoutSec 30
        Invoke-WebRequest "$base/release.sig" -OutFile $Signature -TimeoutSec 30
    }
    $manifestFile = Get-Item -LiteralPath $Manifest
    $signatureFile = Get-Item -LiteralPath $Signature
    if ($manifestFile.Length -gt 4096 -or $signatureFile.Length -ne 64) { throw 'Invalid manifest or signature length.' }
    $signed = [IO.File]::ReadAllBytes($manifestFile.FullName)
    $verifier = [Security.Cryptography.ECDsa]::Create()
    try {
        $verifier.ImportFromPem((Get-Content -LiteralPath $TrustedPublicKey -Raw))
        if ($verifier.KeySize -ne 256 -or !$verifier.VerifyData($signed,[IO.File]::ReadAllBytes($signatureFile.FullName),
            [Security.Cryptography.HashAlgorithmName]::SHA256)) { throw 'Release signature verification failed.' }
    } finally { $verifier.Dispose() }
    $release = [Text.Encoding]::UTF8.GetString($signed) | ConvertFrom-Json
    if ($release.version -notmatch '^[0-9]+\.[0-9]+\.[0-9]+(-alpha)?$' -or $release.sha256 -notmatch '^[0-9a-fA-F]{64}$' -or
        ($Tag -and $release.version -ne $Tag.Substring(1))) { throw 'Invalid signed release metadata.' }
    $installedVersion = (Get-Item -LiteralPath (Join-Path $root 'GLink.exe')).VersionInfo.ProductVersion
    if ($installedVersion -match '^([0-9]+\.[0-9]+\.[0-9]+)') {
        if ([version]($release.version -replace '-alpha$','') -lt [version]$Matches[1]) { throw 'Older signed release refused. Use the local rollback command.' }
    }
    if ($Tag) { Invoke-WebRequest "$base/$name" -OutFile $Package -TimeoutSec 300 }
    $packagePath = (Resolve-Path -LiteralPath $Package).Path
    $packageStream = [IO.File]::Open($packagePath,'Open','Read','Read')
    $archive = $null
    $changed = @()
    try {
        if ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($packageStream)) -ne $release.sha256) {
            throw 'Release ZIP hash mismatch.'
        }
        $packageStream.Position = 0
        $archive = [IO.Compression.ZipArchive]::new($packageStream,'Read',$true)
        foreach ($component in $allowed) {
            $entries = @($archive.Entries | Where-Object FullName -ceq $component)
            if ($entries.Count -ne 1 -or $entries[0].Length -le 0 -or $entries[0].Length -gt 200MB) {
                throw "Missing, duplicate or invalid component: $component."
            }
            $staged = Join-Path $temporary ('new-' + $component)
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entries[0],$staged)
            if ((Get-FileHash -LiteralPath $staged).Hash -ne (Get-FileHash -LiteralPath (Join-Path $root $component)).Hash) {
                $changed += $component
            }
        }
    } finally {
        if ($archive) { $archive.Dispose() }
        $packageStream.Dispose()
    }
    if (!$changed.Count) { Write-Output 'The installed components match this release.'; return }
    $null = New-Item -ItemType Directory -Path $backup -Force
    [IO.File]::Delete((Join-Path $backup 'transaction.json'))
    [IO.File]::Delete((Join-Path $backup 'completed'))
    foreach ($component in $changed) {
        [IO.File]::Copy((Join-Path $root $component),(Join-Path $backup $component),$true)
    }
    $journal = Join-Path $backup 'transaction.json'
    $nextJournal = Join-Path $backup 'transaction.pending'
    [IO.File]::WriteAllText($nextJournal,(ConvertTo-Json -InputObject @($changed) -Compress))
    [IO.File]::Move($nextJournal,$journal,$true)
    foreach ($component in $changed) {
        [IO.File]::Move((Join-Path $temporary ('new-' + $component)),(Join-Path $root $component),$true)
    }
    [IO.File]::WriteAllText((Join-Path $backup 'completed'),'ok')
    Write-Output ('Verified and updated ' + ($changed -join ', ') + '. Previous executables are available with -Rollback.')
} finally {
    if ($temporary) {
        foreach ($file in Get-ChildItem -LiteralPath $temporary -File) { [IO.File]::Delete($file.FullName) }
        [IO.Directory]::Delete($temporary)
    }
    $guard.Dispose()
}
