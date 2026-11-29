param(
    [Parameter(Mandatory)] [string] $Release,
    [Parameter(Mandatory)] [string] $Fixture,
    [switch] $CheckDirectory,
    [string] $MapFile,
    [switch] $CheckDeniedHosting
)

$ErrorActionPreference = 'Stop'
$releasePath = (Resolve-Path -LiteralPath $Release).Path
$fixturePath = [IO.Path]::GetFullPath($Fixture)
if (Test-Path -LiteralPath $fixturePath) { throw 'Use a new workspace fixture directory.' }
$mod = Join-Path $fixturePath 'garrysmod'
$manifest = Join-Path $mod 'addons/glink/glink-install.json'
$mailbox = Join-Path $mod 'data/glink'
$setup = Join-Path $releasePath 'GLink.exe'

foreach ($directory in (Split-Path $manifest), (Join-Path $mod 'lua/autorun')) {
    $null = New-Item -ItemType Directory -Path $directory -Force
}
Copy-Item -LiteralPath (Get-Process -Id $PID).Path -Destination (Join-Path $fixturePath 'gmod.exe')
Set-Content -LiteralPath (Join-Path $mod 'gameinfo.txt') -Value "GameInfo`n{`nSteamAppId 4000`n}"
Set-Content -LiteralPath (Join-Path $mod 'lua/autorun/menubar.lua') -Value '-- GLink smoke fixture'
Set-Content -LiteralPath $manifest -Value '{}'

function Wait-Report($Relative, [scriptblock] $Accept) {
    $file = Join-Path $mailbox $Relative
    $deadline = [DateTime]::UtcNow.AddSeconds(20)
    while ([DateTime]::UtcNow -lt $deadline) {
        try {
            $state = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json
            if ($null -ne $state -and (& $Accept $state)) { return $state }
        } catch [System.Management.Automation.ItemNotFoundException] {
        } catch [System.IO.IOException] {
        }
        Start-Sleep -Milliseconds 100
    }
    throw "Timed out waiting for $Relative"
}

function Request($Relative, $Body) {
    $Body.id = [guid]::NewGuid().ToString('N') + [guid]::NewGuid().ToString('N')
    $path = Join-Path $mailbox $Relative
    [IO.File]::WriteAllText("$path.stage", ($Body | ConvertTo-Json -Compress))
    [IO.File]::Move("$path.stage", $path, $true)
    return $Body.id
}

function Check([bool] $Condition, [string] $Message) {
    if (-not $Condition) { throw $Message }
    Write-Output "PASS $Message"
}

