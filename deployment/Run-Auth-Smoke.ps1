param(
    [string]$MySqlHome = "E:\TaskFlowMySQL97",
    [string]$TomcatHome = $env:TASKFLOW_TOMCAT_HOME,
    [string]$JavaExe = "D:\IDEA\Oracle openjdk\bin\java.exe",
    [int]$DatabasePort = 33307,
    [int]$TomcatPort = 8081,
    [string]$WebSocketAllowedOrigins = "",
    [switch]$IncludeProjectChecks,
    [switch]$IncludeTaskChecks,
    [switch]$IncludeBoardChecks,
    [switch]$IncludeChecklistChecks,
    [switch]$IncludeCommentChecks,
    [switch]$IncludeNotificationChecks,
    [switch]$IncludeAdminChecks,
    [switch]$IncludeWebSocketChecks,
    [switch]$HoldForWebCheck
)

$ErrorActionPreference = "Stop"
$workspace = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot "..")).Path
$mysqlExe = Join-Path $MySqlHome "bin\mysql.exe"
$mysqldExe = Join-Path $MySqlHome "bin\mysqld.exe"
$mysqladminExe = Join-Path $MySqlHome "bin\mysqladmin.exe"
if ([string]::IsNullOrWhiteSpace($TomcatHome)) {
    throw "Pass the verified Tomcat 10.1.63 installation path in -TomcatHome."
}
$databaseName = "taskflow_auth_test"
$shutdownPort = $TomcatPort + 10000
if ([string]::IsNullOrWhiteSpace($WebSocketAllowedOrigins)) {
    $WebSocketAllowedOrigins = "http://127.0.0.1:$TomcatPort"
}
$tempRootParent = Join-Path $env:LOCALAPPDATA "Temp"
$tempRoot = Join-Path $tempRootParent ("TaskFlow-AUTH02-" + [guid]::NewGuid().ToString("N"))
$mysqlData = Join-Path $tempRoot "mysql-data"
$tomcatBase = Join-Path $tempRoot "tomcat"
$tomcatTemp = Join-Path $tempRoot "tomcat-temp"
$mysqlProcess = $null
$tomcatProcess = $null
$tempRootCreated = $false
$savedEnvironment = @{}

function Assert-FreePort {
    param([int]$Port)
    $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $Port)
    try {
        $listener.Start()
    }
    catch {
        throw "Required loopback port $Port is already in use."
    }
    finally {
        $listener.Stop()
    }
}

function Wait-ForPort {
    param(
        [int]$Port,
        [System.Diagnostics.Process]$Process,
        [string]$Name
    )
    for ($attempt = 0; $attempt -lt 60; $attempt++) {
        if ($Process.HasExited) {
            throw "$Name exited before opening its loopback port."
        }
        $client = [System.Net.Sockets.TcpClient]::new()
        try {
            $client.Connect("127.0.0.1", $Port)
            return
        }
        catch {
            Start-Sleep -Milliseconds 500
        }
        finally {
            $client.Dispose()
        }
    }
    throw "$Name did not open its loopback port in time."
}

function Set-TestEnvironment {
    param([string]$Name, [string]$Value)
    if (-not $savedEnvironment.ContainsKey($Name)) {
        $savedEnvironment[$Name] = [Environment]::GetEnvironmentVariable($Name, "Process")
    }
    [Environment]::SetEnvironmentVariable($Name, $Value, "Process")
}

foreach ($path in @(
        $mysqldExe,
        $mysqlExe,
        $mysqladminExe,
        (Join-Path $TomcatHome "bin\bootstrap.jar"),
        (Join-Path $TomcatHome "bin\tomcat-juli.jar"),
        (Join-Path $TomcatHome "conf\server.xml"),
        $JavaExe,
        (Join-Path $workspace "backend\target\ROOT.war")
    )) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "Required local test file is missing: $path"
    }
}

