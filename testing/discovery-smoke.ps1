param([Parameter(Mandatory)] [string] $Dotnet, [Parameter(Mandatory)] [string] $Fixture, [string] $Release, [switch] $CheckWorld, [switch] $CheckManaged)
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$runtime = (Resolve-Path -LiteralPath $Dotnet).Path
$fixtureRoot = [IO.Path]::GetFullPath($Fixture)
if (Test-Path -LiteralPath $fixtureRoot) { throw 'Choose a new fixture path.' }
$mod = Join-Path $fixtureRoot 'garrysmod'
New-Item -ItemType Directory -Path (Join-Path $mod 'data/glink_host') | Out-Null
Set-Content -LiteralPath (Join-Path $mod 'gameinfo.txt') -Value 'Development fixture'
$mailbox = Join-Path $mod 'data/glink/bridge'
$env:GLINK_MASTER_SELF_REGISTER = '1'
$env:GLINK_MASTER_PORT = '28443'
$env:GLINK_MASTER_BIND = '127.0.0.1'
$env:GLINK_MASTER_DB = Join-Path $fixtureRoot 'master.sqlite'
$env:GLINK_MASTER_CERT = Join-Path $fixtureRoot 'tls.pem'
$env:GLINK_MASTER_KEY = Join-Path $fixtureRoot 'key.pem'
$env:GLINK_MASTER_TOKENS = [Convert]::ToHexString([Security.Cryptography.RandomNumberGenerator]::GetBytes(32))
$env:GLINK_BIND = '127.0.0.1'
$env:GLINK_PORT = '27990'
$env:GLINK_LAN = '1'
$env:GLINK_LAN_DISCOVERY_PORT = '27991'
$env:GLINK_SERVER_NAME = 'GLink discovery fixture'
$env:GLINK_SESSION_PASSWORD = 'GLink fixture password'
$env:GLINK_CONTENT_GMA = Join-Path $fixtureRoot 'fixture.gma'
[IO.File]::WriteAllBytes($env:GLINK_CONTENT_GMA,[byte[]](71,77,65,68,3,0,1,2,3,4))
$env:GLINK_DIRECTORY_URL = 'https://127.0.0.1:28443/'
$env:GLINK_PUBLIC_HOST = '127.0.0.1'
$env:GLINK_DIRECTORY_TOKEN = $env:GLINK_MASTER_TOKENS
$rsa = [Security.Cryptography.RSA]::Create(2048)
$certRequest = [Security.Cryptography.X509Certificates.CertificateRequest]::new('CN=localhost', $rsa,
    [Security.Cryptography.HashAlgorithmName]::SHA256, [Security.Cryptography.RSASignaturePadding]::Pkcs1)
$cert = $certRequest.CreateSelfSigned([DateTimeOffset]::UtcNow.AddMinutes(-1), [DateTimeOffset]::UtcNow.AddMinutes(5))
[IO.File]::WriteAllText($env:GLINK_MASTER_CERT, $cert.ExportCertificatePem())
[IO.File]::WriteAllText($env:GLINK_MASTER_KEY, $rsa.ExportPkcs8PrivateKeyPem())
$env:GLINK_DIRECTORY_PIN = $cert.GetCertHashString([Security.Cryptography.HashAlgorithmName]::SHA256)
$cert.Dispose()
$rsa.Dispose()
$processes = [Collections.Generic.List[Diagnostics.Process]]::new()

function Launch($executable, $arguments, $name) {
    $parameters = @{FilePath=$executable; WorkingDirectory=$root; ArgumentList=$arguments; WindowStyle='Hidden'
        PassThru=$true; RedirectStandardOutput=(Join-Path $fixtureRoot "$name.log")
        RedirectStandardError=(Join-Path $fixtureRoot "$name.error.log")}
    $processes.Add((Start-Process @parameters))
}

