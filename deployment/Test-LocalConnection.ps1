param(
    [string]$HotspotAddress = '192.168.137.1',
    [int]$Port = 8082
)
$ErrorActionPreference = 'Stop'
$addresses = @([Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() |
    Where-Object { $_.OperationalStatus -eq 'Up' } |
    ForEach-Object { $_.GetIPProperties().UnicastAddresses } |
    ForEach-Object { $_.Address.ToString() })
$targets = @('127.0.0.1')
if ($addresses -contains $HotspotAddress) { $targets += $HotspotAddress }
else { Write-Output "Hotspot address $HotspotAddress is inactive. Enable the PC hotspot before restarting TaskFlow." }
$failed = $false
foreach ($address in $targets) {
    $url = "http://${address}:$Port"
    try {
        $health = Invoke-RestMethod -NoProxy "$url/api/health" -TimeoutSec 5
        $page = Invoke-WebRequest -NoProxy "$url/" -TimeoutSec 5
        if ($health.code -ne 'OK' -or $health.data.application -ne 'UP' -or
            $health.data.database -ne 'UP' -or $page.StatusCode -ne 200 -or
            $page.Content -notmatch '<div id="app">') {
            throw 'Unexpected health or frontend response.'
        }
        Write-Output "$url : frontend HTTP 200, application UP, database UP"
    } catch {
        $failed = $true
        Write-Output "$url : FAILED ($($_.Exception.Message))"
    }
}
Write-Output 'PC-side checks do not prove phone HTTP/WebSocket connectivity. Open the hotspot URL on the phone to complete that gate.'
if ($failed) { exit 1 }
