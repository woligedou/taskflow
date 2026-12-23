param(
    [string]$BaseUrl = "http://127.0.0.1:8081",
    [string]$MysqlExe = "E:\TaskFlowMySQL97\bin\mysql.exe",
    [int]$DatabasePort = 33307,
    [string]$DatabaseName = "taskflow_auth_test"
)

Add-Type -AssemblyName System.Net.Http

$uri = [uri]$BaseUrl
if ($uri.Scheme -ne "http" -or $uri.Host -notin @("127.0.0.1", "localhost")) {
    throw "BOARD-01 smoke tests may only target a local HTTP server."
}
if (-not (Test-Path -LiteralPath $MysqlExe -PathType Leaf)) {
    throw "MySQL client was not found at the configured local path."
}
if ($DatabasePort -lt 1024 -or $DatabasePort -gt 65535) {
    throw "Use a non-privileged test database port."
}

$client = [System.Net.Http.HttpClient]::new()
$base = $BaseUrl.TrimEnd("/")
$checks = [System.Collections.Generic.List[string]]::new()

function Invoke-BoardApi {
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

function Assert-BoardResponse {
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

function Invoke-BoardSql {
    param([string]$Sql)
    $output = & $MysqlExe --no-defaults --protocol=TCP --host=127.0.0.1 `
        "--port=$DatabasePort" --user=root "--database=$DatabaseName" `
        --batch --skip-column-names "--execute=$Sql"
    if ($LASTEXITCODE -ne 0) {
        throw "A disposable board fixture query failed."
    }
    return (($output | ForEach-Object { "$_".Trim() }) -join "`n").Trim()
}

function New-BoardTestUser {
    param([string]$Prefix, [string]$Nickname)
    $username = $Prefix + [guid]::NewGuid().ToString("N")
    $password = "Board-" + [guid]::NewGuid().ToString("N") + "Z9"
    $register = Invoke-BoardApi -Method "POST" -Path "/api/auth/register" -Body @{
        username = $username
        password = $password
        nickname = $Nickname
    }
    Assert-BoardResponse $register 201 "OK" "$Prefix account registration"

    $login = Invoke-BoardApi -Method "POST" -Path "/api/auth/login" -Body @{
        username = $username
        password = $password
        rememberMe = $false
    }
    Assert-BoardResponse $login 200 "OK" "$Prefix account login"
    return [pscustomobject]@{
        Username = $username
        Token = $login.Body.data.token
        UserId = [long]$login.Body.data.user.id
    }
}

try {
    $owner = New-BoardTestUser "boardowner" "Board owner"
    $member = New-BoardTestUser "boardmember" "Board member"
    $helper = New-BoardTestUser "boardhelper" "Board helper"
    $outsider = New-BoardTestUser "boardout" "Board outsider"

    $projectName = "Board-" + [guid]::NewGuid().ToString("N").Substring(0, 8)
    $createdProject = Invoke-BoardApi -Method "POST" -Path "/api/projects" -Token $owner.Token -Body @{
        name = $projectName
    }
    Assert-BoardResponse $createdProject 201 "OK" "board project create"
    $projectId = [long]$createdProject.Body.data.project.id
    foreach ($account in @($member, $helper)) {
        $added = Invoke-BoardApi -Method "POST" -Path "/api/projects/$projectId/members" `
            -Token $owner.Token -Body @{ username = $account.Username }
        Assert-BoardResponse $added 201 "OK" "add board project member"
    }

    $emptyBoard = Invoke-BoardApi -Method "GET" -Path "/api/projects/$projectId/board" -Token $owner.Token
    Assert-BoardResponse $emptyBoard 200 "OK" "empty board columns"
    if ((@($emptyBoard.Body.data.columns).Count -ne 3) -or
            $emptyBoard.Body.data.columns[0].status -ne "TODO" -or
            $emptyBoard.Body.data.columns[1].status -ne "DOING" -or
            $emptyBoard.Body.data.columns[2].status -ne "DONE" -or
            @($emptyBoard.Body.data.columns | Where-Object { $_.count -ne 0 }).Count -ne 0) {
        throw "An empty board did not return all three ordered empty columns."
    }

    $taskOne = Invoke-BoardApi -Method "POST" -Path "/api/projects/$projectId/tasks" `
        -Token $owner.Token -Body @{
        title = "Board task one"; priority = "HIGH"; assigneeUserIds = @($member.UserId)
    }
    Assert-BoardResponse $taskOne 201 "OK" "create first board task"
    $taskOneId = [long]$taskOne.Body.data.id
    $taskTwo = Invoke-BoardApi -Method "POST" -Path "/api/projects/$projectId/tasks" `
        -Token $owner.Token -Body @{
        title = "Board task two"; priority = "HIGH"; assigneeUserIds = @($member.UserId)
    }
    Assert-BoardResponse $taskTwo 201 "OK" "create second board task"
    $taskTwoId = [long]$taskTwo.Body.data.id
    $taskThree = Invoke-BoardApi -Method "POST" -Path "/api/projects/$projectId/tasks" `
        -Token $owner.Token -Body @{ title = "Board task three"; priority = "MEDIUM" }
    Assert-BoardResponse $taskThree 201 "OK" "create third board task"
    $taskThreeId = [long]$taskThree.Body.data.id
    $taskFour = Invoke-BoardApi -Method "POST" -Path "/api/projects/$projectId/tasks" `
        -Token $owner.Token -Body @{ title = "Board task four"; priority = "LOW" }
    Assert-BoardResponse $taskFour 201 "OK" "create fourth board task"
    $taskFourId = [long]$taskFour.Body.data.id

    $labelSuffix = [guid]::NewGuid().ToString("N").Substring(0, 8)
    $labelOneName = "boarda$labelSuffix"
    $labelTwoName = "boardb$labelSuffix"
    [void](Invoke-BoardSql (
        "INSERT INTO project_label (project_id, name) VALUES " +
        "($projectId, '$labelOneName'), ($projectId, '$labelTwoName')"
    ))
    $labelOneId = [long](Invoke-BoardSql "SELECT id FROM project_label WHERE project_id = $projectId AND name = '$labelOneName'")
    $labelTwoId = [long](Invoke-BoardSql "SELECT id FROM project_label WHERE project_id = $projectId AND name = '$labelTwoName'")
    [void](Invoke-BoardSql (
        "INSERT INTO task_label (task_id, project_id, label_id) VALUES " +
        "($taskOneId, $projectId, $labelOneId), ($taskTwoId, $projectId, $labelTwoId), " +
        "($taskThreeId, $projectId, $labelOneId), ($taskFourId, $projectId, $labelTwoId)"
    ))

    $moveOne = Invoke-BoardApi -Method "PUT" -Path "/api/tasks/$taskOneId/status" `
        -Token $owner.Token -Body @{ status = "DOING"; sortOrder = 20; version = 1 }
    Assert-BoardResponse $moveOne 200 "OK" "owner moves task to doing"
    $moveTwo = Invoke-BoardApi -Method "PUT" -Path "/api/tasks/$taskTwoId/status" `
        -Token $owner.Token -Body @{ status = "DONE"; sortOrder = 10; version = 1 }
    Assert-BoardResponse $moveTwo 200 "OK" "owner moves task to done"
    $orderThree = Invoke-BoardApi -Method "PUT" -Path "/api/tasks/$taskThreeId/status" `
        -Token $owner.Token -Body @{ status = "TODO"; sortOrder = 30; version = 1 }
    Assert-BoardResponse $orderThree 200 "OK" "owner sets todo task order"
    $orderFour = Invoke-BoardApi -Method "PUT" -Path "/api/tasks/$taskFourId/status" `
        -Token $owner.Token -Body @{ status = "TODO"; sortOrder = 10; version = 1 }
    Assert-BoardResponse $orderFour 200 "OK" "owner sets second todo task order"

    $board = Invoke-BoardApi -Method "GET" -Path "/api/projects/$projectId/board" -Token $member.Token
    Assert-BoardResponse $board 200 "OK" "member reads populated board"
    $columns = @($board.Body.data.columns)
    if ($columns.Count -ne 3 -or $columns[0].status -ne "TODO" -or $columns[0].count -ne 2 -or
            $columns[1].status -ne "DOING" -or $columns[1].count -ne 1 -or
            $columns[2].status -ne "DONE" -or $columns[2].count -ne 1) {
        throw "Board columns did not group the tasks and counts by status."
    }
    if ($columns[0].tasks[0].id -ne $taskFourId -or $columns[0].tasks[1].id -ne $taskThreeId -or
            $columns[1].tasks[0].sortOrder -ne 20 -or $columns[1].tasks[0].version -ne 2) {
        throw "Board task ordering or summary version/sortOrder was incorrect."
    }
    $checks.Add("fixed board columns, counts, stable order, and task summaries")

    $memberFilter = Invoke-BoardApi -Method "GET" `
        -Path "/api/projects/$projectId/board?assigneeId=$($member.UserId)" -Token $owner.Token
    Assert-BoardResponse $memberFilter 200 "OK" "board assignee filter"
    if (($memberFilter.Body.data.columns[1].count + $memberFilter.Body.data.columns[2].count) -ne 2) {
        throw "Assignee filtering did not return both assigned tasks."
    }
    $unassignedFilter = Invoke-BoardApi -Method "GET" `
        -Path "/api/projects/$projectId/board?assigneeId=unassigned" -Token $owner.Token
    Assert-BoardResponse $unassignedFilter 200 "OK" "board unassigned filter"
    if ($unassignedFilter.Body.data.columns[0].count -ne 2 -or
            $unassignedFilter.Body.data.columns[1].count -ne 0 -or
            $unassignedFilter.Body.data.columns[2].count -ne 0) {
        throw "Unassigned filter returned an unexpected task."
    }
    $labelFilter = Invoke-BoardApi -Method "GET" `
        -Path "/api/projects/$projectId/board?labelIds=$labelOneId" -Token $owner.Token
    Assert-BoardResponse $labelFilter 200 "OK" "board label filter"
    if ($labelFilter.Body.data.columns[0].count -ne 1 -or $labelFilter.Body.data.columns[1].count -ne 1) {
        throw "Label filter did not match tasks carrying the selected label."
    }
    $combinedLabelFilter = Invoke-BoardApi -Method "GET" `
        -Path "/api/projects/$projectId/board?labelIds=$labelOneId,$labelTwoId" -Token $owner.Token
    Assert-BoardResponse $combinedLabelFilter 200 "OK" "board multi-label union filter"
    if (($combinedLabelFilter.Body.data.columns | Measure-Object -Property count -Sum).Sum -ne 4) {
        throw "Multi-label filtering did not match tasks carrying either selected label."
    }
    $priorityFilter = Invoke-BoardApi -Method "GET" `
        -Path "/api/projects/$projectId/board?priority=HIGH" -Token $owner.Token
    Assert-BoardResponse $priorityFilter 200 "OK" "board priority filter"
    if (($priorityFilter.Body.data.columns | Measure-Object -Property count -Sum).Sum -ne 2) {
        throw "Priority filter did not return the expected high-priority tasks."
    }
    $invalidPriority = Invoke-BoardApi -Method "GET" `
        -Path "/api/projects/$projectId/board?priority=URGENT" -Token $owner.Token
    Assert-BoardResponse $invalidPriority 400 "VALIDATION_ERROR" "invalid board priority"
    $nonMemberAssigneeFilter = Invoke-BoardApi -Method "GET" `
        -Path "/api/projects/$projectId/board?assigneeId=$($outsider.UserId)" -Token $owner.Token
    Assert-BoardResponse $nonMemberAssigneeFilter 400 "VALIDATION_ERROR" "non-member board assignee filter"
    $unknownLabelFilter = Invoke-BoardApi -Method "GET" `
        -Path "/api/projects/$projectId/board?labelIds=999999999" -Token $owner.Token
    Assert-BoardResponse $unknownLabelFilter 400 "VALIDATION_ERROR" "unknown board label filter"
    $duplicateLabelFilter = Invoke-BoardApi -Method "GET" `
        -Path "/api/projects/$projectId/board?labelIds=$labelOneId,$labelOneId" -Token $owner.Token
    Assert-BoardResponse $duplicateLabelFilter 400 "VALIDATION_ERROR" "duplicate board label filter"
    $nonMemberBoard = Invoke-BoardApi -Method "GET" `
        -Path "/api/projects/$projectId/board" -Token $outsider.Token
    Assert-BoardResponse $nonMemberBoard 404 "NOT_FOUND" "non-member board access"
    $checks.Add("assignee, unassigned, multi-label, and priority filters are scoped and validated")

    $staleMove = Invoke-BoardApi -Method "PUT" -Path "/api/tasks/$taskOneId/status" `
        -Token $owner.Token -Body @{ status = "DONE"; sortOrder = 5; version = 1 }
    Assert-BoardResponse $staleMove 409 "VERSION_CONFLICT" "stale board task version"
    if ($staleMove.Body.data.current.version -ne 2 -or
            $staleMove.Body.data.current.status -ne "DOING" -or
            $staleMove.Body.data.current.sortOrder -ne 20) {
        throw "Status conflict did not include current status, order, and version."
    }
    $memberMove = Invoke-BoardApi -Method "PUT" -Path "/api/tasks/$taskOneId/status" `
        -Token $member.Token -Body @{ status = "DONE"; sortOrder = 5; version = 2 }
    Assert-BoardResponse $memberMove 200 "OK" "assigned member moves task"
    if ($memberMove.Body.data.status -ne "DONE" -or $memberMove.Body.data.sortOrder -ne 5 -or
            $memberMove.Body.data.version -ne 3) {
        throw "Assigned member status update did not increment task version exactly once."
    }
    $nonAssigneeMove = Invoke-BoardApi -Method "PUT" -Path "/api/tasks/$taskTwoId/status" `
        -Token $helper.Token -Body @{ status = "DOING"; sortOrder = 15; version = 2 }
    Assert-BoardResponse $nonAssigneeMove 403 "FORBIDDEN" "non-assignee member cannot move task"
    $invalidStatus = Invoke-BoardApi -Method "PUT" -Path "/api/tasks/$taskTwoId/status" `
        -Token $owner.Token -Body @{ status = "BLOCKED"; sortOrder = 1; version = 2 }
    Assert-BoardResponse $invalidStatus 400 "VALIDATION_ERROR" "invalid task status"
    $invalidSortOrder = Invoke-BoardApi -Method "PUT" -Path "/api/tasks/$taskTwoId/status" `
        -Token $owner.Token -Body @{ status = "DOING"; sortOrder = -1; version = 2 }
    Assert-BoardResponse $invalidSortOrder 400 "VALIDATION_ERROR" "negative task sort order"
    $checks.Add("status updates enforce assignment permission and optimistic version")

    $statusTrigger = "reject_board_task_update_" + [guid]::NewGuid().ToString("N").Substring(0, 8)
    [void](Invoke-BoardSql (
        "CREATE TRIGGER $statusTrigger BEFORE UPDATE ON task FOR EACH ROW " +
        "SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'BOARD-01 rollback acceptance fixture'"
    ))
    $failedMove = Invoke-BoardApi -Method "PUT" -Path "/api/tasks/$taskTwoId/status" `
        -Token $owner.Token -Body @{ status = "DOING"; sortOrder = 15; version = 2 }
    Assert-BoardResponse $failedMove 503 "DATABASE_UNAVAILABLE" "status update transaction rollback"
    $failedMoveState = Invoke-BoardSql (
        "SELECT CONCAT(version, ':', task_status, ':', sort_order, ':', completed_at IS NOT NULL) " +
        "FROM task WHERE id = $taskTwoId"
    )
    if ($failedMoveState -ne "2:DONE:10:1") {
        throw "Failed board update left a partial status, sort order, completion time, or version."
    }
    [void](Invoke-BoardSql "DROP TRIGGER $statusTrigger")
    $moveTwoAgain = Invoke-BoardApi -Method "PUT" -Path "/api/tasks/$taskTwoId/status" `
        -Token $owner.Token -Body @{ status = "DOING"; sortOrder = 15; version = 2 }
    Assert-BoardResponse $moveTwoAgain 200 "OK" "status update succeeds after rollback"
    $completedAtAfterMove = Invoke-BoardSql "SELECT completed_at IS NULL FROM task WHERE id = $taskTwoId"
    if ($completedAtAfterMove -ne "1" -or $moveTwoAgain.Body.data.version -ne 3) {
        throw "Leaving DONE did not clear completed_at or advance version."
    }
    $checks.Add("failed status update rolls back status, ordering, completion time, and version")

    $archivedProject = Invoke-BoardApi -Method "POST" -Path "/api/projects" -Token $owner.Token -Body @{
        name = "Archived-" + [guid]::NewGuid().ToString("N").Substring(0, 8)
    }
    Assert-BoardResponse $archivedProject 201 "OK" "create archived board project"
    $archivedProjectId = [long]$archivedProject.Body.data.project.id
    $archivedMember = Invoke-BoardApi -Method "POST" -Path "/api/projects/$archivedProjectId/members" `
        -Token $owner.Token -Body @{ username = $member.Username }
    Assert-BoardResponse $archivedMember 201 "OK" "add archived board member"
    $archivedTask = Invoke-BoardApi -Method "POST" -Path "/api/projects/$archivedProjectId/tasks" `
        -Token $owner.Token -Body @{ title = "Archived board task" }
    Assert-BoardResponse $archivedTask 201 "OK" "create task before board archive"
    $archivedTaskId = [long]$archivedTask.Body.data.id
    $archive = Invoke-BoardApi -Method "POST" -Path "/api/projects/$archivedProjectId/archive" `
        -Token $owner.Token -Body @{ status = "ARCHIVED" }
    Assert-BoardResponse $archive 200 "OK" "archive board project"
    $archivedBoard = Invoke-BoardApi -Method "GET" -Path "/api/projects/$archivedProjectId/board" `
        -Token $member.Token
    Assert-BoardResponse $archivedBoard 200 "OK" "archived project board remains readable"
    $archivedMove = Invoke-BoardApi -Method "PUT" -Path "/api/tasks/$archivedTaskId/status" `
        -Token $owner.Token -Body @{ status = "DOING"; sortOrder = 1; version = 1 }
    Assert-BoardResponse $archivedMove 409 "PROJECT_READ_ONLY" "archived project status update denied"
    $checks.Add("archived board remains readable and rejects status writes")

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
