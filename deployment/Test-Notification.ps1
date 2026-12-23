param(
    [string]$BaseUrl = "http://127.0.0.1:8081",
    [string]$MysqlExe = "E:\TaskFlowMySQL97\bin\mysql.exe",
    [int]$DatabasePort = 33307,
    [string]$DatabaseName = "taskflow_auth_test"
)

Add-Type -AssemblyName System.Net.Http

$uri = [uri]$BaseUrl
if ($uri.Scheme -ne "http" -or $uri.Host -notin @("127.0.0.1", "localhost")) {
    throw "NOTIFY-01 smoke tests may only target a local HTTP server."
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

function Invoke-NotificationApi {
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

function Assert-NotificationResponse {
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

function Invoke-NotificationSql {
    param([string]$Sql)
    $output = & $MysqlExe --no-defaults --protocol=TCP --host=127.0.0.1 `
        "--port=$DatabasePort" --user=root "--database=$DatabaseName" `
        --batch --skip-column-names "--execute=$Sql"
    if ($LASTEXITCODE -ne 0) {
        throw "A disposable notification fixture query failed."
    }
    return (($output | ForEach-Object { "$_".Trim() }) -join "`n").Trim()
}

function New-NotificationTestUser {
    param([string]$Prefix, [string]$Nickname)
    $username = $Prefix + [guid]::NewGuid().ToString("N")
    $password = "Notification-" + [guid]::NewGuid().ToString("N") + "Z9"
    $register = Invoke-NotificationApi -Method "POST" -Path "/api/auth/register" -Body @{
        username = $username
        password = $password
        nickname = $Nickname
    }
    Assert-NotificationResponse $register 201 "OK" "$Prefix account registration"
    $login = Invoke-NotificationApi -Method "POST" -Path "/api/auth/login" -Body @{
        username = $username
        password = $password
        rememberMe = $false
    }
    Assert-NotificationResponse $login 200 "OK" "$Prefix account login"
    return [pscustomobject]@{
        Username = $username
        Password = $password
        Token = $login.Body.data.token
        UserId = [long]$login.Body.data.user.id
    }
}

try {
    $owner = New-NotificationTestUser "notifyowner" "Notification owner"
    $recipient = New-NotificationTestUser "notifyrecipient" "Notification recipient"

    $secondLogin = Invoke-NotificationApi -Method "POST" -Path "/api/auth/login" -Body @{
        username = $recipient.Username
        password = $recipient.Password
        rememberMe = $false
    }
    Assert-NotificationResponse $secondLogin 200 "OK" "recipient second device login"
    $secondToken = $secondLogin.Body.data.token

    $projectName = "Notification-" + [guid]::NewGuid().ToString("N").Substring(0, 8)
    $project = Invoke-NotificationApi -Method "POST" -Path "/api/projects" -Token $owner.Token -Body @{
        name = $projectName
    }
    Assert-NotificationResponse $project 201 "OK" "notification project create"
    $projectId = [long]$project.Body.data.project.id
    $added = Invoke-NotificationApi -Method "POST" -Path "/api/projects/$projectId/members" `
        -Token $owner.Token -Body @{ username = $recipient.Username }
    Assert-NotificationResponse $added 201 "OK" "add notification recipient"
    $task = Invoke-NotificationApi -Method "POST" -Path "/api/projects/$projectId/tasks" `
        -Token $owner.Token -Body @{ title = "Notification target task"; assigneeUserIds = @($recipient.UserId) }
    Assert-NotificationResponse $task 201 "OK" "create notification target task"
    $taskId = [long]$task.Body.data.id

    $anonymous = Invoke-NotificationApi -Method "GET" -Path "/api/notifications"
    Assert-NotificationResponse $anonymous 401 "UNAUTHENTICATED" "anonymous notification list denied"
    $missingRead = Invoke-NotificationApi -Method "PUT" -Path "/api/notifications/read-all"
    Assert-NotificationResponse $missingRead 401 "UNAUTHENTICATED" "anonymous mark-all denied"

    for ($index = 1; $index -le 3; $index++) {
        $comment = Invoke-NotificationApi -Method "POST" -Path "/api/tasks/$taskId/comments" `
            -Token $owner.Token -Body @{ content = "Notification fixture $index" }
        Assert-NotificationResponse $comment 201 "OK" "create notification fixture $index"
    }
    $ownerComment = Invoke-NotificationApi -Method "POST" -Path "/api/tasks/$taskId/comments" `
        -Token $recipient.Token -Body @{ content = "Owner notification fixture" }
    Assert-NotificationResponse $ownerComment 201 "OK" "create notification for second account"
    [void](Invoke-NotificationSql (
        "INSERT INTO notification (user_id, actor_id, notification_type, content, target_type, target_project_id) " +
        "VALUES ($($recipient.UserId), $($owner.UserId), 'PROJECT_MEMBER_ADDED', " +
        "'Project target fixture', 'PROJECT', $projectId)"
    ))

    $recipientList = Invoke-NotificationApi -Method "GET" -Path "/api/notifications" -Token $recipient.Token
    Assert-NotificationResponse $recipientList 200 "OK" "recipient reads own notification list"
    $recipientItems = @($recipientList.Body.data.items)
    if ($recipientList.Body.data.page -ne 1 -or $recipientList.Body.data.size -ne 20 -or
            $recipientList.Body.data.total -ne 4 -or $recipientItems.Count -ne 4) {
        throw "Default notification pagination or user isolation returned an unexpected result."
    }
    if (@($recipientItems | Where-Object {
                $_.isRead -ne $false -or
                ($_.targetType -eq "TASK" -and ($_.projectId -ne $projectId -or $_.taskId -ne $taskId)) -or
                ($_.targetType -eq "PROJECT" -and ($_.projectId -ne $projectId -or $null -ne $_.taskId)) -or
                $_.targetType -notin @("PROJECT", "TASK")
            }).Count -ne 0) {
        throw "A notification omitted its project/task target or initial unread state."
    }
    $expectedOrder = Invoke-NotificationSql (
        "SELECT GROUP_CONCAT(id ORDER BY created_at DESC, id DESC) " +
        "FROM notification WHERE user_id = $($recipient.UserId)"
    )
    $actualOrder = (@($recipientItems | ForEach-Object { [string]$_.id }) -join ",")
    if ($actualOrder -ne $expectedOrder) {
        throw "Notification ordering was not stable by created_at DESC and id DESC."
    }
    $checks.Add("recipient-only list includes task/project targets and stable descending order")

    $firstPage = Invoke-NotificationApi -Method "GET" -Path "/api/notifications?page=1&size=2" `
        -Token $recipient.Token
    Assert-NotificationResponse $firstPage 200 "OK" "notification first page"
    $secondPage = Invoke-NotificationApi -Method "GET" -Path "/api/notifications?page=2&size=2" `
        -Token $recipient.Token
    Assert-NotificationResponse $secondPage 200 "OK" "notification second page"
    if ($firstPage.Body.data.total -ne 4 -or @($firstPage.Body.data.items).Count -ne 2 -or
            @($secondPage.Body.data.items).Count -ne 2 -or
            $firstPage.Body.data.items[0].id -ne $recipientItems[0].id -or
            $secondPage.Body.data.items[0].id -ne $recipientItems[2].id -or
            $secondPage.Body.data.items[1].id -ne $recipientItems[3].id) {
        throw "Notification pagination did not preserve total, page size, and ordering."
    }
    $checks.Add("notification pagination preserves total and stable order across pages")

    $unread = Invoke-NotificationApi -Method "GET" -Path "/api/notifications?read=unread" -Token $recipient.Token
    Assert-NotificationResponse $unread 200 "OK" "unread notification filter"
    $read = Invoke-NotificationApi -Method "GET" -Path "/api/notifications?read=read" -Token $recipient.Token
    Assert-NotificationResponse $read 200 "OK" "read notification filter initially empty"
    if ($unread.Body.data.total -ne 4 -or $read.Body.data.total -ne 0) {
        throw "Read/unread notification filters returned incorrect totals."
    }
    foreach ($invalidPath in @(
            "/api/notifications?page=0",
            "/api/notifications?page=2147483648",
            "/api/notifications?size=101",
            "/api/notifications?read=unread-only",
            "/api/notifications/0/read",
            "/api/notifications/invalid/read"
        )) {
        $method = if ($invalidPath -match "/read$") { "PUT" } else { "GET" }
        $invalid = Invoke-NotificationApi -Method $method -Path $invalidPath -Token $recipient.Token
        Assert-NotificationResponse $invalid 400 "VALIDATION_ERROR" "invalid notification input rejected"
    }

    $ownNotificationId = [long]$recipientItems[0].id
    $otherNotificationIdText = Invoke-NotificationSql (
        "SELECT id FROM notification WHERE user_id = $($owner.UserId) ORDER BY id DESC LIMIT 1"
    )
    $otherNotificationId = [long]$otherNotificationIdText
    $marked = Invoke-NotificationApi -Method "PUT" -Path "/api/notifications/$ownNotificationId/read" `
        -Token $recipient.Token
    Assert-NotificationResponse $marked 200 "OK" "recipient marks own notification read"
    if (-not $marked.Body.data.isRead -or [string]::IsNullOrWhiteSpace($marked.Body.data.readAt)) {
        throw "Mark-read did not return a persisted read timestamp."
    }
    Start-Sleep -Milliseconds 1100
    $repeatMarked = Invoke-NotificationApi -Method "PUT" -Path "/api/notifications/$ownNotificationId/read" `
        -Token $secondToken
    Assert-NotificationResponse $repeatMarked 200 "OK" "second device repeats mark-read"
    if ($repeatMarked.Body.data.readAt -ne $marked.Body.data.readAt) {
        throw "An idempotent mark-read changed the original readAt value."
    }
    $otherRead = Invoke-NotificationApi -Method "PUT" `
        -Path "/api/notifications/$otherNotificationId/read" -Token $recipient.Token
    Assert-NotificationResponse $otherRead 404 "NOT_FOUND" "recipient cannot mark another user's notification"
    $otherState = Invoke-NotificationSql (
        "SELECT is_read FROM notification WHERE id = $otherNotificationId AND user_id = $($owner.UserId)"
    )
    if ($otherState -ne "0") {
        throw "A cross-user mark-read changed another user's notification."
    }
    $checks.Add("mark-read is idempotent across sessions and owner-scoped")

    $countAfterOne = Invoke-NotificationApi -Method "GET" -Path "/api/notifications/unread-count" `
        -Token $secondToken
    Assert-NotificationResponse $countAfterOne 200 "OK" "second device sees updated unread count"
    if ($countAfterOne.Body.data.count -ne 3) {
        throw "Unread count did not reflect the first device's committed read state."
    }
    $readAfterOne = Invoke-NotificationApi -Method "GET" -Path "/api/notifications?read=read" `
        -Token $recipient.Token
    Assert-NotificationResponse $readAfterOne 200 "OK" "read filter after mark-read"
    if ($readAfterOne.Body.data.total -ne 1) {
        throw "Read filter did not include the marked notification."
    }

    $triggerName = "reject_notification_update_" + [guid]::NewGuid().ToString("N").Substring(0, 8)
    [void](Invoke-NotificationSql (
        "CREATE TRIGGER $triggerName BEFORE UPDATE ON notification FOR EACH ROW " +
        "SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'NOTIFY-01 rollback fixture'"
    ))
    $failedMarkAll = Invoke-NotificationApi -Method "PUT" -Path "/api/notifications/read-all" `
        -Token $recipient.Token
    Assert-NotificationResponse $failedMarkAll 503 "DATABASE_UNAVAILABLE" "notification DB failure is normalized"
    [void](Invoke-NotificationSql "DROP TRIGGER $triggerName")
    $afterFailedMarkAll = Invoke-NotificationApi -Method "GET" -Path "/api/notifications/unread-count" `
        -Token $recipient.Token
    Assert-NotificationResponse $afterFailedMarkAll 200 "OK" "unread count after failed mark-all"
    if ($afterFailedMarkAll.Body.data.count -ne 3) {
        throw "A failed mark-all partially changed notification read state."
    }
    $checks.Add("database update failure returns a safe 503 and leaves read state unchanged")

    $markAll = Invoke-NotificationApi -Method "PUT" -Path "/api/notifications/read-all" -Token $recipient.Token
    Assert-NotificationResponse $markAll 200 "OK" "mark all notifications read"
    $repeatMarkAll = Invoke-NotificationApi -Method "PUT" -Path "/api/notifications/read-all" `
        -Token $secondToken
    Assert-NotificationResponse $repeatMarkAll 200 "OK" "second device repeats mark-all"
    if ($markAll.Body.data.updatedCount -ne 3 -or $repeatMarkAll.Body.data.updatedCount -ne 0) {
        throw "Mark-all did not return accurate idempotent transition counts."
    }
    $finalCount = Invoke-NotificationApi -Method "GET" -Path "/api/notifications/unread-count" `
        -Token $secondToken
    Assert-NotificationResponse $finalCount 200 "OK" "unread count after mark-all"
    if ($finalCount.Body.data.count -ne 0) {
        throw "Unread count remained nonzero after mark-all."
    }
    $finalRead = Invoke-NotificationApi -Method "GET" -Path "/api/notifications?read=read" `
        -Token $recipient.Token
    Assert-NotificationResponse $finalRead 200 "OK" "read filter after mark-all"
    if ($finalRead.Body.data.total -ne 4) {
        throw "Read filter did not include every recipient notification after mark-all."
    }
    $checks.Add("mark-all transition count, repeat behavior, and multi-session unread consistency")

    $ownerList = Invoke-NotificationApi -Method "GET" -Path "/api/notifications" -Token $owner.Token
    Assert-NotificationResponse $ownerList 200 "OK" "other account sees only own notifications"
    if ($ownerList.Body.data.total -ne 1 -or
            @($ownerList.Body.data.items | Where-Object { $_.id -eq $otherNotificationId }).Count -ne 1 -or
            $ownerList.Body.data.items[0].projectId -ne $projectId -or
            $ownerList.Body.data.items[0].taskId -ne $taskId) {
        throw "A second account did not receive an isolated notification with its target fields."
    }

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
