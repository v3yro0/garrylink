param(
    [Parameter(Mandatory)][string]$Fixture,
    [Parameter(Mandatory)][string]$Release,
    [switch]$Production
)

$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath($Fixture)
if(Test-Path -LiteralPath $root){throw 'Choose a fresh fixture.'}
$package=(Resolve-Path -LiteralPath $Release).Path
$mailbox=Join-Path $root 'garrysmod/data/glink/bridge'
$null=New-Item -ItemType Directory $mailbox -Force
[IO.File]::WriteAllText((Join-Path $root 'garrysmod/gameinfo.txt'),'Security fixture')
$listener=[Net.Sockets.TcpListener]::new([Net.IPAddress]::Loopback,0)
$udp=[Net.Sockets.UdpClient]::new([Net.IPEndPoint]::new([Net.IPAddress]::Loopback,0))
$env:GLINK_LAN_DISCOVERY_PORT=[string]$udp.Client.LocalEndPoint.Port
$env:GLINK_FIXTURE_APPROVAL=if($Production){'allow'}else{'deny'}
function Read-Report($name,[scriptblock]$Expected){
    $until=[DateTime]::UtcNow.AddSeconds(8)
    while([DateTime]::UtcNow -lt $until){
        try {$data=Get-Content -LiteralPath (Join-Path $mailbox "$name.json") -Raw -ErrorAction Stop|ConvertFrom-Json}
        catch {$data=$null}
        if($data -and (& $Expected $data)){return $data}
        Start-Sleep -Milliseconds 100
    }
    throw 'Expected bridge response did not arrive.'
}
function Send($name,[hashtable]$body){
    $body.id=[guid]::NewGuid().ToString('N')+[guid]::NewGuid().ToString('N')
    $target=Join-Path $mailbox "$name.json"
    [IO.File]::WriteAllText("$target.pending",($body|ConvertTo-Json -Compress))
    [IO.File]::Move("$target.pending",$target,$true)
    return $body.id
}
function Check([bool]$condition,[string]$result){
    if(!$condition){throw $result}
    "PASS $result"
}

try{
    $listener.Start()
    $port=$listener.LocalEndpoint.Port
    $process=Start-Process -FilePath (Join-Path $package 'GLink.Bridge.exe') -ArgumentList ('"'+$root+'"') -WindowStyle Hidden -PassThru
    $state=Read-Report 'state' {param($x) $x.securityPolicy -eq 1}
    $body=@{lease=$state.lease;action='test';host='127.0.0.1';port=$port}
    if(!$Production){
        $fake=Send 'request' ($body+@{approved=$true})
        Start-Sleep -Milliseconds 700
        $after=Read-Report 'state' {param($x) $x.state.phase -eq 'idle'}
        Check ($after.state.id -ne $fake -and !$listener.Pending()) 'forged approval property and valid readable lease were rejected'
        $requestFile=Join-Path $mailbox 'request.json'
        $duplicateId=[guid]::NewGuid().ToString('N')+[guid]::NewGuid().ToString('N')
        [IO.File]::WriteAllText($requestFile,('{"id":"'+$duplicateId+'","action":"allow","action":"test","lease":"'+$state.lease+'","host":"127.0.0.1","port":'+$port+'}'))
        Start-Sleep -Milliseconds 650
        $after=Read-Report 'state' {param($x) $x.state.phase -eq 'idle'}
        Check ($after.state.id -ne $duplicateId -and !$listener.Pending()) 'ambiguous and malformed mailbox data produced no outbound connection'
    }
    $request=Send 'request' $body
    if($Production){
        $null=Read-Report 'state' {param($x) $x.state.id -eq $request -and $x.state.stage -eq 'approval'}
        Start-Sleep -Milliseconds 750
        Check (!$listener.Pending()) 'production executable ignored the fixture approval environment variable and waited for native consent'
    }else{
        $decline=Read-Report 'state' {param($x) $x.state.id -eq $request -and $x.state.phase -eq 'error'}
        Check ($decline.state.error -match 'declined' -and !$listener.Pending()) 'a declined native decision prevented TCP contact'
        $scan=Send 'discovery-request' @{action='lan';lease=$state.lease}
        $decline=Read-Report 'discovery' {param($x) $x.id -eq $scan}
        Check ($decline.error -match 'declined' -and $udp.Available -eq 0) 'a declined LAN scan produced no UDP traffic'
        $directory=Send 'discovery-request' @{action='internet';lease=$state.lease;directory="https://127.0.0.1:$port/"}
        $decline=Read-Report 'discovery' {param($x) $x.id -eq $directory}
        Check ($decline.error -match 'declined' -and !$listener.Pending()) 'a declined custom directory request produced no TCP traffic'
        $download=Send 'request' @{action='content';lease=$state.lease;text=('a'*64)}
        $denied=Read-Report 'state' {param($x) $x.state.id -eq $download}
        Check ($denied.state.error -match 'Connect to a server' -and !$listener.Pending()) 'a download without an approved session was rejected'
    }
}
finally{
    if($process -and !$process.HasExited){$process.Kill();$process.WaitForExit()}
    $listener.Stop()
    $udp.Dispose()
}
