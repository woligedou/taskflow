param(
    [string]$BaseUrl = "http://127.0.0.1:8081",
    [string]$MysqlExe = "E:\TaskFlowMySQL97\bin\mysql.exe",
    [int]$DatabasePort = 33307,
    [string]$DatabaseName = "taskflow_auth_test",
    [string]$DatabaseUser = "root",
    [string]$JavaExe = "java.exe"
)

Add-Type -AssemblyName System.Net.Http

$uri = [uri]$BaseUrl
if ($uri.Scheme -ne "http" -or $uri.Host -notin @("127.0.0.1", "localhost")) {
    throw "AUTH-02 smoke tests may only target a local HTTP server."
}
if (-not (Test-Path -LiteralPath $MysqlExe -PathType Leaf)) {
    throw "MySQL client was not found at the configured local path."
}
if ([string]::IsNullOrWhiteSpace($env:TASKFLOW_ADMIN_USERNAME) -or
        [string]::IsNullOrWhiteSpace($env:TASKFLOW_ADMIN_PASSWORD)) {
    throw "The isolated administrator bootstrap environment is missing."
}

$client = [System.Net.Http.HttpClient]::new()
$base = $BaseUrl.TrimEnd("/")
$workspace = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot "..")).Path
$bootstrapScript = Join-Path $PSScriptRoot "Bootstrap-Admin.ps1"
$username = "auth02" + [guid]::NewGuid().ToString("N")
$password = "Old-" + [guid]::NewGuid().ToString("N")
$newPassword = "New-" + [guid]::NewGuid().ToString("N")
$adminUsername = $env:TASKFLOW_ADMIN_USERNAME
$adminPassword = $env:TASKFLOW_ADMIN_PASSWORD
$newAdminPassword = "Changed-" + [guid]::NewGuid().ToString("N")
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
            throw "A read-only assertion against the disposable database failed: $($stderr.Trim())"
        }
        return $stdout.Trim()
    }
    finally {
        Remove-Item -LiteralPath $stdoutPath, $stderrPath -Force -ErrorAction SilentlyContinue
    }
}

function Invoke-MysqlScalar {
    param([string]$Sql)
    $mysqlArgs = @(
        "--no-defaults",
        "--protocol=TCP",
        "--host=127.0.0.1",
        "--port=$DatabasePort",
        "--user=$DatabaseUser",
        "--database=$DatabaseName",
        "--skip-column-names",
        "--execute=$Sql"
    )
    return Invoke-Mysql -Arguments $mysqlArgs
}

