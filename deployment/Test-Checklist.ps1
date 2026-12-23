param(
    [string]$BaseUrl = "http://127.0.0.1:8081",
    [string]$MysqlExe = "E:\TaskFlowMySQL97\bin\mysql.exe",
    [int]$DatabasePort = 33307,
    [string]$DatabaseName = "taskflow_auth_test"
)

Add-Type -AssemblyName System.Net.Http

$uri = [uri]$BaseUrl
if ($uri.Scheme -ne "http" -or $uri.Host -notin @("127.0.0.1", "localhost")) {
    throw "CHECKLIST-01 smoke tests may only target a local HTTP server."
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

function Invoke-ChecklistApi {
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
            $body = $null
            if (-not [string]::IsNullOrWhiteSpace($bodyText)) {
                $body = $bodyText | ConvertFrom-Json
            }
            return [pscustomobject]@{
                Status = [int]$response.StatusCode
                ContentType = $response.Content.Headers.ContentType.MediaType
                Body = $body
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

function Assert-ChecklistResponse {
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

function Invoke-ChecklistSql {
    param([string]$Sql)
    $output = & $MysqlExe --no-defaults --protocol=TCP --host=127.0.0.1 `
        "--port=$DatabasePort" --user=root "--database=$DatabaseName" `
        --batch --skip-column-names "--execute=$Sql"
    if ($LASTEXITCODE -ne 0) {
        throw "A disposable checklist fixture query failed."
    }
    return (($output | ForEach-Object { "$_".Trim() }) -join "`n").Trim()
}

function New-ChecklistTestUser {
    param([string]$Prefix, [string]$Nickname)
    $username = $Prefix + [guid]::NewGuid().ToString("N")
    $password = "Check-" + [guid]::NewGuid().ToString("N") + "Z9"
    $register = Invoke-ChecklistApi -Method "POST" -Path "/api/auth/register" -Body @{
        username = $username
        password = $password
        nickname = $Nickname
    }
    Assert-ChecklistResponse $register 201 "OK" "$Prefix account registration"

    $login = Invoke-ChecklistApi -Method "POST" -Path "/api/auth/login" -Body @{
        username = $username
        password = $password
        rememberMe = $false
    }
    Assert-ChecklistResponse $login 200 "OK" "$Prefix account login"
    return [pscustomobject]@{
        Username = $username
        Token = $login.Body.data.token
        UserId = [long]$login.Body.data.user.id
    }
}

try {
    $owner = New-ChecklistTestUser "checkowner" "Checklist owner"
    $assignee = New-ChecklistTestUser "checkassignee" "Checklist assignee"
    $member = New-ChecklistTestUser "checkmember" "Checklist member"
    $outsider = New-ChecklistTestUser "checkout" "Checklist outsider"

    $projectName = "Checklist-" + [guid]::NewGuid().ToString("N").Substring(0, 8)
    $createdProject = Invoke-ChecklistApi -Method "POST" -Path "/api/projects" -Token $owner.Token -Body @{
        name = $projectName
    }
    Assert-ChecklistResponse $createdProject 201 "OK" "checklist project create"
    $projectId = [long]$createdProject.Body.data.project.id
    foreach ($account in @($assignee, $member)) {
        $added = Invoke-ChecklistApi -Method "POST" -Path "/api/projects/$projectId/members" `
            -Token $owner.Token -Body @{ username = $account.Username }
        Assert-ChecklistResponse $added 201 "OK" "add checklist project member"
    }

    $createdTask = Invoke-ChecklistApi -Method "POST" -Path "/api/projects/$projectId/tasks" `
        -Token $owner.Token -Body @{
        title = "Checklist task"
        assigneeUserIds = @($assignee.UserId)
    }
    Assert-ChecklistResponse $createdTask 201 "OK" "create assigned checklist task"
    $taskId = [long]$createdTask.Body.data.id
    $empty = Invoke-ChecklistApi -Method "GET" -Path "/api/tasks/$taskId/checklist" -Token $member.Token
    Assert-ChecklistResponse $empty 200 "OK" "project member reads empty checklist"
    if ($empty.Body.data.taskVersion -ne 1 -or @($empty.Body.data.items).Count -ne 0) {
        throw "An empty checklist did not include the current task version and empty item list."
    }
    $anonymous = Invoke-ChecklistApi -Method "GET" -Path "/api/tasks/$taskId/checklist"
    Assert-ChecklistResponse $anonymous 401 "UNAUTHENTICATED" "anonymous checklist read denied"

    $first = Invoke-ChecklistApi -Method "POST" -Path "/api/tasks/$taskId/checklist" `
        -Token $assignee.Token -Body @{ content = "  First checkbox  "; version = 1 }
    Assert-ChecklistResponse $first 201 "OK" "assignee creates checklist item"
    $firstItemId = [long]$first.Body.data.item.id
    if ($first.Body.data.taskVersion -ne 2 -or $first.Body.data.item.content -ne "First checkbox" -or
            $first.Body.data.item.sortOrder -ne 0 -or $first.Body.data.item.isDone) {
        throw "Checklist create did not normalize content, append at zero, or advance the parent version."
    }

    $memberWrite = Invoke-ChecklistApi -Method "POST" -Path "/api/tasks/$taskId/checklist" `
        -Token $member.Token -Body @{ content = "Not assigned"; version = 2 }
    Assert-ChecklistResponse $memberWrite 403 "FORBIDDEN" "non-assignee checklist write denied"
    $stateAfterDeniedWrite = Invoke-ChecklistSql (
        "SELECT CONCAT(t.version, ':', (SELECT COUNT(*) FROM task_checklist_item ci WHERE ci.task_id = t.id)) " +
        "FROM task t WHERE t.id = $taskId"
    )
    if ($stateAfterDeniedWrite -ne "2:1") {
        throw "A denied checklist write changed the parent version or item count."
    }

    $edited = Invoke-ChecklistApi -Method "PUT" -Path "/api/checklist/$firstItemId" `
        -Token $assignee.Token -Body @{
        content = "Completed checkbox"; isDone = $true; sortOrder = 10; version = 2
    }
    Assert-ChecklistResponse $edited 200 "OK" "assignee edits, completes, and reorders item"
    if ($edited.Body.data.taskVersion -ne 3 -or $edited.Body.data.item.content -ne "Completed checkbox" -or
            -not $edited.Body.data.item.isDone -or $edited.Body.data.item.sortOrder -ne 10) {
        throw "Checklist edit did not update content/state/order and advance the parent version."
    }
    $decomposedContent = "Cafe" + [string][char]0x0301
    $second = Invoke-ChecklistApi -Method "POST" -Path "/api/tasks/$taskId/checklist" `
        -Token $owner.Token -Body @{ content = $decomposedContent; version = 3 }
    Assert-ChecklistResponse $second 201 "OK" "owner appends checklist item"
    $expectedCafe = "Caf" + [string][char]0x00E9
    if ($second.Body.data.taskVersion -ne 4 -or $second.Body.data.item.sortOrder -ne 11 -or
            $second.Body.data.item.content -cne $expectedCafe) {
        throw "Checklist append did not normalize content, place the item after the maximum order, and advance the version."
    }
    $staleEdit = Invoke-ChecklistApi -Method "PUT" -Path "/api/checklist/$firstItemId" `
        -Token $assignee.Token -Body @{
        content = "Stale checkbox"; isDone = $false; sortOrder = 0; version = 3
    }
    Assert-ChecklistResponse $staleEdit 409 "VERSION_CONFLICT" "stale checklist version rejected"
    if ($staleEdit.Body.data.current.version -ne 4) {
        throw "Checklist version conflict did not return the current task summary."
    }

    foreach ($invalidContent in @("", (" " * 4), ("x" * 101), "bad`nline")) {
        $invalid = Invoke-ChecklistApi -Method "POST" -Path "/api/tasks/$taskId/checklist" `
            -Token $owner.Token -Body @{ content = $invalidContent; version = 4 }
        Assert-ChecklistResponse $invalid 400 "VALIDATION_ERROR" "invalid checklist content rejected"
    }
    $unicodeContent = [System.Char]::ConvertFromUtf32(0x1F600) * 100
    $unicodeItem = Invoke-ChecklistApi -Method "POST" -Path "/api/tasks/$taskId/checklist" `
        -Token $owner.Token -Body @{ content = $unicodeContent; version = 4 }
    Assert-ChecklistResponse $unicodeItem 201 "OK" "100 Unicode code point checklist content accepted"
    if ($unicodeItem.Body.data.item.content -ne $unicodeContent) {
        throw "A 100-code-point checklist item was not preserved."
    }
    $checks.Add("NFC content normalization, 1-100 Unicode code point limit, and control rejection")

    $taskVersion = [long]$unicodeItem.Body.data.taskVersion
    $itemCount = 3
    while ($itemCount -lt 20) {
        $added = Invoke-ChecklistApi -Method "POST" -Path "/api/tasks/$taskId/checklist" `
            -Token $owner.Token -Body @{ content = "Boundary item $itemCount"; version = $taskVersion }
        Assert-ChecklistResponse $added 201 "OK" "add item up to checklist maximum"
        $taskVersion = [long]$added.Body.data.taskVersion
        $itemCount += 1
    }
    $atLimit = Invoke-ChecklistApi -Method "POST" -Path "/api/tasks/$taskId/checklist" `
        -Token $owner.Token -Body @{ content = "Item 21"; version = $taskVersion }
    Assert-ChecklistResponse $atLimit 400 "VALIDATION_ERROR" "twenty-first checklist item rejected"
    $limitState = Invoke-ChecklistSql (
        "SELECT CONCAT(version, ':', (SELECT COUNT(*) FROM task_checklist_item ci WHERE ci.task_id = t.id)) " +
        "FROM task t WHERE t.id = $taskId"
    )
    if ($limitState -ne "$taskVersion`:20") {
        throw "Checklist maximum rejection changed the task version or item count."
    }
    $checks.Add("twenty item checklist cap leaves task state unchanged on rejection")

    $staleDelete = Invoke-ChecklistApi -Method "DELETE" -Path "/api/checklist/$firstItemId" `
        -Token $assignee.Token -Body @{ version = ($taskVersion - 1) }
    Assert-ChecklistResponse $staleDelete 409 "VERSION_CONFLICT" "stale checklist delete rejected"
    $deleted = Invoke-ChecklistApi -Method "DELETE" -Path "/api/checklist/$firstItemId" `
        -Token $assignee.Token -Body @{ version = $taskVersion }
    Assert-ChecklistResponse $deleted 200 "OK" "assignee deletes checklist item"
    $taskVersion += 1
    if ($deleted.Body.data.taskVersion -ne $taskVersion -or $deleted.Body.data.itemId -ne $firstItemId) {
        throw "Checklist delete did not return its item identity and incremented task version."
    }
    $readded = Invoke-ChecklistApi -Method "POST" -Path "/api/tasks/$taskId/checklist" `
        -Token $owner.Token -Body @{ content = "Replacement item"; version = $taskVersion }
    Assert-ChecklistResponse $readded 201 "OK" "deleting an item frees checklist capacity"
    $taskVersion += 1
    if ($readded.Body.data.taskVersion -ne $taskVersion -or $readded.Body.data.item.sortOrder -ne 30) {
        throw "Checklist item append after deletion did not use the next stable sort order."
    }

    $otherProject = Invoke-ChecklistApi -Method "POST" -Path "/api/projects" -Token $owner.Token -Body @{
        name = "Other-" + [guid]::NewGuid().ToString("N").Substring(0, 8)
    }
    Assert-ChecklistResponse $otherProject 201 "OK" "create isolated second project"
    $otherTask = Invoke-ChecklistApi -Method "POST" `
        -Path "/api/projects/$($otherProject.Body.data.project.id)/tasks" `
        -Token $owner.Token -Body @{ title = "Other project task" }
    Assert-ChecklistResponse $otherTask 201 "OK" "create other project checklist task"
    $otherTaskId = [long]$otherTask.Body.data.id
    $otherItem = Invoke-ChecklistApi -Method "POST" -Path "/api/tasks/$otherTaskId/checklist" `
        -Token $owner.Token -Body @{ content = "Private item"; version = 1 }
    Assert-ChecklistResponse $otherItem 201 "OK" "create other project checklist item"
    $hiddenList = Invoke-ChecklistApi -Method "GET" -Path "/api/tasks/$otherTaskId/checklist" -Token $member.Token
    Assert-ChecklistResponse $hiddenList 404 "NOT_FOUND" "non-member checklist task hidden"
    $hiddenItem = Invoke-ChecklistApi -Method "PUT" -Path "/api/checklist/$($otherItem.Body.data.item.id)" `
        -Token $member.Token -Body @{
        content = "Cross project"; isDone = $false; sortOrder = 0; version = 2
    }
    Assert-ChecklistResponse $hiddenItem 404 "NOT_FOUND" "cross-project checklist item hidden"

    $rollbackTask = Invoke-ChecklistApi -Method "POST" -Path "/api/projects/$projectId/tasks" `
        -Token $owner.Token -Body @{ title = "Rollback checklist task"; assigneeUserIds = @($assignee.UserId) }
    Assert-ChecklistResponse $rollbackTask 201 "OK" "create checklist rollback task"
    $rollbackTaskId = [long]$rollbackTask.Body.data.id

    $insertTrigger = "reject_checklist_insert_" + [guid]::NewGuid().ToString("N").Substring(0, 8)
    [void](Invoke-ChecklistSql (
        "CREATE TRIGGER $insertTrigger BEFORE INSERT ON task_checklist_item FOR EACH ROW " +
        "SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'CHECKLIST-01 insert rollback fixture'"
    ))
    $insertFailure = Invoke-ChecklistApi -Method "POST" -Path "/api/tasks/$rollbackTaskId/checklist" `
        -Token $assignee.Token -Body @{ content = "Rollback insert"; version = 1 }
    Assert-ChecklistResponse $insertFailure 503 "DATABASE_UNAVAILABLE" "checklist insert rollback"
    $insertRollbackState = Invoke-ChecklistSql (
        "SELECT CONCAT(version, ':', (SELECT COUNT(*) FROM task_checklist_item ci WHERE ci.task_id = t.id)) " +
        "FROM task t WHERE t.id = $rollbackTaskId"
    )
    if ($insertRollbackState -ne "1:0") {
        throw "A failed checklist insert left a partial task version or item."
    }
    [void](Invoke-ChecklistSql "DROP TRIGGER $insertTrigger")
    $rollbackItem = Invoke-ChecklistApi -Method "POST" -Path "/api/tasks/$rollbackTaskId/checklist" `
        -Token $assignee.Token -Body @{ content = "Rollback item"; version = 1 }
    Assert-ChecklistResponse $rollbackItem 201 "OK" "checklist insert succeeds after rollback"
    $rollbackItemId = [long]$rollbackItem.Body.data.item.id

    $updateTrigger = "reject_checklist_update_" + [guid]::NewGuid().ToString("N").Substring(0, 8)
    [void](Invoke-ChecklistSql (
        "CREATE TRIGGER $updateTrigger BEFORE UPDATE ON task_checklist_item FOR EACH ROW " +
        "SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'CHECKLIST-01 update rollback fixture'"
    ))
    $updateFailure = Invoke-ChecklistApi -Method "PUT" -Path "/api/checklist/$rollbackItemId" `
        -Token $assignee.Token -Body @{
        content = "Failed update"; isDone = $true; sortOrder = 9; version = 2
    }
    Assert-ChecklistResponse $updateFailure 503 "DATABASE_UNAVAILABLE" "checklist update rollback"
    $updateRollbackState = Invoke-ChecklistSql (
        "SELECT CONCAT(t.version, ':', ci.content, ':', ci.is_done, ':', ci.sort_order) " +
        "FROM task t JOIN task_checklist_item ci ON ci.task_id = t.id " +
        "WHERE t.id = $rollbackTaskId AND ci.id = $rollbackItemId"
    )
    if ($updateRollbackState -ne "2:Rollback item:0:0") {
        throw "A failed checklist update left a partial version or item mutation."
    }
    [void](Invoke-ChecklistSql "DROP TRIGGER $updateTrigger")

    $deleteTrigger = "reject_checklist_delete_" + [guid]::NewGuid().ToString("N").Substring(0, 8)
    [void](Invoke-ChecklistSql (
        "CREATE TRIGGER $deleteTrigger BEFORE DELETE ON task_checklist_item FOR EACH ROW " +
        "SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'CHECKLIST-01 delete rollback fixture'"
    ))
    $deleteFailure = Invoke-ChecklistApi -Method "DELETE" -Path "/api/checklist/$rollbackItemId" `
        -Token $assignee.Token -Body @{ version = 2 }
    Assert-ChecklistResponse $deleteFailure 503 "DATABASE_UNAVAILABLE" "checklist delete rollback"
    $deleteRollbackState = Invoke-ChecklistSql (
        "SELECT CONCAT(t.version, ':', (SELECT COUNT(*) FROM task_checklist_item ci WHERE ci.task_id = t.id)) " +
        "FROM task t WHERE t.id = $rollbackTaskId"
    )
    if ($deleteRollbackState -ne "2:1") {
        throw "A failed checklist delete left a partial version or item deletion."
    }
    [void](Invoke-ChecklistSql "DROP TRIGGER $deleteTrigger")
    $rollbackUpdate = Invoke-ChecklistApi -Method "PUT" -Path "/api/checklist/$rollbackItemId" `
        -Token $assignee.Token -Body @{
        content = "Updated after rollback"; isDone = $true; sortOrder = 1; version = 2
    }
    Assert-ChecklistResponse $rollbackUpdate 200 "OK" "checklist update succeeds after rollback"
    $rollbackDelete = Invoke-ChecklistApi -Method "DELETE" -Path "/api/checklist/$rollbackItemId" `
        -Token $assignee.Token -Body @{ version = 3 }
    Assert-ChecklistResponse $rollbackDelete 200 "OK" "checklist delete succeeds after rollback"
    $checks.Add("insert, update, and delete SQL failures roll back both item data and parent version")

    $archived = Invoke-ChecklistApi -Method "POST" -Path "/api/projects/$projectId/archive" `
        -Token $owner.Token -Body @{ status = "ARCHIVED" }
    Assert-ChecklistResponse $archived 200 "OK" "archive checklist project"
    $archivedList = Invoke-ChecklistApi -Method "GET" -Path "/api/tasks/$taskId/checklist" -Token $member.Token
    Assert-ChecklistResponse $archivedList 200 "OK" "archived task checklist remains readable"
    $archivedCreate = Invoke-ChecklistApi -Method "POST" -Path "/api/tasks/$taskId/checklist" `
        -Token $owner.Token -Body @{ content = "Archived write"; version = $taskVersion }
    Assert-ChecklistResponse $archivedCreate 409 "PROJECT_READ_ONLY" "archived checklist create denied"
    $archivedUpdate = Invoke-ChecklistApi -Method "PUT" -Path "/api/checklist/$($second.Body.data.item.id)" `
        -Token $owner.Token -Body @{
        content = "Archived update"; isDone = $false; sortOrder = 11; version = $taskVersion
    }
    Assert-ChecklistResponse $archivedUpdate 409 "PROJECT_READ_ONLY" "archived checklist update denied"
    $archivedDelete = Invoke-ChecklistApi -Method "DELETE" -Path "/api/checklist/$($second.Body.data.item.id)" `
        -Token $owner.Token -Body @{ version = $taskVersion }
    Assert-ChecklistResponse $archivedDelete 409 "PROJECT_READ_ONLY" "archived checklist delete denied"
    $checks.Add("archived checklists remain readable but reject all writes")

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
