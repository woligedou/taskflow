param(
    [string]$BaseUrl = "http://127.0.0.1:8081",
    [string]$MysqlExe = "E:\TaskFlowMySQL97\bin\mysql.exe",
    [int]$DatabasePort = 33307,
    [string]$DatabaseName = "taskflow_auth_test"
)

Add-Type -AssemblyName System.Net.Http

$uri = [uri]$BaseUrl
if ($uri.Scheme -ne "http" -or $uri.Host -notin @("127.0.0.1", "localhost")) {
    throw "ADMIN-01 smoke tests may only target a local HTTP server."
}
if (-not (Test-Path -LiteralPath $MysqlExe -PathType Leaf)) {
    throw "MySQL client was not found at the configured local path."
}

$client = [System.Net.Http.HttpClient]::new()
$base = $BaseUrl.TrimEnd("/")
$checks = [System.Collections.Generic.List[string]]::new()

function New-AdminCall {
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
        $request.Content = [System.Net.Http.StringContent]::new(
            (ConvertTo-Json -InputObject $Body -Depth 8 -Compress),
            [System.Text.Encoding]::UTF8,
            "application/json"
        )
    }
    if ($Token) {
        $request.Headers.Authorization =
            [System.Net.Http.Headers.AuthenticationHeaderValue]::new("Bearer", $Token)
    }
    return [pscustomobject]@{
        Request = $request
        Task = $client.SendAsync($request)
    }
}

function Complete-AdminCall {
    param([object]$Call)
    try {
        $response = $Call.Task.GetAwaiter().GetResult()
        try {
            $raw = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
            return [pscustomobject]@{
                Status = [int]$response.StatusCode
                ContentType = $response.Content.Headers.ContentType.MediaType
                Body = if ([string]::IsNullOrWhiteSpace($raw)) { $null } else { $raw | ConvertFrom-Json }
                Raw = $raw
            }
        }
        finally {
            $response.Dispose()
        }
    }
    finally {
        $Call.Request.Dispose()
    }
}

function Invoke-AdminApi {
    param(
        [string]$Method,
        [string]$Path,
        [object]$Body,
        [string]$Token
    )
    return Complete-AdminCall (New-AdminCall $Method $Path $Body $Token)
}

function Assert-AdminResponse {
    param(
        [object]$Result,
        [int]$Status,
        [string]$Code,
        [string]$CheckName
    )
    if ($Result.Status -ne $Status -or $Result.Body.code -ne $Code) {
        throw "$CheckName failed: HTTP $($Result.Status), code $($Result.Body.code)."
    }
    if ($Result.ContentType -ne "application/json" -or
            $Result.Raw -match '(?i)"(?:password_hash|passwordHash)"\s*:|jdbc:mysql|SQLException|stack trace') {
        throw "$CheckName returned an invalid content type or internal diagnostic."
    }
    $checks.Add($CheckName)
}

function Invoke-AdminSql {
    param([string]$Sql)
    $output = & $MysqlExe --no-defaults --protocol=TCP --host=127.0.0.1 `
        "--port=$DatabasePort" --user=root "--database=$DatabaseName" `
        --batch --skip-column-names "--execute=$Sql"
    if ($LASTEXITCODE -ne 0) {
        throw "A disposable administrator fixture query failed."
    }
    return (($output | ForEach-Object { "$_".Trim() }) -join "`n").Trim()
}

function New-AdminTestUser {
    param([string]$Prefix, [string]$Nickname)
    $username = $Prefix + [guid]::NewGuid().ToString("N")
    $password = "AdminTest-" + [guid]::NewGuid().ToString("N") + "Z9"
    $register = Invoke-AdminApi -Method "POST" -Path "/api/auth/register" -Body @{
        username = $username
        password = $password
        nickname = $Nickname
    }
    Assert-AdminResponse $register 201 "OK" "$Prefix account registration"
    $login = Invoke-AdminApi -Method "POST" -Path "/api/auth/login" -Body @{
        username = $username
        password = $password
        rememberMe = $false
    }
    Assert-AdminResponse $login 200 "OK" "$Prefix account login"
    return [pscustomobject]@{
        Username = $username
        Password = $password
        UserId = [long]$login.Body.data.user.id
        Token = $login.Body.data.token
    }
}