try {
    $bootstrapRefused = $false
    try {
        & $bootstrapScript -JavaExe $JavaExe | Out-Null
    }
    catch {
        $bootstrapRefused = $true
    }
    if (-not $bootstrapRefused) {
        throw "A second administrator bootstrap unexpectedly succeeded."
    }
    $adminCount = Invoke-MysqlScalar -Sql "SELECT COUNT(*) FROM app_user WHERE system_role = 'ADMIN'"
    if ($adminCount -ne "1") {
        throw "The refused second bootstrap changed the administrator count."
    }
    $checks.Add("one-time bootstrap refuses a second administrator")

    $adminSafeUsername = $adminUsername.Replace("'", "''")
    $adminState = Invoke-MysqlScalar -Sql (
        "SELECT CONCAT(system_role, ':', must_change_password) " +
        "FROM app_user WHERE username = '$adminSafeUsername'"
    )
    if ($adminState -ne "ADMIN:1") {
        throw "The bootstrap account was not created as a forced-change administrator."
    }
    $checks.Add("bootstrap role and forced-change state")

    $register = Invoke-AuthRequest -Method "POST" -Path "/api/auth/register" -Body @{
        username = $username
        password = $password
        nickname = "AUTH-02 test"
    }
    Assert-Response $register 201 "OK" "AUTH-02 test registration"

    $firstLogin = Invoke-AuthRequest -Method "POST" -Path "/api/auth/login" -Body @{
        username = $username
        password = $password
    }
    Assert-Response $firstLogin 200 "OK" "first active session"
    $firstToken = $firstLogin.Body.data.token

    $secondLogin = Invoke-AuthRequest -Method "POST" -Path "/api/auth/login" -Body @{
        username = $username
        password = $password
        rememberMe = $true
    }
    Assert-Response $secondLogin 200 "OK" "second active session"
    $secondToken = $secondLogin.Body.data.token

    $wrongOldPassword = Invoke-AuthRequest -Method "PUT" -Path "/api/users/me/password" `
        -Token $firstToken -Body @{
            currentPassword = "Wrong-" + [guid]::NewGuid().ToString("N")
            newPassword = $newPassword
        }
    Assert-Response $wrongOldPassword 401 "UNAUTHENTICATED" "old password validation"
    $stillValid = Invoke-AuthRequest -Method "GET" -Path "/api/users/me" -Token $firstToken
    Assert-Response $stillValid 200 "OK" "failed change preserves current session"

    $weakPassword = Invoke-AuthRequest -Method "PUT" -Path "/api/users/me/password" `
        -Token $firstToken -Body @{
            currentPassword = $password
            newPassword = "short"
        }
    Assert-Response $weakPassword 400 "VALIDATION_ERROR" "new password validation"

    $changed = Invoke-AuthRequest -Method "PUT" -Path "/api/users/me/password" `
        -Token $firstToken -Body @{
            currentPassword = $password
            newPassword = $newPassword
        }
    Assert-Response $changed 200 "OK" "password change"
    if ($changed.Body.data.user.mustChangePassword) {
        throw "A successful password change did not clear the forced-change flag."
    }

    foreach ($oldToken in @($firstToken, $secondToken)) {
        $revoked = Invoke-AuthRequest -Method "GET" -Path "/api/users/me" -Token $oldToken
        Assert-Response $revoked 401 "UNAUTHENTICATED" "password change revokes old session"
    }

    $safeUsername = $username.Replace("'", "''")
    $credentialState = Invoke-MysqlScalar -Sql (
        "SELECT CONCAT(credential_version, ':', " +
        "(SELECT COUNT(*) FROM auth_session s WHERE s.user_id = u.id AND s.revoked_at IS NULL)) " +
        "FROM app_user u WHERE username = '$safeUsername'"
    )
    if ($credentialState -ne "2:0") {
        throw "Password change did not increment the credential version and revoke all sessions."
    }
    $checks.Add("credential version increment and all-session revocation")

    $newLogin = Invoke-AuthRequest -Method "POST" -Path "/api/auth/login" -Body @{
        username = $username
        password = $newPassword
    }
    Assert-Response $newLogin 200 "OK" "new password login"

    $logout = Invoke-AuthRequest -Method "POST" -Path "/api/auth/logout" `
        -Token $newLogin.Body.data.token
    Assert-Response $logout 200 "OK" "logout"
    $loggedOut = Invoke-AuthRequest -Method "GET" -Path "/api/users/me" `
        -Token $newLogin.Body.data.token
    Assert-Response $loggedOut 401 "UNAUTHENTICATED" "logout revokes current session"

    $adminLogin = Invoke-AuthRequest -Method "POST" -Path "/api/auth/login" -Body @{
        username = $adminUsername
        password = $adminPassword
    }
    Assert-Response $adminLogin 200 "OK" "bootstrap admin login"
    if ($adminLogin.Body.data.user.role -ne "ADMIN" -or
            -not $adminLogin.Body.data.user.mustChangePassword) {
        throw "The first administrator login did not require a password change."
    }

    $adminToken = $adminLogin.Body.data.token
    $adminCurrent = Invoke-AuthRequest -Method "GET" -Path "/api/users/me" -Token $adminToken
    Assert-Response $adminCurrent 200 "OK" "forced-change current-user access"
    $adminBlocked = Invoke-AuthRequest -Method "GET" -Path "/api/projects" -Token $adminToken
    Assert-Response $adminBlocked 403 "MUST_CHANGE_PASSWORD" "forced-change business API gate"
    $adminLogoutBlocked = Invoke-AuthRequest -Method "POST" -Path "/api/auth/logout" -Token $adminToken
    Assert-Response $adminLogoutBlocked 403 "MUST_CHANGE_PASSWORD" "forced-change allows only me and password update"

    $adminChanged = Invoke-AuthRequest -Method "PUT" -Path "/api/users/me/password" `
        -Token $adminToken -Body @{
            currentPassword = $adminPassword
            newPassword = $newAdminPassword
        }
    Assert-Response $adminChanged 200 "OK" "forced first-password change"
    $adminOldToken = Invoke-AuthRequest -Method "GET" -Path "/api/users/me" -Token $adminToken
    Assert-Response $adminOldToken 401 "UNAUTHENTICATED" "forced password change revokes bootstrap session"

    $adminNewLogin = Invoke-AuthRequest -Method "POST" -Path "/api/auth/login" -Body @{
        username = $adminUsername
        password = $newAdminPassword
    }
    Assert-Response $adminNewLogin 200 "OK" "administrator re-login after password change"
    if ($adminNewLogin.Body.data.user.mustChangePassword) {
        throw "The administrator remained forced to change a password after changing it."
    }
    $adminLogout = Invoke-AuthRequest -Method "POST" -Path "/api/auth/logout" `
        -Token $adminNewLogin.Body.data.token
    Assert-Response $adminLogout 200 "OK" "administrator logout"

    [pscustomobject]@{
        Passed = $true
        Checks = $checks.Count
        Results = $checks.ToArray()
        TestAccounts = "generated and not printed"
    }
}
finally {
    $client.Dispose()
}