foreach ($port in @($DatabasePort, $TomcatPort, $shutdownPort)) {
    if ($port -lt 1024 -or $port -gt 65535) {
        throw "Use non-privileged test ports."
    }
    Assert-FreePort $port
}

try {
    if (Test-Path -LiteralPath $tempRoot) {
        throw "A temporary test path collision was detected."
    }
    New-Item -ItemType Directory -Path $tempRoot -ErrorAction Stop | Out-Null
    $tempRootCreated = $true
    New-Item -ItemType Directory -Path $mysqlData, $tomcatTemp -ErrorAction Stop | Out-Null

    & $mysqldExe --no-defaults "--basedir=$MySqlHome" "--datadir=$mysqlData" --initialize-insecure --console
    if ($LASTEXITCODE -ne 0) {
        throw "MySQL could not initialize the new disposable datadir."
    }

    $mysqlProcess = Start-Process `
        -FilePath $mysqldExe `
        -ArgumentList @(
            "--no-defaults",
            "--basedir=$MySqlHome",
            "--datadir=$mysqlData",
            "--bind-address=127.0.0.1",
            "--port=$DatabasePort",
            "--mysqlx=0",
            "--console"
        ) `
        -WorkingDirectory (Join-Path $MySqlHome "bin") `
        -WindowStyle Hidden `
        -RedirectStandardOutput (Join-Path $tempRoot "mysql.stdout.log") `
        -RedirectStandardError (Join-Path $tempRoot "mysql.stderr.log") `
        -PassThru
    Wait-ForPort $DatabasePort $mysqlProcess "Disposable MySQL"

    $createDatabase = "CREATE DATABASE $databaseName CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci"
    & $mysqlExe --no-defaults --protocol=TCP --host=127.0.0.1 "--port=$DatabasePort" --user=root "--execute=$createDatabase"
    if ($LASTEXITCODE -ne 0) {
        throw "Could not create the isolated test database."
    }

    $schema = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $workspace "database\schema.sql")
    $schema | & $mysqlExe --no-defaults --protocol=TCP --host=127.0.0.1 `
        "--port=$DatabasePort" --user=root "--database=$databaseName"
    if ($LASTEXITCODE -ne 0) {
        throw "The project schema did not initialize in the isolated test database."
    }
    & $mysqlExe --no-defaults --protocol=TCP --host=127.0.0.1 `
        "--port=$DatabasePort" --user=root "--database=$databaseName" `
        "--execute=SELECT COUNT(*) FROM schema_migration"
    if ($LASTEXITCODE -ne 0) {
        throw "The disposable database does not contain the initialized project schema."
    }

    New-Item -ItemType Directory -Path $tomcatBase -ErrorAction Stop | Out-Null
    Copy-Item -LiteralPath (Join-Path $TomcatHome "conf") -Destination $tomcatBase -Recurse
    $serverXmlPath = Join-Path $tomcatBase "conf\server.xml"
    $serverXml = Get-Content -Raw -Encoding UTF8 -LiteralPath $serverXmlPath
    if (($serverXml -notmatch '<Server port="8005"') -or
            ($serverXml -notmatch '<Connector port="8080"')) {
        throw "The installed Tomcat server.xml no longer matches the expected baseline."
    }
    $serverXml = $serverXml.Replace('<Server port="8005"', "<Server port=`"$shutdownPort`"")
    $serverXml = $serverXml.Replace(
        '<Connector port="8080"',
        "<Connector address=`"127.0.0.1`" port=`"$TomcatPort`""
    )
    [System.IO.File]::WriteAllText($serverXmlPath, $serverXml, [System.Text.UTF8Encoding]::new($false))
    New-Item -ItemType Directory -Path @(
        (Join-Path $tomcatBase "logs"),
        (Join-Path $tomcatBase "work"),
        (Join-Path $tomcatBase "webapps")
    ) -ErrorAction Stop | Out-Null
    Copy-Item -LiteralPath (Join-Path $workspace "backend\target\ROOT.war") `
        -Destination (Join-Path $tomcatBase "webapps\ROOT.war")

    Set-TestEnvironment "CATALINA_HOME" $TomcatHome
    Set-TestEnvironment "CATALINA_BASE" $tomcatBase
    Set-TestEnvironment "CATALINA_TMPDIR" $tomcatTemp
    Set-TestEnvironment "TASKFLOW_DB_URL" "jdbc:mysql://127.0.0.1:${DatabasePort}/${databaseName}"
    Set-TestEnvironment "TASKFLOW_DB_USER" "root"
    Set-TestEnvironment "TASKFLOW_DB_PASSWORD" ""
    Set-TestEnvironment "TASKFLOW_WS_ALLOWED_ORIGINS" $WebSocketAllowedOrigins
    $jwtSecretBytes = New-Object byte[] 48
    $random = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $random.GetBytes($jwtSecretBytes)
    }
    finally {
        $random.Dispose()
    }
    Set-TestEnvironment "TASKFLOW_JWT_SECRET" ([Convert]::ToBase64String($jwtSecretBytes))
    Set-TestEnvironment "TASKFLOW_ADMIN_USERNAME" ("admin" + [guid]::NewGuid().ToString("N"))
    Set-TestEnvironment "TASKFLOW_ADMIN_PASSWORD" ("Admin-" + [guid]::NewGuid().ToString("N") + "Z9")

    $jdbcProbePath = Join-Path $tempRoot "JdbcProbe.java"
    $jdbcProbeSource = @'
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.SQLException;

public class JdbcProbe {
    public static void main(String[] args) throws Exception {
        try (Connection connection = DriverManager.getConnection(
                System.getenv("TASKFLOW_DB_URL"),
                System.getenv("TASKFLOW_DB_USER"),
                System.getenv("TASKFLOW_DB_PASSWORD"))) {
            try (var statement = connection.createStatement();
                 var result = statement.executeQuery("SELECT 1")) {
                if (!result.next() || result.getInt(1) != 1) {
                    System.exit(2);
                }
            }
        } catch (SQLException exception) {
            System.err.println("JDBC_PROBE_FAILED: " + exception.getClass().getName()
                    + ", SQLState=" + exception.getSQLState()
                    + ", vendorCode=" + exception.getErrorCode());
            System.exit(3);
        }
        System.out.println("JDBC_PROBE_OK");
    }
}
'@
    [System.IO.File]::WriteAllText($jdbcProbePath, $jdbcProbeSource, [System.Text.UTF8Encoding]::new($false))
    $mysqlConnector = Join-Path $workspace `
        "backend\target\ROOT\WEB-INF\lib\mysql-connector-j-26.10.0.jar"
    & $JavaExe --class-path $mysqlConnector $jdbcProbePath
    if ($LASTEXITCODE -ne 0) {
        throw "A direct Java/JDBC probe failed against the disposable database."
    }

    $classPath = (Join-Path $TomcatHome "bin\bootstrap.jar") + ";" +
        (Join-Path $TomcatHome "bin\tomcat-juli.jar")
    $tomcatProcess = Start-Process `
        -FilePath $JavaExe `
        -ArgumentList @(
            "-Dcatalina.home=$TomcatHome",
            "-Dcatalina.base=$tomcatBase",
            "-Djava.io.tmpdir=$tomcatTemp",
            "-classpath",
            $classPath,
            "org.apache.catalina.startup.Bootstrap",
            "start"
        ) `
        -WorkingDirectory $TomcatHome `
        -WindowStyle Hidden `
        -RedirectStandardOutput (Join-Path $tempRoot "tomcat.stdout.log") `
        -RedirectStandardError (Join-Path $tempRoot "tomcat.stderr.log") `
        -PassThru
    Wait-ForPort $TomcatPort $tomcatProcess "Disposable Tomcat"

    & (Join-Path $PSScriptRoot "Test-Health.ps1") `
        -BaseUrl "http://127.0.0.1:$TomcatPort" `
        -ExpectedDatabase UP
    & (Join-Path $PSScriptRoot "Test-Auth.ps1") `
        -BaseUrl "http://127.0.0.1:$TomcatPort" `
        -MysqlExe $mysqlExe `
        -DatabasePort $DatabasePort `
        -DatabaseName $databaseName
    & (Join-Path $PSScriptRoot "Bootstrap-Admin.ps1") -JavaExe $JavaExe
    & (Join-Path $PSScriptRoot "Test-Auth02.ps1") `
        -BaseUrl "http://127.0.0.1:$TomcatPort" `
        -MysqlExe $mysqlExe `
        -DatabasePort $DatabasePort `
        -DatabaseName $databaseName `
        -JavaExe $JavaExe
    if ($IncludeProjectChecks) {
        & (Join-Path $PSScriptRoot "Test-Project.ps1") `
            -BaseUrl "http://127.0.0.1:$TomcatPort" `
            -MysqlExe $mysqlExe `
            -DatabasePort $DatabasePort `
            -DatabaseName $databaseName
    }
    if ($IncludeTaskChecks) {
        & (Join-Path $PSScriptRoot "Test-Task.ps1") `
            -BaseUrl "http://127.0.0.1:$TomcatPort" `
            -MysqlExe $mysqlExe `
            -DatabasePort $DatabasePort `
            -DatabaseName $databaseName
    }
    if ($IncludeBoardChecks) {
        & (Join-Path $PSScriptRoot "Test-Board.ps1") `
            -BaseUrl "http://127.0.0.1:$TomcatPort" `
            -MysqlExe $mysqlExe `
            -DatabasePort $DatabasePort `
            -DatabaseName $databaseName
    }
    if ($IncludeChecklistChecks) {
        & (Join-Path $PSScriptRoot "Test-Checklist.ps1") `
            -BaseUrl "http://127.0.0.1:$TomcatPort" `
            -MysqlExe $mysqlExe `
            -DatabasePort $DatabasePort `
            -DatabaseName $databaseName
    }
    if ($IncludeCommentChecks) {
        & (Join-Path $PSScriptRoot "Test-Comment.ps1") `
            -BaseUrl "http://127.0.0.1:$TomcatPort" `
            -MysqlExe $mysqlExe `
            -DatabasePort $DatabasePort `
            -DatabaseName $databaseName
    }
    if ($IncludeNotificationChecks) {
        & (Join-Path $PSScriptRoot "Test-Notification.ps1") `
            -BaseUrl "http://127.0.0.1:$TomcatPort" `
            -MysqlExe $mysqlExe `
            -DatabasePort $DatabasePort `
            -DatabaseName $databaseName
    }
    if ($IncludeAdminChecks) {
        & (Join-Path $PSScriptRoot "Test-Admin.ps1") `
            -BaseUrl "http://127.0.0.1:$TomcatPort" `
            -MysqlExe $mysqlExe `
            -DatabasePort $DatabasePort `
            -DatabaseName $databaseName
    }
    if ($IncludeWebSocketChecks) {
        & (Join-Path $PSScriptRoot "Test-WebSocket.ps1") `
            -BaseUrl "http://127.0.0.1:$TomcatPort" `
            -MysqlExe $mysqlExe `
            -DatabasePort $DatabasePort `
            -DatabaseName $databaseName
    }
    if ($HoldForWebCheck) {
        Write-Output "Disposable auth services remain available for browser verification. Press Enter to stop and clean them."
        [void][Console]::ReadLine()
    }
}
catch {
    Write-Output ("Smoke test failure type: " + $_.Exception.GetType().Name)
    Write-Output ("Smoke test failure: " + $_.Exception.Message)
    $logPaths = @(
        (Join-Path $tempRoot "mysql.stderr.log"),
        (Join-Path $tempRoot "mysql.stdout.log"),
        (Join-Path $tempRoot "tomcat.stderr.log"),
        (Join-Path $tempRoot "tomcat.stdout.log")
    )
    $logPaths += @(Get-ChildItem -LiteralPath (Join-Path $tomcatBase "logs") `
        -Filter "catalina.*.log" -File -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending |
        Select-Object -First 1 |
        Select-Object -ExpandProperty FullName)
    foreach ($logPath in $logPaths) {
        if (Test-Path -LiteralPath $logPath -PathType Leaf) {
            Write-Output "Recent log: $logPath"
            Get-Content -LiteralPath $logPath -Tail 40
        }
    }
    throw
}
finally {
    if ($null -ne $tomcatProcess -and -not $tomcatProcess.HasExited) {
        $stopArguments = @(
            "-Dcatalina.home=$TomcatHome",
            "-Dcatalina.base=$tomcatBase",
            "-Djava.io.tmpdir=$tomcatTemp",
            "-classpath",
            ((Join-Path $TomcatHome "bin\bootstrap.jar") + ";" + (Join-Path $TomcatHome "bin\tomcat-juli.jar")),
            "org.apache.catalina.startup.Bootstrap",
            "stop"
        )
        $stopProcess = Start-Process -FilePath $JavaExe -ArgumentList $stopArguments `
            -WorkingDirectory $TomcatHome -WindowStyle Hidden -PassThru -Wait
        $tomcatProcess.WaitForExit(15000) | Out-Null
        $tomcatProcess.Refresh()
        if (-not $tomcatProcess.HasExited) {
            Stop-Process -Id $tomcatProcess.Id -Force -ErrorAction SilentlyContinue
            $tomcatProcess.WaitForExit(10000) | Out-Null
        }
    }

    if ($null -ne $mysqlProcess -and -not $mysqlProcess.HasExited) {
        try {
            Start-Process -FilePath $mysqladminExe -ArgumentList @(
                "--no-defaults",
                "--protocol=TCP",
                "--host=127.0.0.1",
                "--port=$DatabasePort",
                "--user=root",
                "shutdown"
            ) -WindowStyle Hidden -PassThru -Wait | Out-Null
        }
        catch {
            Stop-Process -Id $mysqlProcess.Id -Force -ErrorAction SilentlyContinue
        }
        $mysqlProcess.WaitForExit(15000) | Out-Null
        $mysqlProcess.Refresh()
        if (-not $mysqlProcess.HasExited) {
            Stop-Process -Id $mysqlProcess.Id -Force -ErrorAction SilentlyContinue
            $mysqlProcess.WaitForExit(10000) | Out-Null
        }
    }

    $processesStopped = (
        ($null -eq $tomcatProcess -or $tomcatProcess.HasExited) -and
        ($null -eq $mysqlProcess -or $mysqlProcess.HasExited)
    )

    foreach ($entry in $savedEnvironment.GetEnumerator()) {
        [Environment]::SetEnvironmentVariable($entry.Key, $entry.Value, "Process")
    }

    if ($tempRootCreated -and (Test-Path -LiteralPath $tempRoot)) {
        if (-not $processesStopped) {
            throw "A test process is still active; preserving its temporary directory."
        }
        $resolvedTemp = (Resolve-Path -LiteralPath $tempRoot).Path
        $resolvedParent = (Resolve-Path -LiteralPath $tempRootParent).Path.TrimEnd('\') + '\'
        if (-not $resolvedTemp.StartsWith($resolvedParent, [System.StringComparison]::OrdinalIgnoreCase)) {
            throw "Refusing to remove a test directory outside the local temporary root."
        }
        if ((Split-Path -Leaf $resolvedTemp) -notlike "TaskFlow-AUTH02-*") {
            throw "Refusing to remove a directory that is not this task's temporary root."
        }
        Remove-Item -LiteralPath $resolvedTemp -Recurse -Force
    }
}
