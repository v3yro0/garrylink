param(
    [Parameter(Mandatory)] [string] $Bridge,
    [Parameter(Mandatory)] [string] $Fixture,
    [Parameter(Mandatory)] [string] $Fingerprint,
    [int] $Port = 27020,
    [string] $Address = '127.0.0.1',
    [switch] $ConfirmFirstUse
)

$ErrorActionPreference = 'Stop'
$bridgeExe = (Resolve-Path -LiteralPath $Bridge).Path
$fixtureRoot = [IO.Path]::GetFullPath($Fixture)
if (Test-Path -LiteralPath $fixtureRoot) { throw 'Use a new workspace fixture directory.' }
$mod = Join-Path $fixtureRoot 'garrysmod'
New-Item -ItemType Directory -Path $mod | Out-Null
Set-Content -LiteralPath (Join-Path $mod 'gameinfo.txt') -Value 'GLink test fixture'
$mailbox = Join-Path $mod 'data/glink/bridge'
$stateFile = Join-Path $mailbox 'state.json'
$requestFile = Join-Path $mailbox 'request.json'

function Wait-State([scriptblock] $Accept) {
    $deadline = [DateTime]::UtcNow.AddSeconds(8)
    while ([DateTime]::UtcNow -lt $deadline) {
        try {
            $state = Get-Content -LiteralPath $stateFile -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
            if (& $Accept $state) { return $state }
        } catch [System.Management.Automation.ItemNotFoundException] {
        } catch [System.IO.IOException] {
        }
        Start-Sleep -Milliseconds 100
    }
    throw 'Timed out waiting for the companion state.'
}

$process = Start-Process -FilePath $bridgeExe -ArgumentList ('"' + $fixtureRoot + '"') -WindowStyle Hidden -PassThru
try {
    $initial = Wait-State { param($value) $value.lease }
    $requestId = [guid]::NewGuid().ToString('N') + [guid]::NewGuid().ToString('N')
    $request = @{
        id = $requestId
        lease = $initial.lease
        action = 'test'
        host = $Address
        port = $Port
        pin = $(if ($ConfirmFirstUse) { '' } else { $Fingerprint })
    } | ConvertTo-Json -Compress
    $readLock = [IO.File]::Open($stateFile, 'Open', 'Read', 'Read')
    try {
        Set-Content -LiteralPath $requestFile -Value $request -Encoding utf8
        Start-Sleep -Milliseconds 6100
        $process.Refresh()
        if ($process.HasExited) { throw 'Bridge stopped while a reader held the current state file open.' }
    } finally { $readLock.Dispose() }

    $response = Wait-State { param($value) $value.state.id -eq $requestId -and $value.state.phase -ne 'progress' }
    if ($ConfirmFirstUse) {
        if ($response.state.phase -ne 'error' -or -not $response.state.canReview -or $response.state.expectedPin -or
            $response.state.presentedPin -ne $Fingerprint) { throw 'Unexpected first-use identity or trust policy.' }
        $first = $requestId
        $requestId = [guid]::NewGuid().ToString('N') + [guid]::NewGuid().ToString('N')
        $approved = @{lease=$initial.lease; id=$requestId; action='test'; host=$Address; port=$Port;
            retryOf=$first; pin=$response.state.presentedPin}
        [IO.File]::WriteAllText("$requestFile.pending", ($approved | ConvertTo-Json -Compress))
        [IO.File]::Move("$requestFile.pending", $requestFile, $true)
        $response = Wait-State { param($value) $value.state.id -eq $requestId -and $value.state.phase -ne 'progress' }
    }
    if ($response.state.phase -ne 'tested' -or $null -eq $response.state.pingMs) {
        throw "Bridge returned $($response.state.phase) during $($response.state.stage). $($response.state.error)"
    }
    if ($ConfirmFirstUse) { Write-Output "PASS first-use confirmation verified $($response.state.challenge.name) at ${Address}:$Port." }
    Write-Output 'PASS bridge recovered after a reader held the state file open'
} finally {
    $process.Refresh()
    if (-not $process.HasExited) { $process.Kill(); $process.WaitForExit() }
}
