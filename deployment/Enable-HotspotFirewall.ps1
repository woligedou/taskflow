$ErrorActionPreference = 'Stop'
$ruleName = 'TaskFlow-Hotspot-8082'
if (-not (Get-NetFirewallRule -Name $ruleName -ErrorAction SilentlyContinue)) {
    New-NetFirewallRule -Name $ruleName -DisplayName 'TaskFlow hotspot access 8082' -Direction Inbound -Action Allow -Protocol TCP -LocalPort 8082 -LocalAddress 192.168.137.1 -RemoteAddress 192.168.137.0/24 -Profile Any | Out-Null
}
