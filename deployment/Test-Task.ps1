param(
    [string]$BaseUrl = "http://127.0.0.1:8081",
    [string]$MysqlExe = "E:\TaskFlowMySQL97\bin\mysql.exe",
    [int]$DatabasePort = 33307,
    [string]$DatabaseName = "taskflow_auth_test"
)

Add-Type -AssemblyName System.Net.Http

$uri = [uri]$BaseUrl
if ($uri.Scheme -ne "http" -or $uri.Host -notin @("127.0.0.1", "localhost")) {
    throw "TASK-01 smoke tests may only target a local HTTP server."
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

function Invoke-TaskApi {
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

function Assert-TaskResponse {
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

function Invoke-TaskSql {
    param([string]$Sql)
    $output = & $MysqlExe --no-defaults --protocol=TCP --host=127.0.0.1 `
        "--port=$DatabasePort" --user=root "--database=$DatabaseName" `
        --batch --skip-column-names "--execute=$Sql"
    if ($LASTEXITCODE -ne 0) {
        throw "A disposable task fixture query failed."
    }
    return (($output | ForEach-Object { "$_".Trim() }) -join "`n").Trim()
}

function New-TaskTestUser {
    param([string]$Prefix, [string]$Nickname)
    $username = $Prefix + [guid]::NewGuid().ToString("N")
    $password = "Task-" + [guid]::NewGuid().ToString("N") + "Z9"
    $register = Invoke-TaskApi -Method "POST" -Path "/api/auth/register" -Body @{
        username = $username
        password = $password
        nickname = $Nickname
    }
    Assert-TaskResponse $register 201 "OK" "$Prefix account registration"

    $login = Invoke-TaskApi -Method "POST" -Path "/api/auth/login" -Body @{
        username = $username
        password = $password
        rememberMe = $false
    }
    Assert-TaskResponse $login 200 "OK" "$Prefix account login"
    return [pscustomobject]@{
        Username = $username
        Token = $login.Body.data.token
        UserId = [long]$login.Body.data.user.id
    }
}

try {
    $owner = New-TaskTestUser "taskowner" "Task owner"
    $member = New-TaskTestUser "taskmember" "Task member"
    $helper = New-TaskTestUser "taskhelper" "Task helper"
    $outsider = New-TaskTestUser "taskout" "Task outsider"

    $projectName = "Tasks-" + [guid]::NewGuid().ToString("N").Substring(0, 8)
    $createdProject = Invoke-TaskApi -Method "POST" -Path "/api/projects" -Token $owner.Token -Body @{
        name = $projectName
    }
    Assert-TaskResponse $createdProject 201 "OK" "task project create"
    $projectId = [long]$createdProject.Body.data.project.id

    foreach ($account in @($member, $helper)) {
        $added = Invoke-TaskApi -Method "POST" -Path "/api/projects/$projectId/members" `
            -Token $owner.Token -Body @{ username = $account.Username }
        Assert-TaskResponse $added 201 "OK" "add task project member"
    }

    $createdTask = Invoke-TaskApi -Method "POST" -Path "/api/projects/$projectId/tasks" `
        -Token $owner.Token -Body @{
        title = "  Initial task  "
        description = "First line`nSecond line"
        priority = "high"
        dueAt = "2026-12-31"
        dueHasTime = $false
        assigneeUserIds = @($owner.UserId, $member.UserId)
    }
    Assert-TaskResponse $createdTask 201 "OK" "create multi-assignee task"
    $task = $createdTask.Body.data
    $taskId = [long]$task.id
    if ($task.title -ne "Initial task" -or $task.status -ne "TODO" -or
            $task.priority -ne "HIGH" -or $task.version -ne 1 -or
            $task.dueAt -ne "2026-12-31" -or $task.dueHasTime -or
            @($task.assignees).Count -ne 2 -or $task.creatorId -ne $owner.UserId) {
        throw "Task create response did not match normalized fields, version, due date, or assignees."
    }
    if ($createdTask.Raw -match '(?i)password_hash|system_role|account_status|credential_version') {
        throw "Task assignee summary leaked private account fields."
    }
    $checks.Add("normalized task create starts at version one with two assignees")

    $noAssigneeTask = Invoke-TaskApi -Method "POST" -Path "/api/projects/$projectId/tasks" `
        -Token $owner.Token -Body @{ title = "Unassigned task" }
    Assert-TaskResponse $noAssigneeTask 201 "OK" "create unassigned task"
    if (@($noAssigneeTask.Body.data.assignees).Count -ne 0 -or
            $noAssigneeTask.Body.data.priority -ne "MEDIUM") {
        throw "Task defaults did not allow an unassigned MEDIUM-priority task."
    }
    $noAssigneeTaskId = [long]$noAssigneeTask.Body.data.id

    $list = Invoke-TaskApi -Method "GET" -Path "/api/projects/$projectId/tasks?page=1&size=1" -Token $owner.Token
    Assert-TaskResponse $list 200 "OK" "project task list pagination"
    if ($list.Body.data.total -ne 2 -or $list.Body.data.size -ne 1 -or
            @($list.Body.data.items).Count -ne 1) {
        throw "Project task list did not honor pagination and total count."
    }
    $memberList = Invoke-TaskApi -Method "GET" -Path "/api/projects/$projectId/tasks" -Token $member.Token
    Assert-TaskResponse $memberList 200 "OK" "member task list visibility"
    $memberDetail = Invoke-TaskApi -Method "GET" -Path "/api/tasks/$taskId" -Token $member.Token
    Assert-TaskResponse $memberDetail 200 "OK" "member task detail visibility"
    if (@($memberDetail.Body.data.assignees).Count -ne 2) {
        throw "Task detail did not return its assignee summaries."
    }
    $outsiderList = Invoke-TaskApi -Method "GET" -Path "/api/projects/$projectId/tasks" -Token $outsider.Token
    Assert-TaskResponse $outsiderList 404 "NOT_FOUND" "non-member project task list"
    $outsiderDetail = Invoke-TaskApi -Method "GET" -Path "/api/tasks/$taskId" -Token $outsider.Token
    Assert-TaskResponse $outsiderDetail 404 "NOT_FOUND" "non-member task detail"
    $outsiderCreate = Invoke-TaskApi -Method "POST" -Path "/api/projects/$projectId/tasks" `
        -Token $outsider.Token -Body @{ title = "Denied task" }
    Assert-TaskResponse $outsiderCreate 404 "NOT_FOUND" "non-member task create"
    $invalidPage = Invoke-TaskApi -Method "GET" -Path "/api/projects/$projectId/tasks?page=0" -Token $owner.Token
    Assert-TaskResponse $invalidPage 400 "VALIDATION_ERROR" "invalid task page"
    $checks.Add("task project membership and pagination boundaries")

    $invalidTasks = @(
        @{ name = "empty title"; body = @{ title = " " } },
        @{ name = "overlong title"; body = @{ title = "x" * 101 } },
        @{ name = "invalid priority"; body = @{ title = "Bad priority"; priority = "URGENT" } },
        @{ name = "invalid date"; body = @{ title = "Bad date"; dueAt = "2026-02-30"; dueHasTime = $false } },
        @{ name = "timezone date rejected"; body = @{
                title = "Bad timezone"; dueAt = "2026-12-31T16:00Z"; dueHasTime = $true
            }
        },
        @{ name = "duplicate assignees"; body = @{
                title = "Duplicate assignees"; assigneeUserIds = @($member.UserId, $member.UserId)
            }
        },
        @{ name = "non-member assignee"; body = @{
                title = "Unknown assignee"; assigneeUserIds = @($outsider.UserId)
            }
        },
        @{ name = "too many assignees"; body = @{
                title = "Too many assignees"; assigneeUserIds = @(91001, 91002, 91003, 91004, 91005, 91006)
            }
        }
    )
    foreach ($case in $invalidTasks) {
        $invalid = Invoke-TaskApi -Method "POST" -Path "/api/projects/$projectId/tasks" `
            -Token $owner.Token -Body $case.body
        Assert-TaskResponse $invalid 400 "VALIDATION_ERROR" $case.name
    }
    $taskCountAfterValidation = Invoke-TaskSql "SELECT COUNT(*) FROM task WHERE project_id = $projectId"
    if ($taskCountAfterValidation -ne "2") {
        throw "Invalid create requests left a partial task row."
    }
    $checks.Add("task field and zero-to-five distinct member assignee validation")

    $dueState = Invoke-TaskSql (
        "SELECT CONCAT(task_status, ':', version, ':', priority, ':', " +
        "DATE_FORMAT(due_at, '%Y-%m-%d %H:%i'), ':', due_has_time) " +
        "FROM task WHERE id = $taskId"
    )
    if ($dueState -ne "TODO:1:HIGH:2026-12-31 23:59:0") {
        throw "Date-only due date was not stored at 23:59 without a time flag."
    }

    $assignmentTrigger = "reject_task_assignee_" + [guid]::NewGuid().ToString("N").Substring(0, 8)
    [void](Invoke-TaskSql (
        "CREATE TRIGGER $assignmentTrigger BEFORE DELETE ON task_assignee FOR EACH ROW " +
        "SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'TASK-01 assignment rollback fixture'"
    ))
    $failedAssignment = Invoke-TaskApi -Method "PUT" -Path "/api/tasks/$taskId/assignees" `
        -Token $owner.Token -Body @{ userIds = @($helper.UserId); version = 1 }
    Assert-TaskResponse $failedAssignment 503 "DATABASE_UNAVAILABLE" "assignment update transaction rollback"
    $rollbackState = Invoke-TaskSql (
        "SELECT CONCAT(version, ':', " +
        "(SELECT COUNT(*) FROM task_assignee WHERE task_id = $taskId), ':', " +
        "(SELECT COUNT(DISTINCT user_id) FROM task_assignee WHERE task_id = $taskId)) " +
        "FROM task WHERE id = $taskId"
    )
    if ($rollbackState -ne "1:2:2") {
        throw "Failed assignment update left a partial version or assignee change."
    }
    [void](Invoke-TaskSql "DROP TRIGGER $assignmentTrigger")
    $checks.Add("assignment write failure rolls back task version and assignee rows")

    $editedTask = Invoke-TaskApi -Method "PUT" -Path "/api/tasks/$taskId" `
        -Token $member.Token -Body @{
        title = "Edited task"
        description = "Edited description"
        priority = "LOW"
        dueAt = "2026-12-31T16:30"
        dueHasTime = $true
        version = 1
    }
    Assert-TaskResponse $editedTask 200 "OK" "assigned member edits task fields"
    if ($editedTask.Body.data.title -ne "Edited task" -or $editedTask.Body.data.version -ne 2 -or
            $editedTask.Body.data.dueAt -ne "2026-12-31T16:30" -or
            -not $editedTask.Body.data.dueHasTime) {
        throw "Task edit did not replace fields or increment version once."
    }
    $staleEdit = Invoke-TaskApi -Method "PUT" -Path "/api/tasks/$taskId" `
        -Token $owner.Token -Body @{
        title = "Stale edit"
        description = ""
        priority = "MEDIUM"
        version = 1
    }
    Assert-TaskResponse $staleEdit 409 "VERSION_CONFLICT" "stale task field update"
    if ($staleEdit.Body.data.current.version -ne 2 -or
            $staleEdit.Body.data.current.title -ne "Edited task") {
        throw "Task version conflict did not include the current task summary."
    }

    $addAssignee = Invoke-TaskApi -Method "PUT" -Path "/api/tasks/$taskId/assignees" `
        -Token $member.Token -Body @{ userIds = @($owner.UserId, $member.UserId, $helper.UserId); version = 2 }
    Assert-TaskResponse $addAssignee 200 "OK" "assignee adds another project member"
    if ($addAssignee.Body.data.version -ne 3 -or @($addAssignee.Body.data.assignees).Count -ne 3) {
        throw "Adding an assignee did not preserve the set or increment version once."
    }
    $memberRemoveOtherAssignee = Invoke-TaskApi -Method "PUT" -Path "/api/tasks/$taskId/assignees" `
        -Token $member.Token -Body @{ userIds = @($member.UserId, $helper.UserId); version = 3 }
    Assert-TaskResponse $memberRemoveOtherAssignee 403 "FORBIDDEN" "assignee cannot remove another assignee"
    $unchangedAfterDeniedAssignment = Invoke-TaskApi -Method "GET" -Path "/api/tasks/$taskId" -Token $owner.Token
    Assert-TaskResponse $unchangedAfterDeniedAssignment 200 "OK" "task after denied assignment change"
    if ($unchangedAfterDeniedAssignment.Body.data.version -ne 3 -or
            @($unchangedAfterDeniedAssignment.Body.data.assignees).Count -ne 3) {
        throw "Denied assignee removal changed task data."
    }

    $replaceAssignees = Invoke-TaskApi -Method "PUT" -Path "/api/tasks/$taskId/assignees" `
        -Token $owner.Token -Body @{ userIds = @($helper.UserId); version = 3 }
    Assert-TaskResponse $replaceAssignees 200 "OK" "owner replaces assignee set"
    if ($replaceAssignees.Body.data.version -ne 4 -or
            @($replaceAssignees.Body.data.assignees).Count -ne 1 -or
            $replaceAssignees.Body.data.assignees[0].userId -ne $helper.UserId) {
        throw "Owner assignee replacement did not persist the requested set."
    }
    $invalidAssignment = Invoke-TaskApi -Method "PUT" -Path "/api/tasks/$taskId/assignees" `
        -Token $owner.Token -Body @{ userIds = @($outsider.UserId); version = 4 }
    Assert-TaskResponse $invalidAssignment 400 "VALIDATION_ERROR" "non-member cannot be assigned"
    $staleAssignment = Invoke-TaskApi -Method "PUT" -Path "/api/tasks/$taskId/assignees" `
        -Token $owner.Token -Body @{ userIds = @($helper.UserId); version = 3 }
    Assert-TaskResponse $staleAssignment 409 "VERSION_CONFLICT" "stale assignee update"
    if ($staleAssignment.Body.data.current.version -ne 4) {
        throw "Stale assignee update did not return the current task version."
    }
    $checks.Add("task edit and assignee changes enforce permissions and optimistic versions")

    $assigneeDelete = Invoke-TaskApi -Method "DELETE" -Path "/api/tasks/$taskId" `
        -Token $helper.Token -Body @{ version = 4 }
    Assert-TaskResponse $assigneeDelete 403 "FORBIDDEN" "task assignee cannot delete task"
    $staleDelete = Invoke-TaskApi -Method "DELETE" -Path "/api/tasks/$taskId" `
        -Token $owner.Token -Body @{ version = 3 }
    Assert-TaskResponse $staleDelete 409 "VERSION_CONFLICT" "stale task delete"
    if ($staleDelete.Body.data.current.version -ne 4) {
        throw "Stale task delete did not return the current task summary."
    }
    $deleteTask = Invoke-TaskApi -Method "DELETE" -Path "/api/tasks/$taskId" `
        -Token $owner.Token -Body @{ version = 4 }
    Assert-TaskResponse $deleteTask 200 "OK" "owner soft-deletes task"
    if ($deleteTask.Body.data.taskId -ne $taskId -or $deleteTask.Body.data.version -ne 5 -or
            -not $deleteTask.Body.data.deletedAt) {
        throw "Task soft-delete response did not include the incremented version and deletion time."
    }
    $deletedState = Invoke-TaskSql (
        "SELECT CONCAT(deleted_at IS NOT NULL, ':', version, ':', " +
        "(SELECT COUNT(*) FROM task_assignee WHERE task_id = $taskId)) FROM task WHERE id = $taskId"
    )
    if ($deletedState -ne "1:5:1") {
        throw "Task soft delete did not preserve its row and existing assignee relation."
    }
    $deletedDetail = Invoke-TaskApi -Method "GET" -Path "/api/tasks/$taskId" -Token $member.Token
    Assert-TaskResponse $deletedDetail 404 "NOT_FOUND" "soft-deleted task detail hidden"
    $deletedList = Invoke-TaskApi -Method "GET" -Path "/api/projects/$projectId/tasks" -Token $owner.Token
    Assert-TaskResponse $deletedList 200 "OK" "soft-deleted task list exclusion"
    if ($deletedList.Body.data.total -ne 1 -or
            $deletedList.Body.data.items[0].id -ne $noAssigneeTaskId) {
        throw "Project task list included a soft-deleted task."
    }
    $deleteUnassigned = Invoke-TaskApi -Method "DELETE" -Path "/api/tasks/$noAssigneeTaskId" `
        -Token $owner.Token -Body @{ version = 1 }
    Assert-TaskResponse $deleteUnassigned 200 "OK" "owner deletes unassigned task"
    $checks.Add("soft delete increments version and hides but preserves task data")

    $archivedName = "TaskArchive-" + [guid]::NewGuid().ToString("N").Substring(0, 8)
    $archivedProject = Invoke-TaskApi -Method "POST" -Path "/api/projects" -Token $owner.Token -Body @{
        name = $archivedName
    }
    Assert-TaskResponse $archivedProject 201 "OK" "archived task project create"
    $archivedProjectId = [long]$archivedProject.Body.data.project.id
    $addArchivedMember = Invoke-TaskApi -Method "POST" `
        -Path "/api/projects/$archivedProjectId/members" -Token $owner.Token `
        -Body @{ username = $member.Username }
    Assert-TaskResponse $addArchivedMember 201 "OK" "add member to archived task project"
    $archivedTask = Invoke-TaskApi -Method "POST" -Path "/api/projects/$archivedProjectId/tasks" `
        -Token $owner.Token -Body @{ title = "Archived task"; assigneeUserIds = @() }
    Assert-TaskResponse $archivedTask 201 "OK" "create task before project archive"
    $archivedTaskId = [long]$archivedTask.Body.data.id
    $archive = Invoke-TaskApi -Method "POST" -Path "/api/projects/$archivedProjectId/archive" `
        -Token $owner.Token -Body @{ status = "ARCHIVED" }
    Assert-TaskResponse $archive 200 "OK" "archive task project"
    $archivedTaskDetail = Invoke-TaskApi -Method "GET" -Path "/api/tasks/$archivedTaskId" -Token $member.Token
    Assert-TaskResponse $archivedTaskDetail 200 "OK" "archived project task remains readable"
    $archivedCreateDenied = Invoke-TaskApi -Method "POST" -Path "/api/projects/$archivedProjectId/tasks" `
        -Token $owner.Token -Body @{ title = "Denied archived task" }
    Assert-TaskResponse $archivedCreateDenied 409 "PROJECT_READ_ONLY" "cannot create task in archived project"
    $archivedEditDenied = Invoke-TaskApi -Method "PUT" -Path "/api/tasks/$archivedTaskId" `
        -Token $owner.Token -Body @{
        title = "Cannot edit archived task"
        description = ""
        priority = "MEDIUM"
        version = 1
    }
    Assert-TaskResponse $archivedEditDenied 409 "PROJECT_READ_ONLY" "cannot edit task in archived project"
    $archivedAssigneeDenied = Invoke-TaskApi -Method "PUT" -Path "/api/tasks/$archivedTaskId/assignees" `
        -Token $owner.Token -Body @{ userIds = @(); version = 1 }
    Assert-TaskResponse $archivedAssigneeDenied 409 "PROJECT_READ_ONLY" "cannot assign task in archived project"
    $archivedDeleteDenied = Invoke-TaskApi -Method "DELETE" -Path "/api/tasks/$archivedTaskId" `
        -Token $owner.Token -Body @{ version = 1 }
    Assert-TaskResponse $archivedDeleteDenied 409 "PROJECT_READ_ONLY" "cannot delete task in archived project"
    $checks.Add("archived project tasks remain readable but reject writes")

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