function Wait-For([scriptblock] $query) {
    $deadline = [DateTime]::UtcNow.AddSeconds(12)
    while ([DateTime]::UtcNow -lt $deadline) {
        $value = & $query
        if ($null -ne $value -and $value -ne $false) { return $value }
        Start-Sleep -Milliseconds 125
    }
    throw 'Fixture timed out.'
}

function Read-Json($path) {
    try { Get-Content -LiteralPath $path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop }
    catch { $null }
}

function Discover($action, [hashtable] $options = @{}) {
    $state = Wait-For { Read-Json (Join-Path $mailbox 'state.json') }
    $id = [Convert]::ToHexString([Security.Cryptography.RandomNumberGenerator]::GetBytes(32))
    $options.action = $action
    $options.id = $id
    $options.lease = $state.lease
    $destination = Join-Path $mailbox 'discovery-request.json'
    [IO.File]::WriteAllText("$destination.test", ($options | ConvertTo-Json -Compress))
    [IO.File]::Move("$destination.test", $destination, $true)
    $response = Wait-For {
        $value = Read-Json (Join-Path $mailbox 'discovery.json')
        if ($value.id -eq $id) { $value }
    }
    if ($response.error) { throw $response.error }
    $response
}

function Rest($base, $method, $route, $body = $null, $bearer = '') {
    # This helper contacts only disposable loopback fixtures. The bridge itself verifies the certificate fingerprint.
    $p = @{ Uri="$base$route"; Method=$method; SkipCertificateCheck=$true; SkipHttpErrorCheck=$true; TimeoutSec=5 }
    if ($null -ne $body) { $p.Body = ($body | ConvertTo-Json -Compress); $p.ContentType = 'application/json' }
    if ($bearer) { $p.Headers = @{Authorization="Bearer $bearer"} }
    Invoke-WebRequest @p
}

function Check([bool] $success, [string] $name) {
    if (-not $success) { throw $name }
    Write-Output "PASS $name"
}

