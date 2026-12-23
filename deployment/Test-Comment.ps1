param(
    [string]$BaseUrl = "http://127.0.0.1:8081",
    [string]$MysqlExe = "E:\TaskFlowMySQL97\bin\mysql.exe",
    [int]$DatabasePort = 33307,
    [string]$DatabaseName = "taskflow_auth_test"
)

Add-Type -AssemblyName System.Net.Http

$uri = [uri]$BaseUrl
if ($uri.Scheme -ne "http" -or $uri.Host -notin @("127.0.0.1", "localhost")) {
    throw "COMMENT-01 smoke tests may only target a local HTTP server."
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

function Invoke-CommentApi {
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
            $parsedBody = $null
            if (-not [string]::IsNullOrWhiteSpace($bodyText)) {
                $parsedBody = $bodyText | ConvertFrom-Json
            }
            return [pscustomobject]@{
                Status = [int]$response.StatusCode
                ContentType = $response.Content.Headers.ContentType.MediaType
                Body = $parsedBody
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

function Assert-CommentResponse {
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

function Invoke-CommentSql {
    param([string]$Sql)
    $output = & $MysqlExe --no-defaults --protocol=TCP --host=127.0.0.1 `
        "--port=$DatabasePort" --user=root "--database=$DatabaseName" `
        --batch --skip-column-names "--execute=$Sql"
    if ($LASTEXITCODE -ne 0) {
        throw "A disposable comment fixture query failed."
    }
    return (($output | ForEach-Object { "$_".Trim() }) -join "`n").Trim()
}

function New-CommentTestUser {
    param([string]$Prefix, [string]$Nickname)
    $username = $Prefix + [guid]::NewGuid().ToString("N")
    $password = "Comment-" + [guid]::NewGuid().ToString("N") + "Z9"
    $register = Invoke-CommentApi -Method "POST" -Path "/api/auth/register" -Body @{
        username = $username
        password = $password
        nickname = $Nickname
    }
    Assert-CommentResponse $register 201 "OK" "$Prefix account registration"
    $login = Invoke-CommentApi -Method "POST" -Path "/api/auth/login" -Body @{
        username = $username
        password = $password
        rememberMe = $false
    }
    Assert-CommentResponse $login 200 "OK" "$Prefix account login"
    return [pscustomobject]@{
        Username = $username
        Token = $login.Body.data.token
        UserId = [long]$login.Body.data.user.id
    }
}

try {
    $owner = New-CommentTestUser "commentowner" "Comment owner"
    $assignee = New-CommentTestUser "commentassignee" "Comment assignee"
    $member = New-CommentTestUser "commentmember" "Comment member"
    $outsider = New-CommentTestUser "commentoutsider" "Comment outsider"
    $punctuationUser = New-CommentTestUser "comment@member" "Comment punctuation member"

    $projectName = "Comment-" + [guid]::NewGuid().ToString("N").Substring(0, 8)
    $project = Invoke-CommentApi -Method "POST" -Path "/api/projects" -Token $owner.Token -Body @{
        name = $projectName
    }
    Assert-CommentResponse $project 201 "OK" "comment project create"
    $projectId = [long]$project.Body.data.project.id
    foreach ($account in @($assignee, $member, $punctuationUser)) {
        $added = Invoke-CommentApi -Method "POST" -Path "/api/projects/$projectId/members" `
            -Token $owner.Token -Body @{ username = $account.Username }
        Assert-CommentResponse $added 201 "OK" "add comment project member"
    }
    $task = Invoke-CommentApi -Method "POST" -Path "/api/projects/$projectId/tasks" `
        -Token $owner.Token -Body @{ title = "Comment task"; assigneeUserIds = @($assignee.UserId) }
    Assert-CommentResponse $task 201 "OK" "create assigned comment task"
    $taskId = [long]$task.Body.data.id

    $anonymous = Invoke-CommentApi -Method "GET" -Path "/api/tasks/$taskId/comments"
    Assert-CommentResponse $anonymous 401 "UNAUTHENTICATED" "anonymous comment read denied"
    $memberList = Invoke-CommentApi -Method "GET" -Path "/api/tasks/$taskId/comments" -Token $member.Token
    Assert-CommentResponse $memberList 200 "OK" "project member reads empty comment list"
    if ($memberList.Body.data.total -ne 0 -or @($memberList.Body.data.items).Count -ne 0) {
        throw "A new task did not return an empty comment page."
    }

    $mentionText = "Review @$($assignee.Username) @$($member.Username) @$($outsider.Username) " +
        "@$($assignee.Username) @$($punctuationUser.Username)"
    $first = Invoke-CommentApi -Method "POST" -Path "/api/tasks/$taskId/comments" `
        -Token $member.Token -Body @{ content = $mentionText }
    Assert-CommentResponse $first 201 "OK" "member creates comment with mentions"
    $firstCommentId = [long]$first.Body.data.id
    if ($first.Body.data.content -cne $mentionText -or $first.Body.data.userId -ne $member.UserId -or
            $null -ne $first.Body.data.editedAt) {
        throw "The created comment did not return its author, plain text, and initial edit state."
    }
    $firstNotifications = Invoke-CommentSql (
        "SELECT CONCAT(notification_type, ':', user_id, ':', target_type, ':', target_project_id, ':', target_task_id) " +
        "FROM notification WHERE target_task_id = $taskId ORDER BY user_id"
    )
    $expectedNotifications = @(
        "COMMENT_ADDED:$($owner.UserId):TASK:$projectId`:$taskId",
        "COMMENT_MENTIONED:$($assignee.UserId):TASK:$projectId`:$taskId",
        "COMMENT_MENTIONED:$($punctuationUser.UserId):TASK:$projectId`:$taskId"
    ) -join "`n"
    if ($firstNotifications -ne $expectedNotifications) {
        throw "Comment notification mismatch. Expected=[$expectedNotifications] Actual=[$firstNotifications]"
    }
    $checks.Add("mention and normal recipients deduplicate; actor and non-member mention receive no notification")

    $decomposed = "Cafe" + [string][char]0x0301
    $second = Invoke-CommentApi -Method "POST" -Path "/api/tasks/$taskId/comments" `
        -Token $owner.Token -Body @{ content = $decomposed }
    Assert-CommentResponse $second 201 "OK" "owner creates normalized comment"
    $expectedCafe = "Caf" + [string][char]0x00E9
    if ($second.Body.data.content -cne $expectedCafe) {
        throw "Comment content was not NFC-normalized."
    }
    $newline = Invoke-CommentApi -Method "POST" -Path "/api/tasks/$taskId/comments" `
        -Token $member.Token -Body @{ content = "line one`nline two`tend" }
    Assert-CommentResponse $newline 201 "OK" "plain-text comment accepts line breaks and tabs"
    $maximum = [System.Char]::ConvertFromUtf32(0x1F600) * 500
    $atLimit = Invoke-CommentApi -Method "POST" -Path "/api/tasks/$taskId/comments" `
        -Token $member.Token -Body @{ content = $maximum }
    Assert-CommentResponse $atLimit 201 "OK" "500 Unicode code point comment accepted"
    if ($atLimit.Body.data.content -cne $maximum) {
        throw "The maximum-length Unicode comment was not preserved."
    }
    foreach ($invalidContent in @("", (" " * 3), ("x" * 501), "bad$([char]1)text")) {
        $invalid = Invoke-CommentApi -Method "POST" -Path "/api/tasks/$taskId/comments" `
            -Token $member.Token -Body @{ content = $invalidContent }
        Assert-CommentResponse $invalid 400 "VALIDATION_ERROR" "invalid comment content rejected"
    }
    $checks.Add("NFC normalization, 1-500 Unicode code points, and control-character validation")

    $firstPage = Invoke-CommentApi -Method "GET" -Path "/api/tasks/$taskId/comments?page=1&size=1" `
        -Token $member.Token
    Assert-CommentResponse $firstPage 200 "OK" "comment pagination first page"
    if ($firstPage.Body.data.total -ne 4 -or $firstPage.Body.data.items.Count -ne 1 -or
            $firstPage.Body.data.items[0].id -ne $firstCommentId) {
        throw "Comment pagination did not return stable chronological order and total."
    }
    $secondPage = Invoke-CommentApi -Method "GET" -Path "/api/tasks/$taskId/comments?page=2&size=1" `
        -Token $member.Token
    Assert-CommentResponse $secondPage 200 "OK" "comment pagination second page"
    if ($secondPage.Body.data.items[0].id -ne $second.Body.data.id) {
        throw "Comment pagination did not preserve created-at/id ordering."
    }
    $badPage = Invoke-CommentApi -Method "GET" -Path "/api/tasks/$taskId/comments?page=0" -Token $member.Token
    Assert-CommentResponse $badPage 400 "VALIDATION_ERROR" "invalid comment page rejected"
    $badSize = Invoke-CommentApi -Method "GET" -Path "/api/tasks/$taskId/comments?size=101" -Token $member.Token
    Assert-CommentResponse $badSize 400 "VALIDATION_ERROR" "oversized comment page rejected"

    $edited = Invoke-CommentApi -Method "PUT" -Path "/api/comments/$firstCommentId" `
        -Token $member.Token -Body @{ content = "Edited review" }
    Assert-CommentResponse $edited 200 "OK" "author edits comment within five minutes"
    if ($edited.Body.data.content -ne "Edited review" -or [string]::IsNullOrWhiteSpace($edited.Body.data.editedAt)) {
        throw "An edited comment did not update content and set editedAt."
    }
    $notAuthorEdit = Invoke-CommentApi -Method "PUT" -Path "/api/comments/$firstCommentId" `
        -Token $assignee.Token -Body @{ content = "Not the author" }
    Assert-CommentResponse $notAuthorEdit 403 "FORBIDDEN" "non-author comment edit denied"
    $expiredId = [long]$second.Body.data.id
    [void](Invoke-CommentSql (
        "UPDATE task_comment SET created_at = CURRENT_TIMESTAMP(3) - INTERVAL 5 MINUTE - INTERVAL 1 SECOND " +
        "WHERE id = $expiredId"
    ))
    $expired = Invoke-CommentApi -Method "PUT" -Path "/api/comments/$expiredId" `
        -Token $owner.Token -Body @{ content = "Too late" }
    Assert-CommentResponse $expired 409 "COMMENT_EDIT_EXPIRED" "edit after five-minute window denied"
    $versionAfterComments = Invoke-CommentSql "SELECT version FROM task WHERE id = $taskId"
    if ($versionAfterComments -ne "1") {
        throw "Comment creation or editing changed the parent task version."
    }

    $assigneeComment = Invoke-CommentApi -Method "POST" -Path "/api/tasks/$taskId/comments" `
        -Token $assignee.Token -Body @{ content = "Assignee's comment" }
    Assert-CommentResponse $assigneeComment 201 "OK" "assignee creates own comment"
    $assigneeCommentId = [long]$assigneeComment.Body.data.id
    $notAuthorDelete = Invoke-CommentApi -Method "DELETE" -Path "/api/comments/$assigneeCommentId" `
        -Token $member.Token
    Assert-CommentResponse $notAuthorDelete 403 "FORBIDDEN" "non-author non-owner comment delete denied"
    [void](Invoke-CommentSql (
        "UPDATE task_comment SET created_at = CURRENT_TIMESTAMP(3) - INTERVAL 5 MINUTE - INTERVAL 1 SECOND " +
        "WHERE id = $assigneeCommentId"
    ))
    $authorDelete = Invoke-CommentApi -Method "DELETE" -Path "/api/comments/$assigneeCommentId" `
        -Token $assignee.Token
    Assert-CommentResponse $authorDelete 200 "OK" "author can delete comment after edit window"
    if (-not $authorDelete.Body.data.deleted -or $authorDelete.Body.data.taskId -ne $taskId) {
        throw "Comment deletion did not return its identity and deleted state."
    }
    $ownerDelete = Invoke-CommentApi -Method "DELETE" -Path "/api/comments/$firstCommentId" -Token $owner.Token
    Assert-CommentResponse $ownerDelete 200 "OK" "project owner deletes another member comment"
    $repeatDelete = Invoke-CommentApi -Method "DELETE" -Path "/api/comments/$firstCommentId" -Token $owner.Token
    Assert-CommentResponse $repeatDelete 404 "NOT_FOUND" "deleted comment is no longer visible"

    $rollbackBefore = Invoke-CommentSql (
        "SELECT CONCAT((SELECT COUNT(*) FROM task_comment WHERE task_id = $taskId), ':', " +
        "(SELECT COUNT(*) FROM notification WHERE target_task_id = $taskId))"
    )
    $notificationTrigger = "reject_comment_notification_" + [guid]::NewGuid().ToString("N").Substring(0, 8)
    [void](Invoke-CommentSql (
        "CREATE TRIGGER $notificationTrigger BEFORE INSERT ON notification FOR EACH ROW " +
        "SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'COMMENT-01 notification rollback fixture'"
    ))
    $rollback = Invoke-CommentApi -Method "POST" -Path "/api/tasks/$taskId/comments" `
        -Token $member.Token -Body @{ content = "Rollback @$($assignee.Username)" }
    Assert-CommentResponse $rollback 503 "DATABASE_UNAVAILABLE" "comment notification failure returned safely"
    [void](Invoke-CommentSql "DROP TRIGGER $notificationTrigger")
    $rollbackAfter = Invoke-CommentSql (
        "SELECT CONCAT((SELECT COUNT(*) FROM task_comment WHERE task_id = $taskId), ':', " +
        "(SELECT COUNT(*) FROM notification WHERE target_task_id = $taskId))"
    )
    if ($rollbackAfter -ne $rollbackBefore) {
        throw "A notification failure left a comment or partial notification rows."
    }
    $checks.Add("notification constraint failure rolls back the comment and all recipient notifications")

    $rollbackRetry = Invoke-CommentApi -Method "POST" -Path "/api/tasks/$taskId/comments" `
        -Token $member.Token -Body @{ content = "Comment succeeds after rollback" }
    Assert-CommentResponse $rollbackRetry 201 "OK" "comment write succeeds after rollback"

    $hidden = Invoke-CommentApi -Method "GET" -Path "/api/tasks/$taskId/comments" -Token $outsider.Token
    Assert-CommentResponse $hidden 404 "NOT_FOUND" "non-member cannot read task comments"
    $hiddenDelete = Invoke-CommentApi -Method "DELETE" -Path "/api/comments/$($rollbackRetry.Body.data.id)" `
        -Token $outsider.Token
    Assert-CommentResponse $hiddenDelete 404 "NOT_FOUND" "non-member cannot delete task comment"

    $archived = Invoke-CommentApi -Method "POST" -Path "/api/projects/$projectId/archive" `
        -Token $owner.Token -Body @{ status = "ARCHIVED" }
    Assert-CommentResponse $archived 200 "OK" "archive comment project"
    $archivedRead = Invoke-CommentApi -Method "GET" -Path "/api/tasks/$taskId/comments" -Token $member.Token
    Assert-CommentResponse $archivedRead 200 "OK" "archived task comments remain readable"
    $archivedCreate = Invoke-CommentApi -Method "POST" -Path "/api/tasks/$taskId/comments" `
        -Token $owner.Token -Body @{ content = "Archived write" }
    Assert-CommentResponse $archivedCreate 409 "PROJECT_READ_ONLY" "archived comment create denied"
    $archivedEdit = Invoke-CommentApi -Method "PUT" -Path "/api/comments/$($rollbackRetry.Body.data.id)" `
        -Token $member.Token -Body @{ content = "Archived edit" }
    Assert-CommentResponse $archivedEdit 409 "PROJECT_READ_ONLY" "archived comment edit denied"
    $archivedDelete = Invoke-CommentApi -Method "DELETE" -Path "/api/comments/$($rollbackRetry.Body.data.id)" `
        -Token $owner.Token
    Assert-CommentResponse $archivedDelete 409 "PROJECT_READ_ONLY" "archived comment delete denied"

    $deletedTask = Invoke-CommentApi -Method "POST" -Path "/api/projects/$projectId/tasks" `
        -Token $owner.Token -Body @{ title = "Soft-deleted comment task" }
    Assert-CommentResponse $deletedTask 409 "PROJECT_READ_ONLY" "archived project rejects task creation"
    $restore = Invoke-CommentApi -Method "POST" -Path "/api/projects/$projectId/archive" `
        -Token $owner.Token -Body @{ status = "ACTIVE" }
    Assert-CommentResponse $restore 200 "OK" "restore comment project"
    $deletedTask = Invoke-CommentApi -Method "POST" -Path "/api/projects/$projectId/tasks" `
        -Token $owner.Token -Body @{ title = "Soft-deleted comment task" }
    Assert-CommentResponse $deletedTask 201 "OK" "create task for soft-delete visibility test"
    $deletedTaskId = [long]$deletedTask.Body.data.id
    $deletedComment = Invoke-CommentApi -Method "POST" -Path "/api/tasks/$deletedTaskId/comments" `
        -Token $member.Token -Body @{ content = "Hidden after task delete" }
    Assert-CommentResponse $deletedComment 201 "OK" "create comment for soft-delete visibility test"
    $deleteTask = Invoke-CommentApi -Method "DELETE" -Path "/api/tasks/$deletedTaskId" `
        -Token $owner.Token -Body @{ version = 1 }
    Assert-CommentResponse $deleteTask 200 "OK" "soft-delete task with comment"
    $hiddenTaskComments = Invoke-CommentApi -Method "GET" -Path "/api/tasks/$deletedTaskId/comments" `
        -Token $member.Token
    Assert-CommentResponse $hiddenTaskComments 404 "NOT_FOUND" "soft-deleted task comments hidden"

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