function Login-AdminTestUser {
    param([string]$Username, [string]$Password, [string]$CheckName)
    $login = Invoke-AdminApi -Method "POST" -Path "/api/auth/login" -Body @{
        username = $Username
        password = $Password
        rememberMe = $false
    }
    Assert-AdminResponse $login 200 "OK" $CheckName
    return [pscustomobject]@{
        Username = $Username
        Token = $login.Body.data.token
        UserId = [long]$login.Body.data.user.id
        User = $login.Body.data.user
    }
}

try {
    $ordinary = New-AdminTestUser "adminuser" "Ordinary admin test user"
    $anonymous = Invoke-AdminApi -Method "GET" -Path "/api/admin/projects/overview"
    Assert-AdminResponse $anonymous 401 "UNAUTHENTICATED" "anonymous admin overview denied"
    foreach ($path in @(
            "/api/admin/users",
            "/api/admin/projects/overview",
            "/api/admin/users/$($ordinary.UserId)/status",
            "/api/admin/users/$($ordinary.UserId)/reset-password"
        )) {
        $method = if ($path.EndsWith("/status")) { "PUT" } `
            elseif ($path.EndsWith("/reset-password")) { "POST" } else { "GET" }
        $body = if ($method -eq "PUT") { @{ status = "DISABLED" } } else { $null }
        $denied = Invoke-AdminApi -Method $method -Path $path -Body $body -Token $ordinary.Token
        Assert-AdminResponse $denied 403 "ADMIN_REQUIRED" "ordinary user admin route denied"
    }

    $adminA = New-AdminTestUser "admina" "Administrator A"
    $adminB = New-AdminTestUser "adminb" "Administrator B"
    foreach ($userId in @($adminA.UserId, $adminB.UserId)) {
        $promoted = Invoke-AdminSql (
            "UPDATE app_user SET system_role = 'ADMIN' WHERE id = $userId; SELECT ROW_COUNT();"
        )
        if ($promoted -ne "1") {
            throw "Could not create an administrator fixture in the disposable database."
        }
    }
    $adminA = Login-AdminTestUser $adminA.Username $adminA.Password "administrator A login"
    $adminB = Login-AdminTestUser $adminB.Username $adminB.Password "administrator B login"
    if ($adminA.User.role -ne "ADMIN" -or $adminB.User.role -ne "ADMIN") {
        throw "Promoted fixture accounts did not resolve as administrators."
    }

    $search = Invoke-AdminApi -Method "GET" -Path "/api/admin/users?q=$($adminA.Username)&status=ACTIVE" `
        -Token $adminA.Token
    Assert-AdminResponse $search 200 "OK" "administrator user search"
    if ($search.Body.data.total -ne 1 -or @($search.Body.data.items).Count -ne 1 -or
            $search.Body.data.items[0].username -ne $adminA.Username -or
            $search.Body.data.items[0].role -ne "ADMIN" -or
            $null -eq $search.Body.data.items[0].createdAt -or
            $search.Raw -match '(?i)"(?:password_hash|passwordHash|sessionId|token)"\s*:') {
        throw "Administrator user search returned incorrect, unsafe, or unpaged fields."
    }
    $checks.Add("search returns safe admin fields with filters")

    $pageOne = Invoke-AdminApi -Method "GET" -Path "/api/admin/users?status=ACTIVE&page=1&size=1" `
        -Token $adminA.Token
    Assert-AdminResponse $pageOne 200 "OK" "administrator user page one"
    $pageTwo = Invoke-AdminApi -Method "GET" -Path "/api/admin/users?status=ACTIVE&page=2&size=1" `
        -Token $adminA.Token
    Assert-AdminResponse $pageTwo 200 "OK" "administrator user page two"
    if ($pageOne.Body.data.size -ne 1 -or $pageTwo.Body.data.size -ne 1 -or
            $pageOne.Body.data.total -le 1 -or
            $pageOne.Body.data.items[0].id -eq $pageTwo.Body.data.items[0].id) {
        throw "Administrator user pagination did not preserve size, total, or page boundaries."
    }
    $overlongQuery = "x" * 65
    foreach ($path in @(
            "/api/admin/users?page=0",
            "/api/admin/users?size=101",
            "/api/admin/users?status=UNKNOWN",
            "/api/admin/users?q=$overlongQuery"
        )) {
        $invalid = Invoke-AdminApi -Method "GET" -Path $path -Token $adminA.Token
        Assert-AdminResponse $invalid 400 "VALIDATION_ERROR" "invalid admin user query rejected: $path"
    }

    $bootstrapUsername = $env:TASKFLOW_ADMIN_USERNAME
    if ([string]::IsNullOrWhiteSpace($bootstrapUsername)) {
        throw "The isolated bootstrap administrator name is missing."
    }
    $bootstrapIdText = Invoke-AdminSql (
        "SELECT id FROM app_user WHERE username = '$($bootstrapUsername.Replace("'", "''"))'"
    )
    $bootstrapId = [long]$bootstrapIdText
    $disableBootstrap = Invoke-AdminApi -Method "PUT" -Path "/api/admin/users/$bootstrapId/status" `
        -Token $adminA.Token -Body @{ status = "DISABLED" }
    Assert-AdminResponse $disableBootstrap 200 "OK" "disable bootstrap administrator with another active admin"

    $pendingA = New-AdminCall "PUT" "/api/admin/users/$($adminB.UserId)/status" `
        @{ status = "DISABLED" } $adminA.Token
    $pendingB = New-AdminCall "PUT" "/api/admin/users/$($adminA.UserId)/status" `
        @{ status = "DISABLED" } $adminB.Token
    [System.Threading.Tasks.Task]::WaitAll(
        [System.Threading.Tasks.Task[]]@($pendingA.Task, $pendingB.Task)
    )
    $raceA = Complete-AdminCall $pendingA
    $raceB = Complete-AdminCall $pendingB
    $raceAllowed = @(
        @($raceA.Status, $raceA.Body.code),
        @($raceB.Status, $raceB.Body.code)
    )
    if (@($raceAllowed | Where-Object { $_[0] -eq 200 -and $_[1] -eq "OK" }).Count -ne 1 -or
            @($raceAllowed | Where-Object { $_[0] -eq 403 -and $_[1] -eq "ADMIN_REQUIRED" }).Count -ne 1) {
        throw "Concurrent mutual administrator disable did not serialize to one active administrator."
    }
    $remainingAdminId = [long](Invoke-AdminSql (
        "SELECT id FROM app_user WHERE system_role = 'ADMIN' AND account_status = 'ACTIVE'"
    ))
    $activeAdminCount = Invoke-AdminSql (
        "SELECT COUNT(*) FROM app_user WHERE system_role = 'ADMIN' AND account_status = 'ACTIVE'"
    )
    if ($activeAdminCount -ne "1") {
        throw "Concurrent account status changes disabled every administrator."
    }
    $remainingToken = if ($remainingAdminId -eq $adminA.UserId) { $adminA.Token } else { $adminB.Token }
    $lastAdmin = Invoke-AdminApi -Method "PUT" -Path "/api/admin/users/$remainingAdminId/status" `
        -Token $remainingToken -Body @{ status = "DISABLED" }
    Assert-AdminResponse $lastAdmin 409 "LAST_ACTIVE_ADMIN" "last active administrator cannot be disabled"
    $enableBootstrap = Invoke-AdminApi -Method "PUT" -Path "/api/admin/users/$bootstrapId/status" `
        -Token $remainingToken -Body @{ status = "ACTIVE" }
    Assert-AdminResponse $enableBootstrap 200 "OK" "administrator account can be re-enabled"

    $statusTarget = New-AdminTestUser "admstatus" "Status test account"
    $secondStatusLogin = Login-AdminTestUser `
        $statusTarget.Username $statusTarget.Password "status test second session"
    $beforeVersion = [long](Invoke-AdminSql "SELECT credential_version FROM app_user WHERE id = $($statusTarget.UserId)")
    $rollbackTrigger = "admin_disable_reject_" + [guid]::NewGuid().ToString("N").Substring(0, 8)
    [void](Invoke-AdminSql (
        "CREATE TRIGGER $rollbackTrigger BEFORE UPDATE ON auth_session FOR EACH ROW " +
        "SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ADMIN-01 disable rollback fixture'"
    ))
    $failedDisable = Invoke-AdminApi -Method "PUT" `
        -Path "/api/admin/users/$($statusTarget.UserId)/status" -Token $remainingToken `
        -Body @{ status = "DISABLED" }
    Assert-AdminResponse $failedDisable 503 "DATABASE_UNAVAILABLE" "disable session failure is normalized"
    [void](Invoke-AdminSql "DROP TRIGGER $rollbackTrigger")
    $rollbackState = Invoke-AdminSql (
        "SELECT CONCAT(account_status, ':', credential_version, ':', " +
        "(SELECT COUNT(*) FROM auth_session s WHERE s.user_id = app_user.id AND s.revoked_at IS NULL)) " +
        "FROM app_user WHERE id = $($statusTarget.UserId)"
    )
    $expectedRollbackState = "ACTIVE:{0}:2" -f $beforeVersion
    if ($rollbackState -ne $expectedRollbackState) {
        throw ("Failed account disable did not roll back status, credential version, and sessions. " +
            "State=" + $rollbackState + ", expected=" + $expectedRollbackState)
    }
    $stillValid = Invoke-AdminApi -Method "GET" -Path "/api/users/me" -Token $statusTarget.Token
    Assert-AdminResponse $stillValid 200 "OK" "session remains valid after failed disable rollback"
    $checks.Add("disable transaction rolls back account and every session on database failure")

    $disabled = Invoke-AdminApi -Method "PUT" -Path "/api/admin/users/$($statusTarget.UserId)/status" `
        -Token $remainingToken -Body @{ status = "DISABLED" }
    Assert-AdminResponse $disabled 200 "OK" "disable ordinary account"
    $disabledDbState = Invoke-AdminSql (
        "SELECT CONCAT(account_status, ':', credential_version - $beforeVersion, ':', " +
        "(SELECT COUNT(*) FROM auth_session s WHERE s.user_id = app_user.id " +
        "AND s.revoked_at IS NOT NULL AND s.revoke_reason = 'ACCOUNT_DISABLED')) " +
        "FROM app_user WHERE id = $($statusTarget.UserId)"
    )
    if ($disabledDbState -ne "DISABLED:1:2") {
        throw "Account disable did not increment credentials and revoke all sessions."
    }
    foreach ($oldToken in @($statusTarget.Token, $secondStatusLogin.Token)) {
        $oldSession = Invoke-AdminApi -Method "GET" -Path "/api/users/me" -Token $oldToken
        Assert-AdminResponse $oldSession 401 "UNAUTHENTICATED" "disabled account session rejected"
    }
    $versionAfterDisable = [long](Invoke-AdminSql "SELECT credential_version FROM app_user WHERE id = $($statusTarget.UserId)")
    $repeatDisable = Invoke-AdminApi -Method "PUT" -Path "/api/admin/users/$($statusTarget.UserId)/status" `
        -Token $remainingToken -Body @{ status = "DISABLED" }
    Assert-AdminResponse $repeatDisable 200 "OK" "repeated account disable is idempotent"
    $versionAfterRepeat = [long](Invoke-AdminSql "SELECT credential_version FROM app_user WHERE id = $($statusTarget.UserId)")
    if ($versionAfterRepeat -ne $versionAfterDisable) {
        throw "An idempotent disable unexpectedly advanced credential version."
    }
    $enabled = Invoke-AdminApi -Method "PUT" -Path "/api/admin/users/$($statusTarget.UserId)/status" `
        -Token $remainingToken -Body @{ status = "ACTIVE" }
    Assert-AdminResponse $enabled 200 "OK" "enable disabled account"
    $statusRelogin = Login-AdminTestUser `
        $statusTarget.Username $statusTarget.Password "enabled account can log in again"
    if ($statusRelogin.User.mustChangePassword) {
        throw "Re-enabling an account unexpectedly changed its password state."
    }

    $resetTarget = New-AdminTestUser "admreset" "Password reset account"
    $secondResetLogin = Login-AdminTestUser `
        $resetTarget.Username $resetTarget.Password "password reset second session"
    $resetVersionBefore = [long](Invoke-AdminSql "SELECT credential_version FROM app_user WHERE id = $($resetTarget.UserId)")
    $resetTrigger = "admin_reset_reject_" + [guid]::NewGuid().ToString("N").Substring(0, 8)
    [void](Invoke-AdminSql (
        "CREATE TRIGGER $resetTrigger BEFORE UPDATE ON auth_session FOR EACH ROW " +
        "SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ADMIN-01 reset rollback fixture'"
    ))
    $failedReset = Invoke-AdminApi -Method "POST" `
        -Path "/api/admin/users/$($resetTarget.UserId)/reset-password" -Token $remainingToken
    Assert-AdminResponse $failedReset 503 "DATABASE_UNAVAILABLE" "reset session failure is normalized"
    [void](Invoke-AdminSql "DROP TRIGGER $resetTrigger")
    $resetRollbackState = Invoke-AdminSql (
        "SELECT CONCAT(account_status, ':', credential_version, ':', must_change_password, ':', " +
        "(SELECT COUNT(*) FROM auth_session s WHERE s.user_id = app_user.id AND s.revoked_at IS NULL)) " +
        "FROM app_user WHERE id = $($resetTarget.UserId)"
    )
    $expectedResetRollbackState = "ACTIVE:{0}:0:2" -f $resetVersionBefore
    if ($resetRollbackState -ne $expectedResetRollbackState) {
        throw "Failed password reset left partial account or session state."
    }
    $resetStillValid = Invoke-AdminApi -Method "GET" -Path "/api/users/me" -Token $resetTarget.Token
    Assert-AdminResponse $resetStillValid 200 "OK" "session remains valid after failed reset rollback"
    $checks.Add("password reset transaction rolls back account and sessions on database failure")

    $reset = Invoke-AdminApi -Method "POST" `
        -Path "/api/admin/users/$($resetTarget.UserId)/reset-password" -Token $remainingToken
    Assert-AdminResponse $reset 200 "OK" "administrator resets active account password"
    $temporaryPassword = [string]$reset.Body.data.temporaryPassword
    if ($reset.Body.data.userId -ne $resetTarget.UserId -or
            -not $reset.Body.data.mustChangePassword -or
            $temporaryPassword.Length -lt 8 -or
            $temporaryPassword -match '[^A-Za-z0-9_-]') {
        throw "Password reset did not return a valid one-time temporary password."
    }
    $resetDbState = Invoke-AdminSql (
        "SELECT CONCAT(account_status, ':', credential_version - $resetVersionBefore, ':', " +
        "must_change_password, ':', (SELECT COUNT(*) FROM auth_session s WHERE s.user_id = app_user.id " +
        "AND s.revoked_at IS NOT NULL AND s.revoke_reason = 'ADMIN_RESET'), ':', " +
        "(password_hash = '$($temporaryPassword.Replace("'", "''"))')) " +
        "FROM app_user WHERE id = $($resetTarget.UserId)"
    )
    if ($resetDbState -ne "ACTIVE:1:1:2:0") {
        throw "Password reset did not store only a hash and revoke all old sessions."
    }
    foreach ($oldToken in @($resetTarget.Token, $secondResetLogin.Token)) {
        $oldSession = Invoke-AdminApi -Method "GET" -Path "/api/users/me" -Token $oldToken
        Assert-AdminResponse $oldSession 401 "UNAUTHENTICATED" "pre-reset session rejected"
    }
    $temporaryLogin = Login-AdminTestUser `
        $resetTarget.Username $temporaryPassword "one-time temporary password login"
    if (-not $temporaryLogin.User.mustChangePassword) {
        throw "Temporary password login did not require a password change."
    }
    $blockedDuringChange = Invoke-AdminApi -Method "GET" -Path "/api/admin/users" -Token $temporaryLogin.Token
    Assert-AdminResponse $blockedDuringChange 403 "MUST_CHANGE_PASSWORD" `
        "temporary password cannot access admin APIs before change"
    $newPassword = "AdminChanged-" + [guid]::NewGuid().ToString("N") + "Z9"
    $changedPassword = Invoke-AdminApi -Method "PUT" -Path "/api/users/me/password" `
        -Token $temporaryLogin.Token -Body @{
        currentPassword = $temporaryPassword
        newPassword = $newPassword
    }
    Assert-AdminResponse $changedPassword 200 "OK" "temporary password is changed"
    $temporaryReuse = Invoke-AdminApi -Method "POST" -Path "/api/auth/login" -Body @{
        username = $resetTarget.Username
        password = $temporaryPassword
    }
    Assert-AdminResponse $temporaryReuse 401 "UNAUTHENTICATED" "temporary password cannot be reused"

    $owner = New-AdminTestUser "admoverview" "Overview owner"
    $activeName = "AdminActive-" + [guid]::NewGuid().ToString("N").Substring(0, 8)
    $archivedName = "AdminArchived-" + [guid]::NewGuid().ToString("N").Substring(0, 8)
    $deletedName = "AdminDeleted-" + [guid]::NewGuid().ToString("N").Substring(0, 8)
    $activeProject = Invoke-AdminApi -Method "POST" -Path "/api/projects" -Token $owner.Token -Body @{
        name = $activeName
    }
    Assert-AdminResponse $activeProject 201 "OK" "create active overview project"
    $archivedProject = Invoke-AdminApi -Method "POST" -Path "/api/projects" -Token $owner.Token -Body @{
        name = $archivedName
    }
    Assert-AdminResponse $archivedProject 201 "OK" "create archived overview project"
    $deletedProject = Invoke-AdminApi -Method "POST" -Path "/api/projects" -Token $owner.Token -Body @{
        name = $deletedName
    }
    Assert-AdminResponse $deletedProject 201 "OK" "create deleted overview project"
    $activeProjectId = [long]$activeProject.Body.data.project.id
    $archivedProjectId = [long]$archivedProject.Body.data.project.id
    $deletedProjectId = [long]$deletedProject.Body.data.project.id
    $archived = Invoke-AdminApi -Method "POST" -Path "/api/projects/$archivedProjectId/archive" `
        -Token $owner.Token -Body @{ status = "ARCHIVED" }
    Assert-AdminResponse $archived 200 "OK" "archive overview project"
    $deleted = Invoke-AdminApi -Method "DELETE" -Path "/api/projects/$deletedProjectId" `
        -Token $owner.Token -Body @{ confirmationName = $deletedName }
    Assert-AdminResponse $deleted 200 "OK" "soft delete overview project"
    [void](Invoke-AdminSql (
        "INSERT INTO task (project_id, title, description, creator_id, deleted_at) VALUES " +
        "($activeProjectId, 'ADMIN-01 active overview task', '', $($owner.UserId), NULL), " +
        "($activeProjectId, 'ADMIN-01 deleted overview task', '', $($owner.UserId), CURRENT_TIMESTAMP(3))"
    ))
    $overview = Invoke-AdminApi -Method "GET" -Path "/api/admin/projects/overview" -Token $remainingToken
    Assert-AdminResponse $overview 200 "OK" "administrator project overview"
    $counts = $overview.Body.data.counts
    if ($counts.total -ne 3 -or $counts.active -ne 1 -or $counts.archived -ne 1 -or $counts.deleted -ne 1) {
        throw "Project overview did not count active, archived, and deleted projects correctly."
    }
    $activeSummary = @($overview.Body.data.projects | Where-Object { $_.id -eq $activeProjectId })
    $archivedSummary = @($overview.Body.data.projects | Where-Object { $_.id -eq $archivedProjectId })
    $deletedSummary = @($overview.Body.data.projects | Where-Object { $_.id -eq $deletedProjectId })
    if ($activeSummary.Count -ne 1 -or $activeSummary[0].taskCount -ne 1 -or
            $activeSummary[0].memberCount -ne 1 -or $activeSummary[0].status -ne "ACTIVE" -or
            $archivedSummary.Count -ne 1 -or $archivedSummary[0].status -ne "ARCHIVED" -or
            $deletedSummary.Count -ne 1 -or $deletedSummary[0].status -ne "DELETED" -or
            $overview.Body.data.projects.Count -ne 3) {
        throw "Project overview summaries included incorrect status, member, or non-deleted task counts."
    }
    $expectedProjectOrder = Invoke-AdminSql (
        "SELECT GROUP_CONCAT(id ORDER BY updated_at DESC, id DESC) FROM project"
    )
    $actualProjectOrder = (@($overview.Body.data.projects | ForEach-Object { [string]$_.id }) -join ",")
    if ($actualProjectOrder -ne $expectedProjectOrder) {
        throw "Project overview order was not stable by updated_at DESC and id DESC."
    }
    $checks.Add("overview counts soft-deleted projects and excludes soft-deleted tasks")

    [pscustomobject]@{
        Passed = $true
        Checks = $checks.Count
        Results = $checks
        TestAccounts = "generated and not printed"
        TemporaryPasswords = "generated in memory and not printed"
    }
}
finally {
    $client.Dispose()
}
