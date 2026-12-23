param(
    [string]$BaseUrl = "http://127.0.0.1:8081",
    [string]$MysqlExe = "E:\TaskFlowMySQL97\bin\mysql.exe",
    [int]$DatabasePort = 33307,
    [string]$DatabaseName = "taskflow_auth_test",
    [string]$DatabaseUser = "root"
)

Add-Type -AssemblyName System.Net.Http

$uri = [uri]$BaseUrl
if ($uri.Scheme -ne "http" -or $uri.Host -notin @("127.0.0.1", "localhost")) {
    throw "AUTH-01 smoke tests may only target a local HTTP server."
}
if (-not (Test-Path -LiteralPath $MysqlExe -PathType Leaf)) {
    throw "MySQL client was not found at the configured local path."
}
if ($DatabasePort -lt 1024 -or $DatabasePort -gt 65535) {
    throw "Use a non-privileged port for the disposable test database."
}

$client = [System.Net.Http.HttpClient]::new()
$base = $BaseUrl.TrimEnd("/")
$username = "tf" + [guid]::NewGuid().ToString("N")
$password = "Test-" + [guid]::NewGuid().ToString("N")
$nickname = "TaskFlow smoke"
$checks = [System.Collections.Generic.List[string]]::new()

function Invoke-AuthRequest {
    param(
        [string]$Method,
        [string]$Path,
        [object]$Body,
        [string]$Token
    )

    $request = [System.Net.Http.HttpRequestMessage]::new(
        [System.Net.Http.HttpMethod]::new($Method),
        "$base$Path"
    )
    if ($null -ne $Body) {
        $json = ConvertTo-Json -InputObject $Body -Depth 8 -Compress
        $request.Content = [System.Net.Http.StringContent]::new(
            $json,
            [System.Text.Encoding]::UTF8,
            "application/json"
        )
    }
    if ($Token) {
        $request.Headers.Authorization =
            [System.Net.Http.Headers.AuthenticationHeaderValue]::new("Bearer", $Token)
    }

    try {
        $response = $client.SendAsync($request).GetAwaiter().GetResult()
        try {
            $bodyText = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
            $parsed = $bodyText | ConvertFrom-Json
            return [pscustomobject]@{
                Status = [int]$response.StatusCode
                Body = $parsed
                Raw = $bodyText
            }
        }
        finally {
            $response.Dispose()
        }
    }
    finally {
        $request.Dispose()
    }
}

function Assert-Response {
    param(
        [object]$Result,
        [int]$Status,
        [string]$Code,
        [string]$CheckName
    )
    if ($Result.Status -ne $Status -or $Result.Body.code -ne $Code) {
        throw "$CheckName failed: HTTP $($Result.Status), code $($Result.Body.code)."
    }
    if ($Result.Raw -match '(?i)"(?:password_hash|passwordHash|password)"\s*:|jdbc:mysql|SQLException|stack trace') {
        throw "$CheckName returned an internal field or diagnostic."
    }
    $checks.Add($CheckName)
}

function Invoke-Mysql {
    param([string[]]$Arguments)

    $stdoutPath = [System.IO.Path]::GetTempFileName()
    $stderrPath = [System.IO.Path]::GetTempFileName()
    try {
        $argumentLine = ($Arguments | ForEach-Object {
            '"' + $_.Replace('"', '\"') + '"'
        }) -join ' '
        $process = Start-Process -FilePath $MysqlExe -ArgumentList $argumentLine `
            -WindowStyle Hidden -PassThru -Wait `
            -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath
        $stdout = [System.IO.File]::ReadAllText($stdoutPath)
        $stderr = [System.IO.File]::ReadAllText($stderrPath)
        if ($process.ExitCode -ne 0) {
            throw "A read-only or disposable-database assertion failed: $($stderr.Trim())"
        }
        return $stdout.Trim()
    }
    finally {
        Remove-Item -LiteralPath $stdoutPath, $stderrPath -Force -ErrorAction SilentlyContinue
    }
}