if ($MapFile) {
    if ((Split-Path $MapFile -Leaf) -ne 'gm_construct.bsp') { throw 'Use the installed gm_construct.bsp.' }
    $null=New-Item -ItemType Directory (Join-Path $mod 'maps') -Force
    Copy-Item -LiteralPath $MapFile -Destination (Join-Path $mod 'maps/gm_construct.bsp')
}
$broker = Start-Process -FilePath $setup -ArgumentList '--launcher', ('"' + $fixturePath + '"') -WindowStyle Hidden -PassThru
$portFinder = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
$stall = $null
try {
    $launcher = Wait-Report 'launcher/state.json' { param($x) $x.lease }
    $null = Request 'launcher/request-bridge.json' @{lease=$launcher.lease; action='invalid'}
    Start-Sleep -Milliseconds 800
    Check (-not (Test-Path -LiteralPath (Join-Path $mailbox 'bridge/state.json'))) 'launcher ignored unsupported action'
    $null = Request 'launcher/request-bridge.json' @{lease=$launcher.lease; action='bridge'; executable='ignored.exe'}
    Start-Sleep -Milliseconds 500
    Check (-not (Test-Path -LiteralPath (Join-Path $mailbox 'bridge/state.json'))) 'launcher rejected an unexpected executable field'
    $null = Request 'launcher/request-bridge.json' @{lease=$launcher.lease; action='bridge'}
    $null = Request 'launcher/request-hosting.json' @{lease=$launcher.lease; action='hosting'}
    $bridge = Wait-Report 'bridge/state.json' { param($x) $x.state.phase -eq 'idle' }
    $hosted = Wait-Report 'hosting/state.json' { param($x) $x.phase -eq 'Stopped' }
    Check ($bridge.lease -and $hosted.lease) 'launcher started both fixed executables and received live readiness'
    $null = Request 'launcher/request-bridge.json' @{lease=$launcher.lease; action='bridge'}
    $null = Request 'launcher/request-hosting.json' @{lease=$launcher.lease; action='hosting'}
    Start-Sleep -Milliseconds 800
    $null = Wait-Report 'bridge/state.json' { param($x) $x.lease -eq $bridge.lease }
    $null = Wait-Report 'hosting/state.json' { param($x) $x.lease -eq $hosted.lease }
    Check $true 'repeated launcher requests reused the existing companions'

    $portFinder.Start()
    $port = $portFinder.LocalEndpoint.Port
    $portFinder.Stop()
    $config = @{name='Launcher integration fixture'; description='Local test'; port=$port; maxPlayers=4; map='gm_construct'; visibility='LAN'}
    $start = Request 'hosting/request.json' @{lease=$hosted.lease; action='start'; configuration=$config}
    $running = Wait-Report 'hosting/state.json' { param($x) $x.lastRequest -eq $start -and -not $x.busy }
    if ($CheckDeniedHosting){
        $portFinder=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,$port)
        $portFinder.Start()
        Check ($running.phase -eq 'Stopped' -and !$running.passwordSet -and $running.error -match 'declined') 'declining hosting prevents a listener, generated password and server startup'
        return
    }
    Check ($running.phase -eq 'Running' -and $running.fingerprint -and $running.passwordSet) 'hosting generated a private password and certificate and started HTTPS'
    $discovery = Request 'bridge/discovery-request.json' @{lease=$bridge.lease; action='lan'}
    $listed = Wait-Report 'bridge/discovery.json' { param($x) $x.id -eq $discovery }
    Check ([bool]($listed.listings | Where-Object { $_.server.port -eq $port -and $_.server.password })) 'LAN discovery returned the same TCP port and password requirement'
    $matching = @($listed.listings | Where-Object { $_.server.port -eq $port })
    Check ($matching.Count -eq 1 -and $matching[0].server.instance.Length -eq 32 -and
        $matching[0].endpoints.Count -ge 1) 'one running server produced one LAN listing with selectable endpoints'
    $discovered = $listed.listings | Where-Object { $_.server.port -eq $port } |
        Sort-Object { $_.server.host -eq '127.0.0.1' } | Select-Object -First 1

    $base = @{lease=$bridge.lease; action='test'; host=$discovered.server.host; port=$port}
    $bad = Request 'bridge/request.json' ($base + @{pin=('0' * 64)})
    $rejected = Wait-Report 'bridge/state.json' { param($x) $x.state.id -eq $bad -and $x.state.phase -eq 'error' }
    Check ($rejected.state.stage -eq 'certificate' -and $rejected.state.presentedPin -eq $running.fingerprint) 'the Bridge rejected a mismatched TLS certificate'
    Check ($rejected.state.canReview -and $rejected.state.expectedPin -eq ('0' * 64)) 'LAN mismatch offers review with the expected and actual leaf hashes'
    $formatted = (($running.fingerprint.ToLowerInvariant() -split '(.{2})' | Where-Object { $_ }) -join ':')
    $accepted = Request 'bridge/request.json' ($base + @{pin=$formatted; retryOf=$bad})
    $null = Wait-Report 'bridge/state.json' { param($x) $x.state.id -eq $accepted -and $x.state.phase -eq 'tested' }
    $remembered = Request 'bridge/request.json' $base.Clone()
    $null = Wait-Report 'bridge/state.json' { param($x) $x.state.id -eq $remembered -and $x.state.phase -eq 'tested' }
    Check $true 'confirmed formatted fingerprint is reused without manual entry'
    $local = Request 'bridge/request.json' @{lease=$bridge.lease; action='test'; host='127.0.0.1'; port=$port; pin=$running.fingerprint; localIdentity=$true}
    $null = Wait-Report 'bridge/state.json' { param($x) $x.state.id -eq $local -and $x.state.phase -eq 'tested' }
    Check $true 'verified the local host against the running manager identity'
    $verified = Request 'bridge/request.json' ($base + @{pin=$running.fingerprint})
    $null = Wait-Report 'bridge/state.json' { param($x) $x.state.id -eq $verified -and $x.state.phase -eq 'tested' }
    Check $true 'the Bridge reached the discovered address and verified its pinned TLS certificate and challenge'

    $challengeId = Request 'bridge/request.json' @{lease=$bridge.lease;action='begin';host='127.0.0.1';port=$port;pin=$running.fingerprint;localIdentity=$true}
    $hello = Wait-Report 'bridge/state.json' {param($x) $x.state.id -eq $challengeId -and $x.state.phase -eq 'challenge'}
    Check (-not (Wait-Report 'hosting/state.json' {param($x) $x.phase -eq 'Running'}).localProof) 'local host proof never appears in the GLua mailbox'
    $join = Request 'bridge/request.json' @{lease=$bridge.lease;action='join';parent=$challengeId;nickname='Paused fixture'}
    $member = Wait-Report 'bridge/state.json' {param($x) $x.state.id -eq $join -and $x.state.phase -eq 'connected'}
    if ($MapFile) {
        Check ($member.state.status.map.name -eq 'gm_construct' -and $member.state.status.map.sha256 -eq (Get-FileHash $MapFile).Hash) 'managed gm_construct session served the SHA-256 of the installed BSP'
    }
    $zero=@{x=0;y=0;z=0}
    $avatar=@{key=$member.state.sessionId;model='models/player/kleiner.mdl';position=$zero;angles=$zero;velocity=$zero;spin=$zero}
    $prop=$avatar.Clone(); $prop.key=[guid]::NewGuid().ToString('N')
    $offer=@{id='123';title='Construct fixture';map='gm_construct'}
    $inputBody=@{map='gm_construct';sequence=1;avatar=$avatar;entities=@($prop);workshop=@($offer)}
    $frame=@{sessionId=$member.state.sessionId;time=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds();input=$inputBody}
    $framePath=Join-Path $mailbox 'bridge/world-input.json'
    [IO.File]::WriteAllText($framePath,($frame | ConvertTo-Json -Depth 8 -Compress))
    $first=Wait-Report 'bridge/world.json' {param($x) $x.snapshot.sequence -eq 1 -and $x.snapshot.entities.Count -eq 1}
    Start-Sleep -Seconds 12
    $idle=Wait-Report 'bridge/world.json' {param($x) $x.snapshot.tick -gt $first.snapshot.tick+120}
    Check ($idle.snapshot.entities[0].entityId -eq $first.snapshot.entities[0].entityId -and $idle.sessionId -eq $member.state.sessionId) 'independent Bridge heartbeats kept gm_construct actor and same owned prop through 12 seconds without a game frame'
    $content=Wait-Report 'bridge/state.json' {param($x) $x.state.status.workshop -and $x.state.status.workshop[0].id -eq '123'}
    Check ($content.state.status.workshop[0].map -eq 'gm_construct') 'authenticated participants received the Workshop offer for the current map'
    $inputBody.sequence=2
    $frame.time=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    [IO.File]::WriteAllText($framePath,($frame | ConvertTo-Json -Depth 8 -Compress))
    $null=Wait-Report 'bridge/world.json' {param($x) $x.snapshot.sequence -eq 2}
    $duplicate=Start-Process (Join-Path $releasePath 'GLink.Bridge.exe') -ArgumentList ('"'+$fixturePath+'"') -WindowStyle Hidden -PassThru
    if (-not $duplicate.WaitForExit(5000)) { $duplicate.Kill(); throw 'Duplicate Bridge stayed active' }
    Check ($duplicate.ExitCode -eq 0 -and (Wait-Report 'bridge/state.json' {param($x) $x.state.phase -eq 'connected'}).lease -eq $bridge.lease) 'second Bridge reused the live mailbox owner without replacing the session'
    $leave=Request 'bridge/request.json' @{lease=$bridge.lease;action='disconnect'}
    $null=Wait-Report 'bridge/state.json' {param($x) $x.state.id -eq $leave -and $x.state.phase -eq 'idle'}

    $config.visibility = 'Internet' 
    $restart = Request 'hosting/request.json' @{lease=$hosted.lease; action='restart'; configuration=$config}
    $second = Wait-Report 'hosting/state.json' { param($x) $x.lastRequest -eq $restart -and -not $x.busy }
    Check ($second.phase -eq 'Running' -and $second.config.visibility -eq 'Internet' -and
        $second.fingerprint -eq $running.fingerprint -and $second.notice -match 'unverified') 'restart applied Internet visibility and reused the certificate'
    $discovery = Request 'bridge/discovery-request.json' @{lease=$bridge.lease; action='lan'}
    $listed = Wait-Report 'bridge/discovery.json' { param($x) $x.id -eq $discovery }
    Check (-not ($listed.listings | Where-Object { $_.server.port -eq $port })) 'Internet mode stopped LAN advertising'

    if ($CheckDirectory) {
        $internet = Request 'bridge/discovery-request.json' @{lease=$bridge.lease; action='internet';
            directory=$env:GLINK_DIRECTORY_URL; pin=$env:GLINK_DIRECTORY_PIN}
        $result = Wait-Report 'bridge/discovery.json' { param($x) $x.id -eq $internet }
        $entry = @($result.listings | Where-Object { $_.server.port -eq $port -and $_.server.fingerprint -eq $second.fingerprint })
        Check ($entry.Count -eq 1 -and $entry[0].server.map -eq 'gm_construct') 'Hosting Manager Internet mode published its actual TLS identity and gm_construct via the directory'
        Check ((Get-Content -LiteralPath (Join-Path $mailbox 'hosting/state.json') -Raw | ConvertFrom-Json).log -match 'verified inbound TLS') 'directory completed the incoming TLS probe and publisher proof' 
        $public = Request 'bridge/request.json' @{lease=$bridge.lease; action='test'; host=$entry[0].server.host; port=$port;
            origin=$env:GLINK_DIRECTORY_URL; listingId=$entry[0].id}
        $null = Wait-Report 'bridge/state.json' { param($x) $x.state.id -eq $public -and $x.state.phase -eq 'tested' }
        Check $true 'verified a Hosting Manager Internet listing without a player-supplied pin'
    }
    $stop = Request 'hosting/request.json' @{lease=$hosted.lease; action='stop'}
    $stopped = Wait-Report 'hosting/state.json' { param($x) $x.lastRequest -eq $stop -and $x.phase -eq 'Stopped' }
    Check ($null -eq $stopped.port) 'Stop shut down the managed server'
    $refused = Request 'bridge/request.json' ($base + @{pin=$running.fingerprint})
    $errorReport = Wait-Report 'bridge/state.json' { param($x) $x.state.id -eq $refused -and $x.state.phase -eq 'error' }
    Check ($errorReport.state.stage -eq 'connecting' -and $errorReport.state.error -match 'TCP') 'the Bridge identified TCP refusal separately from TLS'
    $stall = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback, 0)
    $stall.Start()
    $base.host = '127.0.0.1'
    $base.port = $stall.LocalEndpoint.Port
    $hang = Request 'bridge/request.json' ($base + @{pin=$running.fingerprint})
    $errorReport = Wait-Report 'bridge/state.json' { param($x) $x.state.id -eq $hang -and $x.state.phase -eq 'error' }
    Check ($errorReport.state.stage -eq 'certificate' -and $errorReport.state.error -match 'TLS handshake timed out') 'the Bridge classified a TCP listener that stalled TLS'
    $finalStart = Request 'hosting/request.json' @{lease=$hosted.lease;action='start';configuration=$config}
    $null=Wait-Report 'hosting/state.json' {param($x) $x.lastRequest -eq $finalStart -and $x.phase -eq 'Running'}
    Move-Item -LiteralPath $manifest -Destination (Join-Path $fixturePath 'removed-addon-manifest.json')
    Check ($broker.WaitForExit(10000)) 'the launcher retired after its managed addon was uninstalled'
    $remaining=Get-CimInstance Win32_Process | Where-Object {
        $_.Name -in 'GLink.exe','GLink.Bridge.exe' -and $_.CommandLine -like "*$fixturePath*"
    }
    Check (!$remaining) 'uninstall retired the managed Bridge and Hosting Manager'
    $probe=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,$port)
    try { $probe.Start(); Check $true 'uninstall closed the managed server listener' }
    finally {$probe.Stop()}
} finally {
    if ($stall) { $stall.Stop() }
    $portFinder.Stop()
    # Match only companion processes started for this disposable installation.
    $children = Get-CimInstance Win32_Process | Where-Object {
        $_.Name -in 'GLink.exe', 'GLink.Bridge.exe' -and $_.CommandLine -like "*$fixturePath*"
    }
    foreach ($child in $children) {
        $process = Get-Process -Id $child.ProcessId -ErrorAction SilentlyContinue
        if ($process -and -not $process.HasExited) { $process.Kill(); $process.WaitForExit() }
    }
    $broker.Dispose()
    $key = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData(
        [Text.Encoding]::UTF8.GetBytes($fixturePath.ToUpperInvariant()))).Substring(0, 24)
    $protected = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) "GLink/Hosting/$key"
    if (Test-Path -LiteralPath $protected) {
        Move-Item -LiteralPath $protected -Destination (Join-Path $fixturePath 'protected')
    }
}
