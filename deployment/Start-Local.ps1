param(
    [string]$RuntimeRoot = (Join-Path $env:LOCALAPPDATA 'TaskFlowDemo'),
    [string]$MySqlHome = 'E:\TaskFlowMySQL97',
    [string]$TomcatHome = 'E:\开发工具\JavaWeb服务器\apache-tomcat-10.1.63',
    [string]$JavaHome = 'E:\开发工具\uni-app安卓开发\HBuilderX\plugins\amazon-corretto',
    [string]$HotspotAddress = '192.168.137.1',
    [string]$OllamaModelsDir = '',
    [string]$OllamaModel = '',
    [switch]$DisableLocalAi
)
$ErrorActionPreference = 'Stop'
$workspace = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$dbPort = 33308
$httpPort = 8082
$hotspotEnabled = [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() |
    Where-Object { $_.OperationalStatus -eq 'Up' } |
    ForEach-Object { $_.GetIPProperties().UnicastAddresses } |
    Where-Object { $_.Address.ToString() -eq $HotspotAddress }
$base = Join-Path $RuntimeRoot 'tomcat'
$data = Join-Path $RuntimeRoot 'mysql-data'
$stateFile = Join-Path $RuntimeRoot 'processes.json'
$secretFile = Join-Path $RuntimeRoot 'secrets.dpapi.json'
$saved = @{}
$started = @()
$aiWarmupEndpoint = $null
$aiWarmupModel = $null
function Set-LocalEnvironment($Name, $Value) {
    if (-not $saved.ContainsKey($Name)) { $saved[$Name] = [Environment]::GetEnvironmentVariable($Name) }
    [Environment]::SetEnvironmentVariable($Name, $Value, 'Process')
}
function Wait-LocalPort($Port, $Process) {
    for ($i = 0; $i -lt 120; $i++) {
        if ($Process.HasExited) { throw "Process exited before port $Port opened. Check $RuntimeRoot logs." }
        $client = [Net.Sockets.TcpClient]::new()
        try { $client.Connect('127.0.0.1', $Port); return } catch { Start-Sleep -Milliseconds 500 } finally { $client.Dispose() }
    }
    throw "Timed out waiting for port $Port."
}
function New-LocalSecret {
    $bytes = New-Object byte[] 48
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    try { $rng.GetBytes($bytes) } finally { $rng.Dispose() }
    return [Convert]::ToBase64String($bytes)
}
function Unprotect-Local($Value) {
    return [Net.NetworkCredential]::new('', (ConvertTo-SecureString $Value)).Password
}
if (Test-Path $stateFile) {
    $state = Get-Content -Raw $stateFile | ConvertFrom-Json
    foreach ($entry in $state.processes) {
        $p = Get-Process -Id $entry.id -ErrorAction SilentlyContinue
        if ($p -and $p.StartTime.ToUniversalTime().Ticks.ToString() -eq $entry.started) {
            throw 'Local services are already running. Use Stop-Local.ps1 before starting again.'
        }
    }
}
foreach ($file in @("$MySqlHome\bin\mysqld.exe", "$MySqlHome\bin\mysql.exe", "$TomcatHome\bin\bootstrap.jar", "$JavaHome\bin\java.exe", "$workspace\backend\target\ROOT.war")) {
    if (-not (Test-Path -LiteralPath $file)) { throw "Required file missing: $file" }
}
foreach ($port in @($dbPort, $httpPort)) {
    $listener = [Net.Sockets.TcpListener]::new([Net.IPAddress]::Any, $port)
    try { $listener.Start() } finally { $listener.Stop() }
}
try {
    New-Item -ItemType Directory -Force -Path $RuntimeRoot | Out-Null
    if (-not (Test-Path $secretFile)) {
        if (Test-Path $data) { throw 'Database exists without its secret file. Refusing to reinitialize it.' }
        @{ db = (ConvertTo-SecureString (New-LocalSecret) -AsPlainText -Force | ConvertFrom-SecureString); jwt = (ConvertTo-SecureString (New-LocalSecret) -AsPlainText -Force | ConvertFrom-SecureString) } | ConvertTo-Json | Set-Content -Encoding UTF8 $secretFile
    }
    $secrets = Get-Content -Raw $secretFile | ConvertFrom-Json
    $password = Unprotect-Local $secrets.db
    $fresh = -not (Test-Path $data)
    if ($fresh) {
        New-Item -ItemType Directory $data | Out-Null
        & "$MySqlHome\bin\mysqld.exe" --no-defaults "--basedir=$MySqlHome" "--datadir=$data" --initialize-insecure --console
        if ($LASTEXITCODE -ne 0) { throw 'MySQL initialization failed; do not reuse a partially initialized directory.' }
    }
    $db = Start-Process "$MySqlHome\bin\mysqld.exe" -ArgumentList @('--no-defaults', "--basedir=$MySqlHome", "--datadir=$data", '--bind-address=127.0.0.1', "--port=$dbPort", '--mysqlx=0', '--console') -WindowStyle Hidden -RedirectStandardOutput "$RuntimeRoot\mysql.stdout.log" -RedirectStandardError "$RuntimeRoot\mysql.stderr.log" -PassThru
    $started += $db
    Wait-LocalPort $dbPort $db
    $mysqlArgs = @('--no-defaults', '--protocol=TCP', '--host=127.0.0.1', "--port=$dbPort", '--user=root', '--default-character-set=utf8mb4')
    if ($fresh) {
        "ALTER USER 'root'@'localhost' IDENTIFIED BY '$password';" | & "$MySqlHome\bin\mysql.exe" @mysqlArgs
        if ($LASTEXITCODE -ne 0) { throw 'Could not secure the new local database.' }
    }
    Set-LocalEnvironment 'MYSQL_PWD' $password
    "CREATE DATABASE IF NOT EXISTS taskflow_demo CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;" | & "$MySqlHome\bin\mysql.exe" @mysqlArgs
    if ($LASTEXITCODE -ne 0) { throw 'Could not open the demo database.' }
    $initialized = "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='taskflow_demo';" | & "$MySqlHome\bin\mysql.exe" @mysqlArgs --batch --skip-column-names
    if ($LASTEXITCODE -ne 0) { throw 'Could not inspect the demo schema.' }
    if ([int]$initialized -eq 0) {
        Get-Content -Raw -Encoding UTF8 "$workspace\database\schema.sql" | & "$MySqlHome\bin\mysql.exe" @mysqlArgs --database=taskflow_demo
        if ($LASTEXITCODE -ne 0) { throw 'Schema initialization failed.' }
    }
    if (-not (Test-Path "$base\conf")) {
        New-Item -ItemType Directory -Force $base | Out-Null
        Copy-Item -LiteralPath "$TomcatHome\conf" -Destination $base -Recurse
    }
    $xml = [xml](Get-Content -Raw "$base\conf\server.xml")
    $xml.Server.SetAttribute('port', '-1')
    $httpConnector = $xml.Server.Service.Connector | Select-Object -First 1
    foreach ($connector in @($xml.Server.Service.Connector)) {
        [void]$connector.ParentNode.RemoveChild($connector)
    }
    $httpConnector.SetAttribute('address', '0.0.0.0')
    $httpConnector.SetAttribute('port', "$httpPort")
    [void]$xml.Server.Service.AppendChild($httpConnector)
    $xml.Save("$base\conf\server.xml")
    New-Item -ItemType Directory -Force "$base\logs", "$base\work", "$base\temp", "$base\webapps" | Out-Null
    Copy-Item -LiteralPath "$workspace\backend\target\ROOT.war" -Destination "$base\webapps\ROOT.war" -Force
    Set-LocalEnvironment 'TASKFLOW_DB_URL' "jdbc:mysql://127.0.0.1:$dbPort/taskflow_demo"
    Set-LocalEnvironment 'TASKFLOW_DB_USER' 'root'
    Set-LocalEnvironment 'TASKFLOW_DB_PASSWORD' $password
    Set-LocalEnvironment 'TASKFLOW_JWT_SECRET' (Unprotect-Local $secrets.jwt)
    $lanIps = @([Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() |
        Where-Object { $_.OperationalStatus -eq 'Up' } |
        ForEach-Object { $_.GetIPProperties().UnicastAddresses } |
        ForEach-Object { $_.Address.ToString() } |
        Where-Object { $_ -match '^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)' })
    $originSet = [ordered]@{
        "http://127.0.0.1:$httpPort" = $true
        "http://localhost" = $true
        "http://localhost:$httpPort" = $true
        "http://127.0.0.1:5173" = $true
        "http://localhost:5173" = $true
    }
    foreach ($lanIp in $lanIps) { $originSet["http://${lanIp}:$httpPort"] = $true }
    $wsOrigins = ($originSet.Keys -join ',')
    Set-LocalEnvironment 'TASKFLOW_WS_ALLOWED_ORIGINS' $wsOrigins
    # AI proxy: respect caller env or DPAPI secrets; otherwise auto-wire a local Ollama model when available.
    if ($secrets.PSObject.Properties['aiEndpoint'] -and -not [string]::IsNullOrWhiteSpace($secrets.aiEndpoint)) {
        if (-not $env:TASKFLOW_AI_ENDPOINT) { Set-LocalEnvironment 'TASKFLOW_AI_ENDPOINT' ([string]$secrets.aiEndpoint).Trim() }
        if ($secrets.PSObject.Properties['aiModel'] -and $secrets.aiModel -and -not $env:TASKFLOW_AI_MODEL) {
            Set-LocalEnvironment 'TASKFLOW_AI_MODEL' ([string]$secrets.aiModel).Trim()
        }
        if ($secrets.PSObject.Properties['aiKey'] -and $secrets.aiKey -and -not $env:TASKFLOW_AI_API_KEY) {
            Set-LocalEnvironment 'TASKFLOW_AI_API_KEY' (Unprotect-Local $secrets.aiKey)
        }
    }
    if (-not $DisableLocalAi -and [string]::IsNullOrWhiteSpace($env:TASKFLOW_AI_ENDPOINT)) {
        try {
            $ollamaExe = Join-Path $env:LOCALAPPDATA 'Programs\Ollama\ollama.exe'
            if (-not (Test-Path -LiteralPath $ollamaExe)) {
                $ollamaCmd = Get-Command ollama.exe -ErrorAction SilentlyContinue
                if ($ollamaCmd) { $ollamaExe = $ollamaCmd.Source } else { $ollamaExe = $null }
            }
            if ($ollamaExe) {
                $tags = $null
                try { $tags = Invoke-RestMethod -NoProxy -Uri 'http://127.0.0.1:11434/api/tags' -TimeoutSec 3 } catch { }
                if (-not $tags) {
                    $modelsDir = $OllamaModelsDir
                    if ([string]::IsNullOrWhiteSpace($modelsDir)) { $modelsDir = $env:OLLAMA_MODELS }
                    if ([string]::IsNullOrWhiteSpace($modelsDir) -and (Test-Path -LiteralPath 'E:\Ollama\models')) { $modelsDir = 'E:\Ollama\models' }
                    if ([string]::IsNullOrWhiteSpace($modelsDir)) { $modelsDir = Join-Path $env:USERPROFILE '.ollama\models' }
                    Set-LocalEnvironment 'OLLAMA_MODELS' $modelsDir
                    Set-LocalEnvironment 'OLLAMA_HOST' '127.0.0.1:11434'
                    Set-LocalEnvironment 'OLLAMA_KEEP_ALIVE' '60m'
                    $ollamaProc = Start-Process $ollamaExe -ArgumentList @('serve') -WindowStyle Hidden -RedirectStandardOutput "$RuntimeRoot\ollama.stdout.log" -RedirectStandardError "$RuntimeRoot\ollama.stderr.log" -PassThru
                    $started += $ollamaProc
                    for ($i = 0; $i -lt 40; $i++) {
                        if ($ollamaProc.HasExited) { throw "Ollama exited early. Check $RuntimeRoot\ollama.stderr.log" }
                        try { $tags = Invoke-RestMethod -NoProxy -Uri 'http://127.0.0.1:11434/api/tags' -TimeoutSec 2; if ($tags) { break } } catch { }
                        Start-Sleep -Milliseconds 500
                    }
                }
                if ($tags -and $tags.models -and @($tags.models).Count -gt 0) {
                    $availableNames = @($tags.models | ForEach-Object { [string]$_.name })
                    $wanted = $OllamaModel
                    if ([string]::IsNullOrWhiteSpace($wanted)) { $wanted = $env:TASKFLOW_AI_MODEL }
                    $selectedModel = $null
                    if (-not [string]::IsNullOrWhiteSpace($wanted) -and ($availableNames -contains $wanted)) {
                        $selectedModel = $wanted
                    } elseif (-not [string]::IsNullOrWhiteSpace($wanted)) {
                        $selectedModel = $availableNames | Where-Object { $_ -eq "${wanted}:latest" -or $_ -like "${wanted}:*" } | Select-Object -First 1
                    }
                    if (-not $selectedModel -and ($availableNames -contains 'my-ai:latest')) { $selectedModel = 'my-ai:latest' }
                    if (-not $selectedModel) { $selectedModel = $availableNames[0] }
                    if ($selectedModel) {
                        Set-LocalEnvironment 'TASKFLOW_AI_ENDPOINT' 'http://127.0.0.1:11434/v1/chat/completions'
                        Set-LocalEnvironment 'TASKFLOW_AI_MODEL' $selectedModel
                        Set-LocalEnvironment 'TASKFLOW_AI_API_KEY' 'ollama-local'
                        if (-not $env:TASKFLOW_AI_TIMEOUT_MS) { Set-LocalEnvironment 'TASKFLOW_AI_TIMEOUT_MS' '90000' }
                        if (-not $env:TASKFLOW_AI_MAX_TOKENS) { Set-LocalEnvironment 'TASKFLOW_AI_MAX_TOKENS' '1024' }
                        if (-not $env:TASKFLOW_AI_REASONING_EFFORT) { Set-LocalEnvironment 'TASKFLOW_AI_REASONING_EFFORT' 'none' }
                        $aiWarmupEndpoint = 'http://127.0.0.1:11434/v1/chat/completions'
                        $aiWarmupModel = $selectedModel
                        Write-Output "Local AI enabled: Ollama model $selectedModel"
                    }
                } else {
                    Write-Output 'Local Ollama model list is empty or unreachable; AI endpoint left unconfigured.'
                }
            } else {
                Write-Output 'Ollama is not installed; AI endpoint left unconfigured.'
            }
        } catch {
            Write-Output "Local AI auto-setup skipped ($($_.Exception.Message)); Tomcat will start normally."
        }
    }
    Set-LocalEnvironment 'CATALINA_HOME' $TomcatHome
    Set-LocalEnvironment 'CATALINA_BASE' $base
    $cp = "$TomcatHome\bin\bootstrap.jar;$TomcatHome\bin\tomcat-juli.jar"
    $javaArgs = @("`"-Dcatalina.home=$TomcatHome`"", "`"-Dcatalina.base=$base`"", "`"-Djava.io.tmpdir=$base\temp`"", '-classpath', "`"$cp`"", 'org.apache.catalina.startup.Bootstrap', 'start')
    $tomcat = Start-Process "$JavaHome\bin\java.exe" -ArgumentList $javaArgs -WindowStyle Hidden -RedirectStandardOutput "$RuntimeRoot\tomcat.stdout.log" -RedirectStandardError "$RuntimeRoot\tomcat.stderr.log" -PassThru
    $started += $tomcat
    Wait-LocalPort $httpPort $tomcat
    $ready = $false
    for ($i = 0; $i -lt 60; $i++) {
        try {
            $health = Invoke-RestMethod -NoProxy "http://127.0.0.1:$httpPort/api/health" -TimeoutSec 3
            if ($health.data.database -eq 'UP') { $ready = $true; break }
        } catch { }
        Start-Sleep -Milliseconds 500
    }
    if (-not $ready) { throw 'Backend database health did not become UP.' }
    if ($aiWarmupEndpoint -and $aiWarmupModel) {
        try {
            $warmBody = @{ model = $aiWarmupModel; messages = @(@{ role = 'user'; content = 'Reply with OK.' }); max_tokens = 4; stream = $false; reasoning_effort = 'none' } | ConvertTo-Json -Depth 6
            Invoke-RestMethod -NoProxy -Method Post -Uri $aiWarmupEndpoint -ContentType 'application/json' -Body ([Text.Encoding]::UTF8.GetBytes($warmBody)) -TimeoutSec 120 | Out-Null
            Write-Output "AI model $aiWarmupModel is warmed up."
        } catch {
            Write-Output "AI model warm-up skipped ($($_.Exception.Message)); first question may take a little longer."
        }
    }
    if ($hotspotEnabled) {
        $hotspotHealth = Invoke-RestMethod -NoProxy "http://${HotspotAddress}:$httpPort/api/health" -TimeoutSec 5
        if ($hotspotHealth.data.application -ne 'UP' -or $hotspotHealth.data.database -ne 'UP') {
            throw 'Hotspot backend health is not UP.'
        }
    }
    @{ processes = @($started | ForEach-Object { @{ id = $_.Id; started = $_.StartTime.ToUniversalTime().Ticks.ToString() } }); url = "http://127.0.0.1:$httpPort/" } | ConvertTo-Json -Depth 4 | Set-Content -Encoding UTF8 $stateFile
    Write-Output "TaskFlow ready: http://127.0.0.1:$httpPort/"
    if ($hotspotEnabled) { Write-Output "Phone hotspot URL: http://${HotspotAddress}:$httpPort/" }
    Write-Output 'Register a new account. Demo data persists between restarts.'
} catch {
    if ($db -and $password) {
        Set-LocalEnvironment 'MYSQL_PWD' $password
        & "$MySqlHome\bin\mysqladmin.exe" --no-defaults --protocol=TCP --host=127.0.0.1 "--port=$dbPort" --user=root shutdown 2>$null
    }
    foreach ($p in $started) { if (-not $p.HasExited) { Stop-Process -Id $p.Id -ErrorAction SilentlyContinue } }
    throw
} finally {
    foreach ($key in $saved.Keys) { [Environment]::SetEnvironmentVariable($key, $saved[$key], 'Process') }
}