try {
    $node = (Get-Command node).Source
    Launch $node @('master/server.mjs') 'master'
    $null = Wait-For { Select-String -LiteralPath (Join-Path $fixtureRoot 'master.log') -Pattern 'listening on HTTPS' -Quiet }
    if ($Release) {
        $publish = (Resolve-Path -LiteralPath $Release).Path
        Launch (Join-Path $publish 'GLink.Server.exe') @('--dev') 'server'
    } else {
        Launch $runtime @('server/bin/Release/net8.0/GLink.Server.dll','--dev') 'server'
    }
    $null = Wait-For { Select-String -LiteralPath (Join-Path $fixtureRoot 'server.log') -Pattern 'Now listening' -Quiet }
    if ($Release) {
        Launch (Join-Path $publish 'GLink.Bridge.exe') @(('"' + $fixtureRoot + '"')) 'bridge'
    } else {
        Launch $runtime @('bridge/bin/Release/net8.0/GLink.Bridge.dll',('"' + $fixtureRoot + '"')) 'bridge'
    }
    $options = @{directory=$env:GLINK_DIRECTORY_URL; pin=$env:GLINK_DIRECTORY_PIN}
    $entries = @((Discover 'internet' $options.Clone()).listings)
    Check ($entries.Count -eq 1 -and $entries[0].server.map -eq 'gm_flatgrass') 'public discovery via authenticated HTTPS heartbeat and pinned bridge'
    $published = $entries[0].server
    $printed = (Select-String -LiteralPath (Join-Path $fixtureRoot 'server.log') -Pattern 'TLS certificate SHA-256 ([A-F0-9]{64})').Matches[0].Groups[1].Value
    Check ($published.fingerprint -eq $printed) 'authenticated directory preserved the actual server leaf fingerprint'
    function SessionRequest([hashtable]$body) {
        $body.lease = (Read-Json (Join-Path $mailbox 'state.json')).lease
        $body.id = [Convert]::ToHexString([Security.Cryptography.RandomNumberGenerator]::GetBytes(32))
        $path = Join-Path $mailbox 'request.json'
        [IO.File]::WriteAllText("$path.stage", ($body | ConvertTo-Json -Compress))
        [IO.File]::Move("$path.stage", $path, $true)
        Wait-For {
            $state = (Read-Json (Join-Path $mailbox 'state.json')).state
            if ($state.id -eq $body.id -and $state.phase -ne 'progress') { $state }
        }
    }
    $selected = @{action='begin'; host=$published.host; port=$published.port; origin=$env:GLINK_DIRECTORY_URL; listingId=$entries[0].id}
    $challenge = SessionRequest $selected.Clone()
    Check ($challenge.phase -eq 'challenge') 'directory server verified over TLS without a player-supplied fingerprint'
    $proof = [Convert]::ToHexString([Security.Cryptography.HMACSHA256]::HashData([Text.Encoding]::UTF8.GetBytes($env:GLINK_SESSION_PASSWORD),
        [Text.Encoding]::ASCII.GetBytes($challenge.challenge.nonce)))
    $joined = SessionRequest @{action='join'; parent=$challenge.id; nickname='Directory test'; proof=$proof}
    Check ($joined.phase -eq 'connected') 'player joined the directory server with its normal session password'
    $content = $joined.status.content
    $digest = (Get-FileHash -LiteralPath $env:GLINK_CONTENT_GMA).Hash.ToLowerInvariant()
    Check ($content.sha256 -eq $digest -and $content.bytes -eq 10) 'host advertises the exact archive size and SHA-256'
    Check ((Rest 'https://127.0.0.1:27990' 'GET' "/v1/content/$digest").StatusCode -eq 401) 'host package requires an authenticated session'
    $rejectedContent = SessionRequest @{action='content';text=('0'*64)}
    Check ($rejectedContent.phase -eq 'connected' -and $rejectedContent.error) 'unoffered content request rejected without disconnect'
    $downloaded = SessionRequest @{action='content';text=$digest}
    Check ($downloaded.phase -eq 'connected' -and !($downloaded.error) -and
        (Get-FileHash -LiteralPath (Join-Path $mailbox "content-$digest.dat")).Hash -eq $digest) 'Bridge downloaded and verified the approved host package'
    $null = SessionRequest @{action='disconnect'}
    $selected.port++
    Check ((SessionRequest $selected).phase -eq 'error') 'directory identity cannot be reused for an edited endpoint'
    $selected.port--
    $badRegistration = @{server=$published;certificate=[IO.File]::ReadAllText($env:GLINK_MASTER_CERT)}
    $badProbe=Rest 'https://127.0.0.1:28443' 'PUT' '/v1/hosts' $badRegistration ('3' * 64)
    Check ($badProbe.StatusCode -eq 422) 'self-registration refused an unverified certificate and publisher'
    $published.fingerprint = '0' * 64
    Check ((Rest 'https://127.0.0.1:28443' 'PUT' '/v1/servers' $published $env:GLINK_DIRECTORY_TOKEN).StatusCode -in 200,201,204) 'registered publisher updated its certificate'
    $null = Discover 'internet' $options.Clone()
    $changed = SessionRequest $selected.Clone()
    Check ($changed.canReview -and $changed.expectedPin -eq $printed -and $changed.presentedPin -eq $published.fingerprint) 'remembered publisher identity change requires review'
    $mismatch = SessionRequest ($selected + @{retryOf=$changed.id; pin=$published.fingerprint})
    Check ($mismatch.phase -eq 'error' -and $mismatch.stage -eq 'certificate' -and -not $mismatch.canReview -and $mismatch.presentedPin -eq $printed) 'accepted directory change still requires the actual peer to match without LAN fallback'
    $lan = @((Discover 'lan').listings | Where-Object { $_.server.port -eq 27990 -and $_.server.instance -and $_.server.fingerprint -eq $printed })
    Check ($lan.Count -eq 1 -and $lan[0].server.host -eq '127.0.0.1' -and $lan[0].server.port -eq 27990 -and $null -ne $lan[0].pingMs) 'LAN discovery returned the actual responder and measured round trip'
    Check ((Rest 'https://127.0.0.1:28443' 'PUT' '/v1/servers' @{}).StatusCode -eq 401) 'unregistered publisher denied'
    $report = $options.Clone()
    $report.listingId = $entries[0].id
    $report.reason = 'Disposable fixture report'
    Check ($null -eq (Discover 'report' $report).error) 'browser report accepted by directory'

    & $node -e 'const {DatabaseSync}=require("node:sqlite");const d=new DatabaseSync(process.argv[1]);d.exec("UPDATE listings SET seen=0");d.close();' $env:GLINK_MASTER_DB
    if ($LASTEXITCODE -ne 0) { throw 'Could not age the fixture listing.' }
    Check (@((Discover 'internet' $options.Clone()).listings).Count -eq 0) 'expired heartbeat was hidden'
    if ($CheckWorld) {
        $pinLine = Select-String -LiteralPath (Join-Path $fixtureRoot 'server.log') -Pattern 'TLS certificate SHA-256 ([A-F0-9]{64})'
        $pin = $pinLine.Matches[0].Groups[1].Value
        & $runtime run --project testing/TestBot/GLink.TestBot.csproj -c Release -- 'https://127.0.0.1:27990/' $pin
        if ($LASTEXITCODE -ne 0) { throw 'Protocol and world test failed.' }
    }
    if ($Release) {
        & (Join-Path $PSScriptRoot 'bridge-smoke.ps1') -Bridge (Join-Path $publish 'GLink.Bridge.exe') -Fixture (Join-Path $fixtureRoot 'locked-client') -Fingerprint $printed -Port $published.port -ConfirmFirstUse
    }
    $private = @{action='test'; host=$published.host; port=$published.port}
    $first = SessionRequest $private.Clone()
    Check ($first.canReview -and -not $first.expectedPin -and $first.presentedPin -eq $printed) 'a directory join never grants silent trust to a new direct LAN identity'
    $verified = SessionRequest ($private + @{pin=$printed; retryOf=$first.id})
    Check ($verified.phase -eq 'tested') 'LAN first-use confirmation reverified the peer'
    $processes[2].Kill()
    $processes[2].WaitForExit()
    $oldLease = (Read-Json (Join-Path $mailbox 'state.json')).lease
    if ($Release) { Launch (Join-Path $publish 'GLink.Bridge.exe') @(('"' + $fixtureRoot + '"')) 'bridge-restart' }
    else { Launch $runtime @('bridge/bin/Release/net8.0/GLink.Bridge.dll',('"' + $fixtureRoot + '"')) 'bridge-restart' }
    $null = Wait-For {
        $envelope = Read-Json (Join-Path $mailbox 'state.json')
        if ($envelope.lease -and $envelope.lease -ne $oldLease) { $envelope }
    }
    Check ((SessionRequest $private.Clone()).phase -eq 'tested') 'saved identity survived a full Bridge restart'
    $processes[1].Kill()
    $processes[1].WaitForExit()
    if ($Release) { Launch (Join-Path $publish 'GLink.Server.exe') @('--dev') 'server-rotated' }
    else { Launch $runtime @('server/bin/Release/net8.0/GLink.Server.dll','--dev') 'server-rotated' }
    $null = Wait-For { try { (Rest 'https://127.0.0.1:27990' 'POST' '/v1/challenge' @{version=1}).StatusCode -eq 200 } catch { $false } }
    $rotation = SessionRequest $private.Clone()
    Check ($rotation.canReview -and $rotation.expectedPin -eq $printed -and $rotation.presentedPin.Length -eq 64 -and $rotation.presentedPin -ne $printed) 'a genuinely replaced LAN leaf blocked automatic reconnection'
    Check ((SessionRequest ($private + @{pin=$rotation.presentedPin; retryOf=$rotation.id})).phase -eq 'tested') 'approved replacement leaf was verified and remembered'
    $processes[$processes.Count - 1].Kill()
    $processes[$processes.Count - 1].WaitForExit()
    $env:GLINK_DIRECTORY_URL = ''
    $env:GLINK_LAN = '0'
    $env:GLINK_CERTIFICATE = Join-Path $fixtureRoot 'date-test.pfx'
    $env:GLINK_CERTIFICATE_PASSWORD = [guid]::NewGuid().ToString('N')
    foreach ($period in 'expired','future','valid') {
        $rsa = [Security.Cryptography.RSA]::Create(2048)
        $req = [Security.Cryptography.X509Certificates.CertificateRequest]::new('CN=other.invalid', $rsa,
            [Security.Cryptography.HashAlgorithmName]::SHA256, [Security.Cryptography.RSASignaturePadding]::Pkcs1)
        $now = [DateTimeOffset]::UtcNow
        $start = if ($period -eq 'future') { $now.AddDays(1) } else { $now.AddDays(-2) }
        $end = if ($period -eq 'expired') { $now.AddDays(-1) } else { $now.AddDays(2) }
        $leaf = $req.CreateSelfSigned($start,$end)
        $digest = $leaf.GetCertHashString([Security.Cryptography.HashAlgorithmName]::SHA256)
        [IO.File]::WriteAllBytes($env:GLINK_CERTIFICATE, $leaf.Export('Pfx',$env:GLINK_CERTIFICATE_PASSWORD))
        $leaf.Dispose()
        $rsa.Dispose()
        if ($Release) { Launch (Join-Path $publish 'GLink.Server.exe') @('--headless') "date-$period" }
        else { Launch $runtime @('server/bin/Release/net8.0/GLink.Server.dll') "date-$period" }
        $null = Wait-For { Select-String -LiteralPath (Join-Path $fixtureRoot "date-$period.log") -Pattern 'Now listening' -Quiet }
        $test = @{action='test'; host='localhost'; port=$published.port}
        if ($period -eq 'valid') {
            $invalidName = SessionRequest $test.Clone()
            Check ($invalidName.phase -eq 'error' -and $invalidName.error -match 'NameMismatch' -and $invalidName.error -match 'ChainErrors') 'normal Windows validation reports both a mismatched hostname and an untrusted chain'
            Check ((SessionRequest ($test + @{pin=$digest})).phase -eq 'tested') 'an exact, in-date independent pin authenticates a self-signed leaf with a different SAN'
        } else {
            $invalidDate = SessionRequest ($test + @{pin=$digest})
            Check ($invalidDate.phase -eq 'error' -and -not $invalidDate.canReview -and $invalidDate.error -match 'validity period') "$period certificate blocked even with its exact SHA-256"
        }
        $processes[$processes.Count - 1].Kill()
        $processes[$processes.Count - 1].WaitForExit()
    }
    if ($CheckManaged) {
        if (-not $Release) { throw 'Provide published executables for the managed hosting check.' }
        $env:GLINK_DIRECTORY_URL = $options.directory
        $env:GLINK_PUBLIC_HOST = 'auto'
        Remove-Item Env:GLINK_DIRECTORY_TOKEN -ErrorAction SilentlyContinue
        & (Join-Path $PSScriptRoot 'launcher-smoke.ps1') -Release $publish -Fixture (Join-Path $fixtureRoot 'managed') -CheckDirectory
    }
} finally {
    foreach ($process in $processes) {
        $process.Refresh()
        if (-not $process.HasExited) { $process.Kill(); $process.WaitForExit() }
    }
    Remove-Item -LiteralPath $env:GLINK_MASTER_KEY -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath (Join-Path $fixtureRoot 'date-test.pfx') -ErrorAction SilentlyContinue
}
