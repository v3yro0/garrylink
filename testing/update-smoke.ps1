#Requires -Version 7.2
param([Parameter(Mandatory)][string]$Fixture)
$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath($Fixture)
if (Test-Path -LiteralPath $root) { throw 'Choose a new fixture.' }
$installed=Join-Path $root 'installed'
$incoming=Join-Path $root 'incoming'
$null=New-Item -ItemType Directory $installed,$incoming -Force
$files='GLink.exe','GLink.Bridge.exe','GLink.Server.exe'
foreach($file in $files){
    [IO.File]::WriteAllText((Join-Path $installed $file),"original $file")
    [IO.File]::WriteAllText((Join-Path $incoming $file),"original $file")
}
$settings=Join-Path $installed 'settings.json'
[IO.File]::WriteAllText($settings,'{"opaque":true}')
$changed=Join-Path $installed 'GLink.Bridge.exe'
[IO.File]::WriteAllText((Join-Path $incoming 'GLink.Bridge.exe'),'updated bridge')
$package=Join-Path $root 'release.zip'
$manifest=Join-Path $root 'release.json'
$signature=Join-Path $root 'release.sig'
$public=Join-Path $root 'trusted.pem'
Compress-Archive -Path "$incoming/*" -DestinationPath $package
$signed=@{version='0.1.7';sha256=(Get-FileHash -LiteralPath $package).Hash}|ConvertTo-Json -Compress
[IO.File]::WriteAllText($manifest,$signed)
$signer=[Security.Cryptography.ECDsa]::Create([Security.Cryptography.ECCurve+NamedCurves]::nistP256)
try{
    [IO.File]::WriteAllText($public,$signer.ExportSubjectPublicKeyInfoPem())
    [IO.File]::WriteAllBytes($signature,$signer.SignData([IO.File]::ReadAllBytes($manifest),[Security.Cryptography.HashAlgorithmName]::SHA256))
}finally{$signer.Dispose()}
$script=Join-Path (Split-Path $PSScriptRoot -Parent) 'tools/Update-GLink.ps1'
$options=@{PortableDirectory=$installed;TrustedPublicKey=$public;Package=$package;Manifest=$manifest;Signature=$signature}
[IO.File]::AppendAllText($manifest,' ')
try { & $script @options; throw 'Bad signature was accepted.' }
catch { if ($_.Exception.Message -ne 'Release signature verification failed.') { throw } }
[IO.File]::WriteAllText($manifest,$signed)
$originalZip=[IO.File]::ReadAllBytes($package)
[IO.File]::AppendAllText($package,'x')
try { & $script @options; throw 'Bad package was accepted.' }
catch { if ($_.Exception.Message -ne 'Release ZIP hash mismatch.') { throw } }
[IO.File]::WriteAllBytes($package,$originalZip)
& $script @options
if((Get-Content -LiteralPath $changed -Raw) -ne 'updated bridge' -or
   (Get-Content -LiteralPath (Join-Path $installed 'GLink.exe') -Raw) -ne 'original GLink.exe' -or
   (Get-Content -LiteralPath $settings -Raw) -ne '{"opaque":true}'){throw 'Component or settings mismatch.'}
if(Test-Path -LiteralPath (Join-Path $installed '.glink-update-backup/GLink.exe')){throw 'Unchanged component was backed up.'}
& $script @options
& $script -PortableDirectory $installed -TrustedPublicKey $public -Rollback
if((Get-Content -LiteralPath $changed -Raw) -ne 'original GLink.Bridge.exe'){throw 'Rollback mismatch.'}
Write-Output 'PASS signature, ZIP integrity, selective replacement, settings preservation, repeat update and rollback'