try {
    $register = Invoke-AuthRequest -Method "POST" -Path "/api/auth/register" -Body @{
        username = $username
        password = $password
        nickname = $nickname
    }
    Assert-Response $register 201 "OK" "register"
    if ($register.Body.data.user.username -ne $username -or
            $register.Raw -match '(?i)"(?:password_hash|passwordHash|password)"\s*:') {
        throw "Register response did not match the safe user summary."
    }

    $safeUsername = $username.Replace("'", "''")
    $hashCheckSql = "SELECT CASE WHEN LEFT(password_hash, 7) IN " +
        "(CONCAT(CHAR(36),'2a',CHAR(36),'12',CHAR(36)), " +
        "CONCAT(CHAR(36),'2b',CHAR(36),'12',CHAR(36))) " +
        "THEN 1 ELSE 0 END FROM app_user WHERE username = '$safeUsername'"
    $mysqlArgs = @(
        "--no-defaults",
        "--protocol=TCP",
        "--host=127.0.0.1",
        "--port=$DatabasePort",
        "--user=$DatabaseUser",
        "--database=$DatabaseName",
        "--skip-column-names",
        "--execute=$hashCheckSql"
    )
    $hashCheck = Invoke-Mysql -Arguments $mysqlArgs
    if ($hashCheck -ne "1") {
        throw "The generated account password was not stored as a BCrypt hash."
    }
    $checks.Add("BCrypt password storage")

    $duplicate = Invoke-AuthRequest -Method "POST" -Path "/api/auth/register" -Body @{
        username = $username
        password = $password
        nickname = $nickname
    }
    Assert-Response $duplicate 409 "DUPLICATE" "duplicate username"

    $invalid = Invoke-AuthRequest -Method "POST" -Path "/api/auth/register" -Body @{
        username = "invalid"
        password = "short"
        nickname = $nickname
    }
    Assert-Response $invalid 400 "VALIDATION_ERROR" "field validation"

    $wrongPassword = Invoke-AuthRequest -Method "POST" -Path "/api/auth/login" -Body @{
        username = $username
        password = "Wrong-" + [guid]::NewGuid().ToString("N")
    }
    Assert-Response $wrongPassword 401 "UNAUTHENTICATED" "wrong password"

    $unknownUser = Invoke-AuthRequest -Method "POST" -Path "/api/auth/login" -Body @{
        username = "missing" + [guid]::NewGuid().ToString("N")
        password = $password
    }
    Assert-Response $unknownUser 401 "UNAUTHENTICATED" "unknown username"

    $login = Invoke-AuthRequest -Method "POST" -Path "/api/auth/login" -Body @{
        username = $username
        password = $password
        rememberMe = $false
    }
    Assert-Response $login 200 "OK" "login"
    $token = $login.Body.data.token
    if (-not $token -or $login.Body.data.tokenType -ne "Bearer" -or
            $login.Body.data.expiresInSeconds -ne 86400 -or
            $login.Body.data.user.username -ne $username -or
            $login.Raw -match '(?i)"(?:password_hash|passwordHash|password)"\s*:') {
        throw "Login response did not match the safe token/user contract."
    }

    $rememberedLogin = Invoke-AuthRequest -Method "POST" -Path "/api/auth/login" -Body @{
        username = $username
        password = $password
        rememberMe = $true
    }
    Assert-Response $rememberedLogin 200 "OK" "remembered login"
    if ($rememberedLogin.Body.data.expiresInSeconds -ne 604800) {
        throw "Remembered login did not receive the seven-day expiry."
    }

    $current = Invoke-AuthRequest -Method "GET" -Path "/api/users/me" -Token $token
    Assert-Response $current 200 "OK" "current user"
    if ($current.Body.data.user.username -ne $username) {
        throw "Current-user response did not identify the authenticated account."
    }

    $missingToken = Invoke-AuthRequest -Method "GET" -Path "/api/users/me"
    Assert-Response $missingToken 401 "UNAUTHENTICATED" "missing token"

    $protectedDefault = Invoke-AuthRequest -Method "GET" -Path "/api/projects"
    Assert-Response $protectedDefault 401 "UNAUTHENTICATED" "protected API default"

    $invalidToken = Invoke-AuthRequest -Method "GET" -Path "/api/users/me" -Token "not-a-valid-token"
    Assert-Response $invalidToken 401 "UNAUTHENTICATED" "invalid token"

    $tokenParts = $token.Split(".")
    $signatureFirstCharacter = if ($tokenParts[2][0] -eq "A") { "B" } else { "A" }
    $tamperedToken = $tokenParts[0] + "." + $tokenParts[1] + "." +
        $signatureFirstCharacter + $tokenParts[2].Substring(1)
    $tampered = Invoke-AuthRequest -Method "GET" -Path "/api/users/me" -Token $tamperedToken
    Assert-Response $tampered 401 "UNAUTHENTICATED" "tampered token"

    $sql = "UPDATE app_user SET account_status = 'DISABLED' WHERE username = '$safeUsername'"
    $mysqlArgs = @(
        "--no-defaults",
        "--protocol=TCP",
        "--host=127.0.0.1",
        "--port=$DatabasePort",
        "--user=$DatabaseUser",
        "--database=$DatabaseName",
        "--execute=$sql"
    )
    Invoke-Mysql -Arguments $mysqlArgs | Out-Null

    $disabled = Invoke-AuthRequest -Method "GET" -Path "/api/users/me" -Token $token
    Assert-Response $disabled 401 "UNAUTHENTICATED" "disabled account"

    [pscustomobject]@{
        Passed = $true
        Checks = $checks.Count
        Results = $checks.ToArray()
        TestAccount = "generated and not printed"
    }
}
finally {
    $client.Dispose()
}
