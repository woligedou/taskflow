param([string]$RuntimeRoot = (Join-Path $env:LOCALAPPDATA 'TaskFlowDemo'))
$ErrorActionPreference = 'Stop'
$stateFile = Join-Path $RuntimeRoot 'processes.json'
if (-not (Test-Path $stateFile)) { Write-Output 'No recorded local services.'; return }
$state = Get-Content -Raw $stateFile | ConvertFrom-Json
$oldPassword = $env:MYSQL_PWD
try {
    $secrets = Get-Content -Raw (Join-Path $RuntimeRoot 'secrets.dpapi.json') | ConvertFrom-Json
    $env:MYSQL_PWD = [Net.NetworkCredential]::new('', (ConvertTo-SecureString $secrets.db)).Password
    & 'E:\TaskFlowMySQL97\bin\mysqladmin.exe' --no-defaults --protocol=TCP --host=127.0.0.1 --port=33308 --user=root shutdown 2>$null
} finally { $env:MYSQL_PWD = $oldPassword }
$entries = @($state.processes)
for ($i = $entries.Count - 1; $i -ge 0; $i--) {
    $entry = $entries[$i]
    $p = Get-Process -Id $entry.id -ErrorAction SilentlyContinue
    if ($p -and $p.StartTime.ToUniversalTime().Ticks.ToString() -eq $entry.started) {
        Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
        [void]$p.WaitForExit(10000)
    }
}
Remove-Item -LiteralPath $stateFile -Force
Write-Output 'Local services stopped. Database files retained.'
