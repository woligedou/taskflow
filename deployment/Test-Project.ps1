param(
    [string]$BaseUrl = "http://127.0.0.1:8081",
    [string]$MysqlExe = "E:\TaskFlowMySQL97\bin\mysql.exe",
    [int]$DatabasePort = 33307,
    [string]$DatabaseName = "taskflow_auth_test"
)

Add-Type -AssemblyName System.Net.Http

$uri = [uri]$BaseUrl
if ($uri.Scheme -ne "http" -or $uri.Host -notin @("127.0.0.1", "localhost")) {
    throw "PROJECT-01 smoke tests may only target a local HTTP server."
}
if (-not (Test-Path -LiteralPath $MysqlExe -PathType Leaf)) {
    throw "MySQL client was not found at the configured local path."
}
if ($DatabasePort -lt 1024 -or $DatabasePort -gt 65535) {
    throw "Use a non-privileged port for the disposable test database."
}

$client = [System.Net.Http.HttpClient]::new()
$base = $BaseUrl.TrimEnd("/")
$checks = [System.Collections.Generic.List[string]]::new()

function Invoke-ProjectApi {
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
            return [pscustomobject]@{
                Status = [int]$response.StatusCode
                ContentType = $response.Content.Headers.ContentType.MediaType
                Body = $bodyText | ConvertFrom-Json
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
    if ($Result.ContentType -ne "application/json" -or
            $Result.Raw -match '(?i)"(?:password_hash|passwordHash)"\s*:|jdbc:mysql|SQLException|stack trace') {
        throw "$CheckName returned an invalid content type or internal diagnostic."
    }
    $checks.Add($CheckName)
}

function Invoke-DisposableSql {
    param([string]$Sql)
    $output = & $MysqlExe --no-defaults --protocol=TCP --host=127.0.0.1 `
        "--port=$DatabasePort" --user=root "--database=$DatabaseName" `
        --batch --skip-column-names "--execute=$Sql"
    if ($LASTEXITCODE -ne 0) {
        throw "A disposable project-fixture query failed."
    }
    return (($output | ForEach-Object { "$_".Trim() }) -join "`n").Trim()
}

function New-ProjectTestUser {
    param([string]$Prefix, [string]$Nickname)
    $username = $Prefix + [guid]::NewGuid().ToString("N")
    $password = "Project-" + [guid]::NewGuid().ToString("N") + "Z9"
    $register = Invoke-ProjectApi -Method "POST" -Path "/api/auth/register" -Body @{
        username = $username
        password = $password
        nickname = $Nickname
    }
    Assert-Response $register 201 "OK" "$Prefix account registration"

    $login = Invoke-ProjectApi -Method "POST" -Path "/api/auth/login" -Body @{
        username = $username
        password = $password
        rememberMe = $false
    }
    Assert-Response $login 200 "OK" "$Prefix account login"
    return [pscustomobject]@{
        Username = $username
        Token = $login.Body.data.token
        UserId = [long]$login.Body.data.user.id
    }
}

try {
    $owner = New-ProjectTestUser "powner" "Project owner"
    $outsider = New-ProjectTestUser "preader" "Project reader"
    $stranger = New-ProjectTestUser "pstranger" "Project stranger"

    $projectName = "Project-" + [guid]::NewGuid().ToString("N").Substring(0, 10)
    $created = Invoke-ProjectApi -Method "POST" -Path "/api/projects" -Token $owner.Token -Body @{
        name = "  $projectName  "
        description = "PROJECT-01 disposable acceptance case"
    }
    Assert-Response $created 201 "OK" "create project"
    $project = $created.Body.data.project
    $projectId = [long]$project.id
    if (($project.name -ne $projectName) -or ($project.status -ne "ACTIVE") -or
            ($project.color -ne "#4F7CAC") -or ($project.owner.id -ne $owner.UserId)) {
        throw "Created project did not match its normalized/defaulted fields."
    }
    $createdMembers = @($created.Body.data.members)
    if (($createdMembers.Count -ne 1) -or ($createdMembers[0].userId -ne $owner.UserId) -or
            ($createdMembers[0].projectRole -ne "OWNER")) {
        throw "Project creation did not return the owner membership summary."
    }
    $checks.Add("normalized project create and owner response")

    $ownerRelation = Invoke-DisposableSql (
        "SELECT COUNT(*) FROM project p JOIN project_member pm ON pm.project_id = p.id " +
        "WHERE p.id = $projectId AND p.owner_id = pm.user_id AND pm.project_role = 'OWNER'"
    )
    if ($ownerRelation -ne "1") {
        throw "Project owner and OWNER membership were not committed together."
    }
    $checks.Add("owner membership persisted with the project")

    $detail = Invoke-ProjectApi -Method "GET" -Path "/api/projects/$projectId" -Token $owner.Token
    Assert-Response $detail 200 "OK" "owner project detail"
    if ($detail.Body.data.project.id -ne $projectId -or
            @($detail.Body.data.members).Count -ne 1) {
        throw "Owner detail did not return the project and member summary."
    }

    $defaultList = Invoke-ProjectApi -Method "GET" -Path "/api/projects?page=1&size=1" -Token $owner.Token
    Assert-Response $defaultList 200 "OK" "default active project list"
    if (($defaultList.Body.data.total -ne 1) -or (@($defaultList.Body.data.items).Count -ne 1) -or
            ($defaultList.Body.data.size -ne 1)) {
        throw "The default project list did not honor membership and pagination."
    }
    $checks.Add("member-only paginated list")

    $outsiderList = Invoke-ProjectApi -Method "GET" -Path "/api/projects" -Token $outsider.Token
    Assert-Response $outsiderList 200 "OK" "outsider project list"
    if ($outsiderList.Body.data.total -ne 0) {
        throw "A non-member received a project in the list."
    }

    $outsiderDetail = Invoke-ProjectApi -Method "GET" -Path "/api/projects/$projectId" -Token $outsider.Token
    Assert-Response $outsiderDetail 404 "NOT_FOUND" "non-member project detail"
    $outsiderSearch = Invoke-ProjectApi -Method "GET" `
        -Path "/api/projects/$projectId/members/search?q=reader" -Token $outsider.Token
    Assert-Response $outsiderSearch 404 "NOT_FOUND" "non-member project member search"
    $outsiderAdd = Invoke-ProjectApi -Method "POST" -Path "/api/projects/$projectId/members" `
        -Token $outsider.Token -Body @{ username = $stranger.Username }
    Assert-Response $outsiderAdd 404 "NOT_FOUND" "non-owner member add"
    $missingDetail = Invoke-ProjectApi -Method "GET" -Path "/api/projects/999999999" -Token $owner.Token
    Assert-Response $missingDetail 404 "NOT_FOUND" "missing project detail"
    $invalidId = Invoke-ProjectApi -Method "GET" -Path "/api/projects/not-an-id" -Token $owner.Token
    Assert-Response $invalidId 400 "VALIDATION_ERROR" "invalid project ID"

    $unauthenticated = Invoke-ProjectApi -Method "GET" -Path "/api/projects"
    Assert-Response $unauthenticated 401 "UNAUTHENTICATED" "unauthenticated project list"

    $invalidStatus = Invoke-ProjectApi -Method "GET" -Path "/api/projects?status=DELETED" -Token $owner.Token
    Assert-Response $invalidStatus 400 "VALIDATION_ERROR" "deleted status filter"
    $invalidPage = Invoke-ProjectApi -Method "GET" -Path "/api/projects?page=0" -Token $owner.Token
    Assert-Response $invalidPage 400 "VALIDATION_ERROR" "invalid project page"
    $invalidSize = Invoke-ProjectApi -Method "GET" -Path "/api/projects?size=101" -Token $owner.Token
    Assert-Response $invalidSize 400 "VALIDATION_ERROR" "oversized project page"

    $invalidName = Invoke-ProjectApi -Method "POST" -Path "/api/projects" -Token $owner.Token -Body @{
        name = "x" * 31
    }
    Assert-Response $invalidName 400 "VALIDATION_ERROR" "project name boundary"
    $invalidColor = Invoke-ProjectApi -Method "POST" -Path "/api/projects" -Token $owner.Token -Body @{
        name = "Invalid color case"
        color = "blue"
    }
    Assert-Response $invalidColor 400 "VALIDATION_ERROR" "project color format"

    $searchByNickname = Invoke-ProjectApi -Method "GET" `
        -Path "/api/projects/$projectId/members/search?q=reader" -Token $owner.Token
    Assert-Response $searchByNickname 200 "OK" "member search by nickname"
    if ((@($searchByNickname.Body.data.items).Count -ne 1) -or
            ($searchByNickname.Body.data.items[0].username -ne $outsider.Username) -or
            ($searchByNickname.Raw -match '(?i)password_hash|system_role|account_status|credential_version')) {
        throw "Member search did not return one safe public user summary."
    }
    $searchByUsername = Invoke-ProjectApi -Method "GET" `
        -Path "/api/projects/$projectId/members/search?q=$($outsider.Username.Substring(0, 12))" -Token $owner.Token
    Assert-Response $searchByUsername 200 "OK" "member search by username"
    if ($searchByUsername.Body.data.items[0].username -ne $outsider.Username) {
        throw "Username search did not return the expected active account."
    }
    $emptySearch = Invoke-ProjectApi -Method "GET" `
        -Path "/api/projects/$projectId/members/search?q=%20%20" -Token $owner.Token
    Assert-Response $emptySearch 400 "VALIDATION_ERROR" "empty member search"
    $longSearch = Invoke-ProjectApi -Method "GET" `
        -Path "/api/projects/$projectId/members/search?q=$('x' * 65)" -Token $owner.Token
    Assert-Response $longSearch 400 "VALIDATION_ERROR" "overlong member search"

    $disabled = New-ProjectTestUser "pdisabled" "Disabled member candidate"
    $disableRows = Invoke-DisposableSql (
        "UPDATE app_user SET account_status = 'DISABLED' WHERE id = $($disabled.UserId); SELECT ROW_COUNT();"
    )
    if ($disableRows -ne "1") {
        throw "Could not prepare the disposable disabled-account candidate."
    }
    $disabledAdd = Invoke-ProjectApi -Method "POST" -Path "/api/projects/$projectId/members" `
        -Token $owner.Token -Body @{ username = $disabled.Username }
    Assert-Response $disabledAdd 404 "NOT_FOUND" "disabled account add"
    $missingAccountAdd = Invoke-ProjectApi -Method "POST" -Path "/api/projects/$projectId/members" `
        -Token $owner.Token -Body @{ username = "missing" + [guid]::NewGuid().ToString("N") }
    Assert-Response $missingAccountAdd 404 "NOT_FOUND" "missing account add"

    $addMember = Invoke-ProjectApi -Method "POST" -Path "/api/projects/$projectId/members" `
        -Token $owner.Token -Body @{ username = $outsider.Username }
    Assert-Response $addMember 201 "OK" "owner adds active member"
    if (($addMember.Body.data.userId -ne $outsider.UserId) -or
            ($addMember.Body.data.projectRole -ne "MEMBER") -or
            ($addMember.Raw -match '(?i)password_hash|system_role|account_status|credential_version')) {
        throw "Added member response did not match the safe MEMBER summary."
    }
    $duplicateAdd = Invoke-ProjectApi -Method "POST" -Path "/api/projects/$projectId/members" `
        -Token $owner.Token -Body @{ username = $outsider.Username }
    Assert-Response $duplicateAdd 409 "DUPLICATE" "duplicate member add"
    $updatedDetail = Invoke-ProjectApi -Method "GET" -Path "/api/projects/$projectId" -Token $outsider.Token
    Assert-Response $updatedDetail 200 "OK" "new member project visibility"
    if ((@($updatedDetail.Body.data.members).Count -ne 2) -or
            ($updatedDetail.Body.data.project.memberCount -ne 2)) {
        throw "Project detail did not reflect the new member relationship."
    }
    $checks.Add("member search and active account add")

    $limitPrefix = "limit02b" + [guid]::NewGuid().ToString("N").Substring(0, 5)
    $numbers = (1..21 | ForEach-Object { "SELECT $_ AS n" }) -join " UNION ALL "
    [void](Invoke-DisposableSql (
        "INSERT INTO app_user (username, password_hash, nickname) " +
        "SELECT CONCAT('$limitPrefix', LPAD(seq.n, 2, '0')), " +
        "(SELECT password_hash FROM app_user WHERE id = $($owner.UserId)), " +
        "CONCAT('Needle ', LPAD(seq.n, 2, '0')) FROM ($numbers) seq"
    ))
    $boundedSearch = Invoke-ProjectApi -Method "GET" `
        -Path "/api/projects/$projectId/members/search?q=$limitPrefix" -Token $owner.Token
    Assert-Response $boundedSearch 200 "OK" "bounded member search"
    if (@($boundedSearch.Body.data.items).Count -ne 20) {
        throw "Member search did not enforce its 20-result limit."
    }
    $checks.Add("member search result cap")

    $archivedName = "Archived-" + [guid]::NewGuid().ToString("N").Substring(0, 8)
    $archivedCreate = Invoke-ProjectApi -Method "POST" -Path "/api/projects" -Token $owner.Token -Body @{
        name = $archivedName
    }
    Assert-Response $archivedCreate 201 "OK" "second project create"
    $archivedId = [long]$archivedCreate.Body.data.project.id
    $archiveProject = Invoke-ProjectApi -Method "POST" -Path "/api/projects/$archivedId/archive" `
        -Token $owner.Token -Body @{ status = "ARCHIVED" }
    Assert-Response $archiveProject 200 "OK" "archive project"
    if ($archiveProject.Body.data.project.status -ne "ARCHIVED") {
        throw "Project archive did not return the ARCHIVED state."
    }
    $archivedSearch = Invoke-ProjectApi -Method "GET" `
        -Path "/api/projects/$archivedId/members/search?q=reader" -Token $owner.Token
    Assert-Response $archivedSearch 404 "NOT_FOUND" "archived project member search"
    $archivedAdd = Invoke-ProjectApi -Method "POST" -Path "/api/projects/$archivedId/members" `
        -Token $owner.Token -Body @{ username = $stranger.Username }
    Assert-Response $archivedAdd 404 "NOT_FOUND" "archived project member add"

    $activeAfterArchive = Invoke-ProjectApi -Method "GET" -Path "/api/projects" -Token $owner.Token
    Assert-Response $activeAfterArchive 200 "OK" "active-only project list"
    if ($activeAfterArchive.Body.data.total -ne 1) {
        throw "The default project list included an archived project."
    }
    $archivedList = Invoke-ProjectApi -Method "GET" -Path "/api/projects?status=ARCHIVED" -Token $owner.Token
    Assert-Response $archivedList 200 "OK" "archived project list"
    if (($archivedList.Body.data.total -ne 1) -or ($archivedList.Body.data.items[0].id -ne $archivedId)) {
        throw "The archived status filter returned an unexpected result."
    }
    $checks.Add("explicit archive status and archived filtering")

    $archivedDetail = Invoke-ProjectApi -Method "GET" -Path "/api/projects/$archivedId" -Token $owner.Token
    Assert-Response $archivedDetail 200 "OK" "archived project remains member-visible"
    $archivedUpdate = Invoke-ProjectApi -Method "PUT" -Path "/api/projects/$archivedId" -Token $owner.Token -Body @{
        name = "Should not edit archived"
        description = ""
        color = "#123456"
    }
    Assert-Response $archivedUpdate 409 "PROJECT_READ_ONLY" "archived project read-only"
    $outsiderRestore = Invoke-ProjectApi -Method "POST" -Path "/api/projects/$archivedId/archive" `
        -Token $outsider.Token -Body @{ status = "ACTIVE" }
    Assert-Response $outsiderRestore 404 "NOT_FOUND" "non-owner project restore"
    $outsiderDelete = Invoke-ProjectApi -Method "DELETE" -Path "/api/projects/$archivedId" `
        -Token $outsider.Token -Body @{ confirmationName = $archivedName }
    Assert-Response $outsiderDelete 404 "NOT_FOUND" "non-owner project delete"

    $restoreProject = Invoke-ProjectApi -Method "POST" -Path "/api/projects/$archivedId/archive" `
        -Token $owner.Token -Body @{ status = "ACTIVE" }
    Assert-Response $restoreProject 200 "OK" "restore project"
    if ($restoreProject.Body.data.project.status -ne "ACTIVE") {
        throw "Project restore did not return the ACTIVE state."
    }
    $repeatRestore = Invoke-ProjectApi -Method "POST" -Path "/api/projects/$archivedId/archive" `
        -Token $owner.Token -Body @{ status = "ACTIVE" }
    Assert-Response $repeatRestore 200 "OK" "idempotent project restore"

    $archivedAgain = Invoke-ProjectApi -Method "POST" -Path "/api/projects/$archivedId/archive" `
        -Token $owner.Token -Body @{ status = "ARCHIVED" }
    Assert-Response $archivedAgain 200 "OK" "archive project again"
    $repeatArchive = Invoke-ProjectApi -Method "POST" -Path "/api/projects/$archivedId/archive" `
        -Token $owner.Token -Body @{ status = "ARCHIVED" }
    Assert-Response $repeatArchive 200 "OK" "idempotent project archive"
    $archiveDbState = Invoke-DisposableSql (
        "SELECT CONCAT(project_status, ':', IF(deleted_at IS NULL, 'NO_DELETE_TIME', 'HAS_DELETE_TIME')) " +
        "FROM project WHERE id = $archivedId"
    )
    if ($archiveDbState -ne "ARCHIVED:NO_DELETE_TIME") {
        throw "Archive state changed the deleted_at invariant."
    }
    $checks.Add("idempotent archive/restore and status invariant")

    $wrongConfirmation = Invoke-ProjectApi -Method "DELETE" -Path "/api/projects/$archivedId" `
        -Token $owner.Token -Body @{ confirmationName = "not the project name" }
    Assert-Response $wrongConfirmation 400 "VALIDATION_ERROR" "project delete confirmation"
    $deleteArchived = Invoke-ProjectApi -Method "DELETE" -Path "/api/projects/$archivedId" `
        -Token $owner.Token -Body @{ confirmationName = $archivedName }
    Assert-Response $deleteArchived 200 "OK" "soft-delete archived project"
    $deletedArchivedState = Invoke-DisposableSql (
        "SELECT CONCAT(project_status, ':', IF(deleted_at IS NULL, 'NO_DELETE_TIME', 'HAS_DELETE_TIME'), " +
        "':members=', (SELECT COUNT(*) FROM project_member pm WHERE pm.project_id = project.id)) " +
        "FROM project WHERE id = $archivedId"
    )
    if ($deletedArchivedState -ne "DELETED:HAS_DELETE_TIME:members=1") {
        throw "Project deletion did not preserve soft-deleted data and member relations."
    }
    $repeatDelete = Invoke-ProjectApi -Method "DELETE" -Path "/api/projects/$archivedId" `
        -Token $owner.Token -Body @{ confirmationName = $archivedName }
    Assert-Response $repeatDelete 404 "NOT_FOUND" "repeated project delete"
    $checks.Add("confirmed soft delete preserves related data")

    $updatedName = "Updated-" + [guid]::NewGuid().ToString("N").Substring(0, 8)
    $updatedProject = Invoke-ProjectApi -Method "PUT" -Path "/api/projects/$projectId" -Token $owner.Token -Body @{
        name = "  $updatedName  "
        description = " Updated description "
        color = "#abcdef"
    }
    Assert-Response $updatedProject 200 "OK" "owner project settings update"
    if ($updatedProject.Body.data.project.name -ne $updatedName -or
            $updatedProject.Body.data.project.description -ne "Updated description" -or
            $updatedProject.Body.data.project.color -ne "#ABCDEF") {
        throw "Project update did not normalize or persist all supported fields."
    }
    $outsiderUpdate = Invoke-ProjectApi -Method "PUT" -Path "/api/projects/$projectId" -Token $outsider.Token -Body @{
        name = "Unauthorized project update"
        description = ""
        color = "#ABCDEF"
    }
    Assert-Response $outsiderUpdate 404 "NOT_FOUND" "non-owner project update"
    $invalidArchiveState = Invoke-ProjectApi -Method "POST" -Path "/api/projects/$projectId/archive" `
        -Token $owner.Token -Body @{ status = "DELETED" }
    Assert-Response $invalidArchiveState 400 "VALIDATION_ERROR" "invalid archive target state"
    $wrongActiveConfirmation = Invoke-ProjectApi -Method "DELETE" -Path "/api/projects/$projectId" `
        -Token $owner.Token -Body @{ confirmationName = $projectName }
    Assert-Response $wrongActiveConfirmation 400 "VALIDATION_ERROR" "renamed project confirmation"

    $deleteActive = Invoke-ProjectApi -Method "DELETE" -Path "/api/projects/$projectId" `
        -Token $owner.Token -Body @{ confirmationName = $updatedName }
    Assert-Response $deleteActive 200 "OK" "soft-delete active project"
    $activeDeletedState = Invoke-DisposableSql (
        "SELECT CONCAT(project_status, ':', IF(deleted_at IS NULL, 'NO_DELETE_TIME', 'HAS_DELETE_TIME')) " +
        "FROM project WHERE id = $projectId"
    )
    if ($activeDeletedState -ne "DELETED:HAS_DELETE_TIME") {
        throw "Soft-deleted active project violates its status/timestamp invariant."
    }

    $activeAfterDelete = Invoke-ProjectApi -Method "GET" -Path "/api/projects?status=ACTIVE" -Token $owner.Token
    Assert-Response $activeAfterDelete 200 "OK" "soft-deleted project list exclusion"
    if ($activeAfterDelete.Body.data.total -ne 0) {
        throw "A soft-deleted project remained visible in the active list."
    }
    $deletedDetail = Invoke-ProjectApi -Method "GET" -Path "/api/projects/$projectId" -Token $owner.Token
    Assert-Response $deletedDetail 404 "NOT_FOUND" "soft-deleted project detail exclusion"
    $deletedSearch = Invoke-ProjectApi -Method "GET" `
        -Path "/api/projects/$projectId/members/search?q=reader" -Token $owner.Token
    Assert-Response $deletedSearch 404 "NOT_FOUND" "deleted project member search"
    $deletedAdd = Invoke-ProjectApi -Method "POST" -Path "/api/projects/$projectId/members" `
        -Token $owner.Token -Body @{ username = $stranger.Username }
    Assert-Response $deletedAdd 404 "NOT_FOUND" "deleted project member add"

    $membershipName = "Membership-" + [guid]::NewGuid().ToString("N").Substring(0, 8)
    $membershipCreate = Invoke-ProjectApi -Method "POST" -Path "/api/projects" -Token $owner.Token -Body @{
        name = $membershipName
    }
    Assert-Response $membershipCreate 201 "OK" "membership lifecycle project create"
    $membershipProjectId = [long]$membershipCreate.Body.data.project.id
    $addRemovalMember = Invoke-ProjectApi -Method "POST" `
        -Path "/api/projects/$membershipProjectId/members" -Token $owner.Token `
        -Body @{ username = $stranger.Username }
    Assert-Response $addRemovalMember 201 "OK" "add member for removal and rollback"
    $addLeaveMember = Invoke-ProjectApi -Method "POST" `
        -Path "/api/projects/$membershipProjectId/members" -Token $owner.Token `
        -Body @{ username = $outsider.Username }
    Assert-Response $addLeaveMember 201 "OK" "add member for ownership transfer"

    $ownerRemoveSelf = Invoke-ProjectApi -Method "DELETE" `
        -Path "/api/projects/$membershipProjectId/members/$($owner.UserId)" -Token $owner.Token
    Assert-Response $ownerRemoveSelf 409 "OWNER_TRANSFER_REQUIRED" "owner cannot remove self"
    $ownerLeave = Invoke-ProjectApi -Method "POST" `
        -Path "/api/projects/$membershipProjectId/leave" -Token $owner.Token
    Assert-Response $ownerLeave 409 "OWNER_TRANSFER_REQUIRED" "owner cannot leave before transfer"
    $memberRemoveOther = Invoke-ProjectApi -Method "DELETE" `
        -Path "/api/projects/$membershipProjectId/members/$($stranger.UserId)" -Token $outsider.Token
    Assert-Response $memberRemoveOther 404 "NOT_FOUND" "ordinary member cannot remove a member"
    $missingTransferTarget = Invoke-ProjectApi -Method "POST" `
        -Path "/api/projects/$membershipProjectId/transfer" -Token $owner.Token `
        -Body @{ userId = $disabled.UserId }
    Assert-Response $missingTransferTarget 404 "NOT_FOUND" "disabled account cannot receive ownership"
    $invalidTransferBody = Invoke-ProjectApi -Method "POST" `
        -Path "/api/projects/$membershipProjectId/transfer" -Token $owner.Token -Body @{}
    Assert-Response $invalidTransferBody 400 "VALIDATION_ERROR" "ownership transfer requires a target"

    $membershipFixturePrefix = "m02c" + [guid]::NewGuid().ToString("N").Substring(0, 8)
    $removeSharedTitle = "$membershipFixturePrefix-remove-shared"
    $removeOnlyTitle = "$membershipFixturePrefix-remove-only"
    $removeDeletedTitle = "$membershipFixturePrefix-remove-deleted"
    $removeUnrelatedTitle = "$membershipFixturePrefix-remove-unrelated"
    [void](Invoke-DisposableSql (
        "INSERT INTO task (project_id, title, description, version, creator_id, deleted_at) VALUES " +
        "($membershipProjectId, '$removeSharedTitle', '', 5, $($owner.UserId), NULL), " +
        "($membershipProjectId, '$removeOnlyTitle', '', 8, $($owner.UserId), NULL), " +
        "($membershipProjectId, '$removeDeletedTitle', '', 11, $($owner.UserId), CURRENT_TIMESTAMP(3)), " +
        "($membershipProjectId, '$removeUnrelatedTitle', '', 13, $($owner.UserId), NULL)"
    ))
    [void](Invoke-DisposableSql (
        "INSERT INTO task_assignee (task_id, project_id, user_id) " +
        "SELECT id, project_id, $($stranger.UserId) FROM task WHERE title = '$removeSharedTitle' " +
        "UNION ALL SELECT id, project_id, $($outsider.UserId) FROM task WHERE title = '$removeSharedTitle' " +
        "UNION ALL SELECT id, project_id, $($stranger.UserId) FROM task WHERE title = '$removeOnlyTitle' " +
        "UNION ALL SELECT id, project_id, $($stranger.UserId) FROM task WHERE title = '$removeDeletedTitle' " +
        "UNION ALL SELECT id, project_id, $($outsider.UserId) FROM task WHERE title = '$removeUnrelatedTitle'"
    ))
    $removeStateQuery = (
        "SELECT GROUP_CONCAT(CONCAT(t.title, ':', t.version, ':', IF(t.deleted_at IS NULL, 1, 0), ':', " +
        "(SELECT COUNT(*) FROM task_assignee ta WHERE ta.task_id = t.id)) ORDER BY t.title SEPARATOR '|') " +
        "FROM task t WHERE t.project_id = $membershipProjectId AND t.title LIKE '$membershipFixturePrefix-remove-%'"
    )
    $rollbackTrigger = "reject_member_delete_" + [guid]::NewGuid().ToString("N").Substring(0, 8)
    [void](Invoke-DisposableSql (
        "CREATE TRIGGER $rollbackTrigger BEFORE DELETE ON project_member FOR EACH ROW " +
        "SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'PROJECT-02C rollback acceptance fixture'"
    ))
    $removeRollback = Invoke-ProjectApi -Method "DELETE" `
        -Path "/api/projects/$membershipProjectId/members/$($stranger.UserId)" -Token $owner.Token
    Assert-Response $removeRollback 503 "DATABASE_UNAVAILABLE" "member removal transaction rollback"
    $rollbackMemberState = Invoke-DisposableSql (
        "SELECT CONCAT((SELECT COUNT(*) FROM project_member WHERE project_id = $membershipProjectId " +
        "AND user_id = $($stranger.UserId)), '|', ($removeStateQuery))"
    )
    $rollbackExpected = (
        "1|" +
        "$removeDeletedTitle`:11:0:1|$removeOnlyTitle`:8:1:1|$removeSharedTitle`:5:1:2|" +
        "$removeUnrelatedTitle`:13:1:1"
    )
    if ($rollbackMemberState -ne $rollbackExpected) {
        throw "Failed member removal left partial task versions, assignees, or membership."
    }
    [void](Invoke-DisposableSql "DROP TRIGGER $rollbackTrigger")
    $checks.Add("member removal rollback preserves all transaction state")

    $removeMember = Invoke-ProjectApi -Method "DELETE" `
        -Path "/api/projects/$membershipProjectId/members/$($stranger.UserId)" -Token $owner.Token
    Assert-Response $removeMember 200 "OK" "owner removes ordinary member"
    if (($removeMember.Body.data.projectId -ne $membershipProjectId) -or
            ($removeMember.Body.data.userId -ne $stranger.UserId)) {
        throw "Member removal did not return the expected project and user identifiers."
    }
    $removedMemberState = Invoke-DisposableSql $removeStateQuery
    $removedMemberExpected = (
        "$removeDeletedTitle`:11:0:0|$removeOnlyTitle`:9:1:0|$removeSharedTitle`:6:1:1|" +
        "$removeUnrelatedTitle`:13:1:1"
    )
    if ($removedMemberState -ne $removedMemberExpected) {
        throw "Member removal did not increment only affected active tasks and clear all target assignments."
    }
    $removedMemberDetail = Invoke-ProjectApi -Method "GET" `
        -Path "/api/projects/$membershipProjectId" -Token $stranger.Token
    Assert-Response $removedMemberDetail 404 "NOT_FOUND" "removed member loses project visibility"
    $checks.Add("owner removal increments active task versions and clears all target assignments")

    $readdLeaveMember = Invoke-ProjectApi -Method "POST" `
        -Path "/api/projects/$membershipProjectId/members" -Token $owner.Token `
        -Body @{ username = $stranger.Username }
    Assert-Response $readdLeaveMember 201 "OK" "re-add member for ordinary leave"
    $leaveActiveTitle = "$membershipFixturePrefix-leave-active"
    $leaveDeletedTitle = "$membershipFixturePrefix-leave-deleted"
    [void](Invoke-DisposableSql (
        "INSERT INTO task (project_id, title, description, version, creator_id, deleted_at) VALUES " +
        "($membershipProjectId, '$leaveActiveTitle', '', 21, $($owner.UserId), NULL), " +
        "($membershipProjectId, '$leaveDeletedTitle', '', 23, $($owner.UserId), CURRENT_TIMESTAMP(3))"
    ))
    [void](Invoke-DisposableSql (
        "INSERT INTO task_assignee (task_id, project_id, user_id) " +
        "SELECT id, project_id, $($stranger.UserId) FROM task " +
        "WHERE title IN ('$leaveActiveTitle', '$leaveDeletedTitle')"
    ))
    $leaveMember = Invoke-ProjectApi -Method "POST" `
        -Path "/api/projects/$membershipProjectId/leave" -Token $stranger.Token
    Assert-Response $leaveMember 200 "OK" "ordinary member leaves project"
    if (($leaveMember.Body.data.projectId -ne $membershipProjectId) -or
            ($leaveMember.Body.data.userId -ne $stranger.UserId)) {
        throw "Member leave did not return the expected project and user identifiers."
    }
    $leaveState = Invoke-DisposableSql (
        "SELECT GROUP_CONCAT(CONCAT(t.title, ':', t.version, ':', IF(t.deleted_at IS NULL, 1, 0), ':', " +
        "(SELECT COUNT(*) FROM task_assignee ta WHERE ta.task_id = t.id)) ORDER BY t.title SEPARATOR '|') " +
        "FROM task t WHERE t.project_id = $membershipProjectId " +
        "AND t.title IN ('$leaveActiveTitle', '$leaveDeletedTitle')"
    )
    if ($leaveState -ne "$leaveActiveTitle`:22:1:0|$leaveDeletedTitle`:23:0:0") {
        throw "Member leave did not preserve the version and assignment cleanup invariants."
    }
    $repeatLeave = Invoke-ProjectApi -Method "POST" `
        -Path "/api/projects/$membershipProjectId/leave" -Token $stranger.Token
    Assert-Response $repeatLeave 404 "NOT_FOUND" "non-member cannot leave project"
    $checks.Add("ordinary leave increments active task versions and removes soft-deleted assignments")

    $inactiveTransferTarget = New-ProjectTestUser "pdisabledm" "Disabled transfer target"
    $addInactiveTransferTarget = Invoke-ProjectApi -Method "POST" `
        -Path "/api/projects/$membershipProjectId/members" -Token $owner.Token `
        -Body @{ username = $inactiveTransferTarget.Username }
    Assert-Response $addInactiveTransferTarget 201 "OK" "add member before disabling transfer target"
    $disableTransferTarget = Invoke-DisposableSql (
        "UPDATE app_user SET account_status = 'DISABLED' WHERE id = $($inactiveTransferTarget.UserId); " +
        "SELECT ROW_COUNT();"
    )
    if ($disableTransferTarget -ne "1") {
        throw "Could not disable the disposable ownership-transfer target."
    }
    $disabledMemberTransfer = Invoke-ProjectApi -Method "POST" `
        -Path "/api/projects/$membershipProjectId/transfer" -Token $owner.Token `
        -Body @{ userId = $inactiveTransferTarget.UserId }
    Assert-Response $disabledMemberTransfer 404 "NOT_FOUND" "disabled project member cannot receive ownership"

    $transferRollbackTrigger = "reject_owner_update_" + [guid]::NewGuid().ToString("N").Substring(0, 8)
    [void](Invoke-DisposableSql (
        "CREATE TRIGGER $transferRollbackTrigger BEFORE UPDATE ON project_member FOR EACH ROW " +
        "SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'PROJECT-02C transfer rollback acceptance fixture'"
    ))
    $transferRollback = Invoke-ProjectApi -Method "POST" `
        -Path "/api/projects/$membershipProjectId/transfer" -Token $owner.Token `
        -Body @{ userId = $outsider.UserId }
    Assert-Response $transferRollback 503 "DATABASE_UNAVAILABLE" "ownership transfer transaction rollback"
    $transferRollbackState = Invoke-DisposableSql (
        "SELECT CONCAT(p.owner_id, ':', " +
        "(SELECT pm.project_role FROM project_member pm WHERE pm.project_id = p.id " +
        "AND pm.user_id = $($owner.UserId)), ':', " +
        "(SELECT pm.project_role FROM project_member pm WHERE pm.project_id = p.id " +
        "AND pm.user_id = $($outsider.UserId)), ':', " +
        "(SELECT COUNT(*) FROM project_member pm WHERE pm.project_id = p.id AND pm.project_role = 'OWNER')) " +
        "FROM project p WHERE p.id = $membershipProjectId"
    )
    if ($transferRollbackState -ne "$($owner.UserId):OWNER:MEMBER:1") {
        throw "Failed ownership transfer left a partial project owner or member role update."
    }
    [void](Invoke-DisposableSql "DROP TRIGGER $transferRollbackTrigger")

    $transferOwner = Invoke-ProjectApi -Method "POST" `
        -Path "/api/projects/$membershipProjectId/transfer" -Token $owner.Token `
        -Body @{ userId = $outsider.UserId }
    Assert-Response $transferOwner 200 "OK" "owner transfers project ownership"
    if ($transferOwner.Body.data.project.owner.id -ne $outsider.UserId) {
        throw "Ownership transfer did not update the project's owner summary."
    }
    $transferredMembers = @($transferOwner.Body.data.members)
    $formerOwnerMember = @($transferredMembers | Where-Object { $_.userId -eq $owner.UserId })
    $nextOwnerMember = @($transferredMembers | Where-Object { $_.userId -eq $outsider.UserId })
    if (($formerOwnerMember.Count -ne 1) -or ($formerOwnerMember[0].projectRole -ne "MEMBER") -or
            ($nextOwnerMember.Count -ne 1) -or ($nextOwnerMember[0].projectRole -ne "OWNER")) {
        throw "Ownership transfer did not update both project membership roles."
    }
    $transferState = Invoke-DisposableSql (
        "SELECT CONCAT(p.owner_id, ':', " +
        "(SELECT COUNT(*) FROM project_member pm WHERE pm.project_id = p.id " +
        "AND pm.user_id = p.owner_id AND pm.project_role = 'OWNER'), ':', " +
        "(SELECT COUNT(*) FROM project_member pm WHERE pm.project_id = p.id AND pm.project_role = 'OWNER')) " +
        "FROM project p WHERE p.id = $membershipProjectId"
    )
    if ($transferState -ne "$($outsider.UserId):1:1") {
        throw "Project ownership and membership role did not commit together."
    }
    $formerOwnerTransfer = Invoke-ProjectApi -Method "POST" `
        -Path "/api/projects/$membershipProjectId/transfer" -Token $owner.Token `
        -Body @{ userId = $stranger.UserId }
    Assert-Response $formerOwnerTransfer 404 "NOT_FOUND" "former owner loses transfer permission"
    $newOwnerRemove = Invoke-ProjectApi -Method "DELETE" `
        -Path "/api/projects/$membershipProjectId/members/$($stranger.UserId)" -Token $outsider.Token
    Assert-Response $newOwnerRemove 404 "NOT_FOUND" "new owner cannot remove a departed member"
    $newOwnerRemovesDisabledMember = Invoke-ProjectApi -Method "DELETE" `
        -Path "/api/projects/$membershipProjectId/members/$($inactiveTransferTarget.UserId)" -Token $outsider.Token
    Assert-Response $newOwnerRemovesDisabledMember 200 "OK" "new owner can remove disabled member"
    $checks.Add("owner transfer atomically changes owner and both member roles")
    $checks.Add("failed ownership transfer rolls back owner and both member roles")

    $archivedMembershipProject = Invoke-ProjectApi -Method "POST" `
        -Path "/api/projects/$membershipProjectId/archive" -Token $outsider.Token `
        -Body @{ status = "ARCHIVED" }
    Assert-Response $archivedMembershipProject 200 "OK" "archive membership lifecycle project"
    $archivedMemberRemove = Invoke-ProjectApi -Method "DELETE" `
        -Path "/api/projects/$membershipProjectId/members/$($owner.UserId)" -Token $outsider.Token
    Assert-Response $archivedMemberRemove 409 "PROJECT_READ_ONLY" "archived project member removal blocked"
    $archivedMemberLeave = Invoke-ProjectApi -Method "POST" `
        -Path "/api/projects/$membershipProjectId/leave" -Token $owner.Token
    Assert-Response $archivedMemberLeave 409 "PROJECT_READ_ONLY" "archived project member leave blocked"
    $archivedOwnerTransfer = Invoke-ProjectApi -Method "POST" `
        -Path "/api/projects/$membershipProjectId/transfer" -Token $outsider.Token `
        -Body @{ userId = $owner.UserId }
    Assert-Response $archivedOwnerTransfer 409 "PROJECT_READ_ONLY" "archived project ownership transfer blocked"
    $checks.Add("archived projects reject all membership changes as read-only")

    [pscustomobject]@{
        Passed = $true
        Checks = $checks.Count
        Results = $checks
        TestAccounts = "generated and not printed"
    }
}
finally {
    $client.Dispose()
}
