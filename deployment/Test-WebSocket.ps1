param(
    [string]$BaseUrl = "http://127.0.0.1:8081",
    [string]$MysqlExe = "E:\TaskFlowMySQL97\bin\mysql.exe",
    [int]$DatabasePort = 33307,
    [string]$DatabaseName = "taskflow_auth_test"
)

Add-Type -AssemblyName System.Net.Http

$httpUri = [uri]$BaseUrl
if ($httpUri.Scheme -ne "http" -or $httpUri.Host -notin @("127.0.0.1", "localhost")) {
    throw "WS-01 smoke tests may only target a local HTTP server."
}
if (-not (Test-Path -LiteralPath $MysqlExe -PathType Leaf)) {
    throw "MySQL client was not found at the configured local path."
}
if ($DatabasePort -lt 1024 -or $DatabasePort -gt 65535) {
    throw "Use a non-privileged test database port."
}

$client = [System.Net.Http.HttpClient]::new()
$base = $BaseUrl.TrimEnd("/")
$socketBase = "ws://" + $httpUri.Authority + "/ws"
$origin = "http://" + $httpUri.Authority
$checks = [System.Collections.Generic.List[string]]::new()
$sockets = [System.Collections.Generic.List[System.Net.WebSockets.ClientWebSocket]]::new()

function Invoke-WebSocketApi {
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

function Assert-WebSocketApi {
    param([object]$Result, [int]$Status, [string]$Code, [string]$Name)
    if ($Result.Status -ne $Status -or $Result.Body.code -ne $Code) {
        throw "$Name failed: HTTP $($Result.Status), code $($Result.Body.code)."
    }
    if ($Result.Raw -match '(?i)"(?:password_hash|passwordHash)"\s*:|jdbc:mysql|SQLException|stack trace') {
        throw "$Name returned an internal diagnostic."
    }
    $checks.Add($Name)
}

function Invoke-WebSocketSql {
    param([string]$Sql)
    $output = & $MysqlExe --no-defaults --protocol=TCP --host=127.0.0.1 `
        "--port=$DatabasePort" --user=root "--database=$DatabaseName" `
        --batch --skip-column-names "--execute=$Sql"
    if ($LASTEXITCODE -ne 0) {
        throw "A disposable WebSocket fixture query failed."
    }
    return (($output | ForEach-Object { "$_".Trim() }) -join "`n").Trim()
}

function New-WebSocketTestUser {
    param([string]$Prefix, [string]$Nickname)
    $username = $Prefix + [guid]::NewGuid().ToString("N")
    $password = "WebSocket-" + [guid]::NewGuid().ToString("N") + "Z9"
    $register = Invoke-WebSocketApi -Method "POST" -Path "/api/auth/register" -Body @{
        username = $username
        password = $password
        nickname = $Nickname
    }
    Assert-WebSocketApi $register 201 "OK" "$Prefix account registration"
    $login = Invoke-WebSocketApi -Method "POST" -Path "/api/auth/login" -Body @{
        username = $username
        password = $password
        rememberMe = $false
    }
    Assert-WebSocketApi $login 200 "OK" "$Prefix account login"
    return [pscustomobject]@{
        Username = $username
        Password = $password
        Token = $login.Body.data.token
        UserId = [long]$login.Body.data.user.id
    }
}

function New-TaskFlowSocket {
    param([string]$OriginHeader, [string]$Query = "")
    $socket = [System.Net.WebSockets.ClientWebSocket]::new()
    if ($OriginHeader) {
        [void]$socket.Options.SetRequestHeader("Origin", $OriginHeader)
    }
    [void]$sockets.Add($socket)
    $uri = [uri]($socketBase + $Query)
    [void]$socket.ConnectAsync($uri, [System.Threading.CancellationToken]::None).GetAwaiter().GetResult()
    return $socket
}

function Send-WebSocketJson {
    param([System.Net.WebSockets.ClientWebSocket]$Socket, [object]$Message)
    $json = ConvertTo-Json -InputObject $Message -Depth 8 -Compress
    Send-WebSocketText -Socket $Socket -Text $json
}

function Send-WebSocketText {
    param([System.Net.WebSockets.ClientWebSocket]$Socket, [string]$Text)
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
    $segment = [System.ArraySegment[byte]]::new($bytes)
    [void]$Socket.SendAsync(
        $segment,
        [System.Net.WebSockets.WebSocketMessageType]::Text,
        $true,
        [System.Threading.CancellationToken]::None
    ).GetAwaiter().GetResult()
}

function New-WebSocketPayloadOfBytes {
    param([int]$ByteCount)
    $prefix = '{"type":"PING","padding":"'
    $suffix = '"}'
    $fixedBytes = [System.Text.Encoding]::UTF8.GetByteCount($prefix + $suffix)
    $paddingBytes = $ByteCount - $fixedBytes
    $threeByteCount = [int][Math]::Floor($paddingBytes / 3)
    $asciiCount = $paddingBytes - (3 * $threeByteCount)
    $paddingCharacter = [string][char]0x6C49
    $payload = $prefix + ($paddingCharacter * $threeByteCount) + ("x" * $asciiCount) + $suffix
    if ([System.Text.Encoding]::UTF8.GetByteCount($payload) -ne $ByteCount) {
        throw "The WebSocket payload did not match its requested UTF-8 byte count."
    }
    return $payload
}

function Receive-WebSocketMessage {
    param(
        [System.Net.WebSockets.ClientWebSocket]$Socket,
        [int]$TimeoutMilliseconds = 7000
    )
    $buffer = [byte[]]::new(4096)
    $memory = [System.IO.MemoryStream]::new()
    $timeout = [System.Threading.CancellationTokenSource]::new($TimeoutMilliseconds)
    try {
        do {
            $segment = [System.ArraySegment[byte]]::new($buffer)
            $result = $Socket.ReceiveAsync($segment, $timeout.Token).GetAwaiter().GetResult()
            if ($result.MessageType -eq [System.Net.WebSockets.WebSocketMessageType]::Close) {
                return [pscustomobject]@{
                    Closed = $true
                    CloseStatus = $result.CloseStatus
                    Data = $null
                }
            }
            $memory.Write($buffer, 0, $result.Count)
        } while (-not $result.EndOfMessage)
        $text = [System.Text.Encoding]::UTF8.GetString($memory.ToArray())
        return [pscustomobject]@{
            Closed = $false
            CloseStatus = $null
            Data = ($text | ConvertFrom-Json)
        }
    }
    finally {
        $timeout.Dispose()
        $memory.Dispose()
    }
}

function Send-WebSocketAuth {
    param([System.Net.WebSockets.ClientWebSocket]$Socket, [string]$Token)
    Send-WebSocketJson -Socket $Socket -Message @{
        type = "AUTH"
        token = $Token
        requestId = "auth-1"
    }
    return (Receive-WebSocketMessage -Socket $Socket)
}

function Assert-WebSocketMessage {
    param([object]$Message, [string]$Type, [string]$Code, [string]$Name)
    if ($Message.Closed -or $Message.Data.type -ne $Type) {
        throw "$Name expected $Type but did not receive that message."
    }
    if ($Code -and $Message.Data.code -ne $Code) {
        throw "$Name returned code $($Message.Data.code), expected $Code."
    }
    $checks.Add($Name)
}

try {
    $owner = New-WebSocketTestUser "wsowner" "WebSocket owner"
    $member = New-WebSocketTestUser "wsmember" "WebSocket member"
    $outsider = New-WebSocketTestUser "wsoutsider" "WebSocket outsider"
    $ownerSecondLogin = Invoke-WebSocketApi -Method "POST" -Path "/api/auth/login" -Body @{
        username = $owner.Username
        password = $owner.Password
        rememberMe = $false
    }
    Assert-WebSocketApi $ownerSecondLogin 200 "OK" "owner second session login"
    $ownerSecondToken = $ownerSecondLogin.Body.data.token

    $projectName = "WebSocket-" + [guid]::NewGuid().ToString("N").Substring(0, 8)
    $project = Invoke-WebSocketApi -Method "POST" -Path "/api/projects" -Token $owner.Token -Body @{
        name = $projectName
    }
    Assert-WebSocketApi $project 201 "OK" "WebSocket project create"
    $projectId = [long]$project.Body.data.project.id
    $added = Invoke-WebSocketApi -Method "POST" -Path "/api/projects/$projectId/members" `
        -Token $owner.Token -Body @{ username = $member.Username }
    Assert-WebSocketApi $added 201 "OK" "add WebSocket project member"
    $task = Invoke-WebSocketApi -Method "POST" -Path "/api/projects/$projectId/tasks" `
        -Token $owner.Token -Body @{ title = "WebSocket task"; assigneeUserIds = @($member.UserId) }
    Assert-WebSocketApi $task 201 "OK" "create WebSocket task"
    $taskId = [long]$task.Body.data.id

    $originRejected = $false
    $badOriginSocket = [System.Net.WebSockets.ClientWebSocket]::new()
    try {
        $badOriginSocket.Options.SetRequestHeader("Origin", "https://untrusted.example")
        $badOriginSocket.ConnectAsync(
            [uri]$socketBase,
            [System.Threading.CancellationToken]::None
        ).GetAwaiter().GetResult()
    }
    catch {
        $originRejected = $true
    }
    finally {
        $badOriginSocket.Dispose()
    }
    if (-not $originRejected) {
        throw "A disallowed browser origin completed the WebSocket handshake."
    }
    $checks.Add("unlisted browser Origin rejected during handshake")

    $queryTokenRejected = $false
    try {
        $queryTokenSocket = New-TaskFlowSocket -OriginHeader $origin `
            -Query ("?token=" + [uri]::EscapeDataString($owner.Token))
        $queryTokenClose = Receive-WebSocketMessage $queryTokenSocket
        $queryTokenRejected = $queryTokenClose.Closed
    }
    catch {
        $queryTokenRejected = $true
    }
    if (-not $queryTokenRejected) {
        throw "A query-string token was accepted instead of requiring the AUTH message."
    }
    $checks.Add("query-string token is rejected")

    $unauthenticated = New-TaskFlowSocket -OriginHeader $origin
    Send-WebSocketJson -Socket $unauthenticated -Message @{
        type = "SUBSCRIBE"
        projectId = $projectId
    }
    $authRequired = Receive-WebSocketMessage -Socket $unauthenticated
    Assert-WebSocketMessage $authRequired "ERROR" "AUTH_REQUIRED" "unauthenticated project message rejected"
    $unauthenticatedClose = Receive-WebSocketMessage $unauthenticated
    if (-not $unauthenticatedClose.Closed) {
        throw "Unauthenticated connection did not close after rejection."
    }

    $invalidTokenSocket = New-TaskFlowSocket -OriginHeader $origin
    $invalidAuth = Send-WebSocketAuth $invalidTokenSocket "invalid-token"
    Assert-WebSocketMessage $invalidAuth "ERROR" "UNAUTHENTICATED" "invalid WebSocket token rejected"
    $invalidTokenClose = Receive-WebSocketMessage $invalidTokenSocket
    if (-not $invalidTokenClose.Closed) {
        throw "Invalid token connection did not close."
    }

    $authTimeoutSocket = New-TaskFlowSocket -OriginHeader $origin
    $authTimeout = Receive-WebSocketMessage $authTimeoutSocket 12000
    if (-not $authTimeout.Closed) {
        throw "WebSocket did not close after the authentication idle timeout."
    }
    $checks.Add("unauthenticated idle connection closes after the five-second deadline")

    $ownerSocket = New-TaskFlowSocket -OriginHeader $origin
    $ownerAuth = Send-WebSocketAuth $ownerSocket $owner.Token
    Assert-WebSocketMessage $ownerAuth "AUTH_OK" $null "project owner WebSocket authentication"
    if ($ownerAuth.Data.userId -ne $owner.UserId) {
        throw "AUTH_OK returned the wrong user identity."
    }
    $memberSocket = New-TaskFlowSocket -OriginHeader $origin
    $memberAuth = Send-WebSocketAuth $memberSocket $member.Token
    Assert-WebSocketMessage $memberAuth "AUTH_OK" $null "project member WebSocket authentication"
    $outsiderSocket = New-TaskFlowSocket -OriginHeader $origin
    $outsiderAuth = Send-WebSocketAuth $outsiderSocket $outsider.Token
    Assert-WebSocketMessage $outsiderAuth "AUTH_OK" $null "outsider WebSocket authentication"

    Send-WebSocketJson $ownerSocket @{ type = "SUBSCRIBE"; requestId = "owner-sub"; projectId = $projectId }
    $ownerSubscribed = Receive-WebSocketMessage $ownerSocket
    Assert-WebSocketMessage $ownerSubscribed "SUBSCRIBED" $null "owner project subscription"
    Send-WebSocketJson $memberSocket @{ type = "SUBSCRIBE"; requestId = "member-sub"; projectId = $projectId }
    $memberSubscribed = Receive-WebSocketMessage $memberSocket
    Assert-WebSocketMessage $memberSubscribed "SUBSCRIBED" $null "member project subscription"
    Send-WebSocketJson $outsiderSocket @{ type = "SUBSCRIBE"; requestId = "outsider-sub"; projectId = $projectId }
    $outsiderDenied = Receive-WebSocketMessage $outsiderSocket
    Assert-WebSocketMessage $outsiderDenied "ERROR" "NOT_AUTHORIZED" "nonmember project subscription denied"

    Send-WebSocketJson $ownerSocket @{ type = "SUBSCRIBE"; requestId = "bad-sub"; projectId = 0 }
    $invalidSubscription = Receive-WebSocketMessage $ownerSocket
    Assert-WebSocketMessage $invalidSubscription "ERROR" "VALIDATION_ERROR" "invalid project subscription rejected"
    Send-WebSocketJson $ownerSocket @{ type = "PING"; requestId = "ping-1" }
    $pong = Receive-WebSocketMessage $ownerSocket
    Assert-WebSocketMessage $pong "PONG" $null "authenticated WebSocket ping"
    if ($pong.Data.requestId -ne "ping-1") {
        throw "PONG did not echo the request ID."
    }

    $firstMove = Invoke-WebSocketApi -Method "PUT" -Path "/api/tasks/$taskId/status" `
        -Token $owner.Token -Body @{ status = "DOING"; sortOrder = 20; version = 1 }
    Assert-WebSocketApi $firstMove 200 "OK" "committed task status update"
    foreach ($socket in @($ownerSocket, $memberSocket)) {
        $event = Receive-WebSocketMessage $socket
        Assert-WebSocketMessage $event "TASK_MOVED" $null "authorized subscriber receives committed event"
        if ($event.Data.projectId -ne $projectId -or $event.Data.data.taskId -ne $taskId -or
                $event.Data.data.status -ne "DOING" -or $event.Data.data.version -ne 2 -or
                $event.Data.data.operatorId -ne $owner.UserId -or
                [string]::IsNullOrWhiteSpace($event.Data.eventId) -or
                [string]::IsNullOrWhiteSpace($event.Data.occurredAt)) {
            throw "TASK_MOVED did not include the committed task and authorization fields."
        }
    }
    $committedState = Invoke-WebSocketSql "SELECT CONCAT(task_status, ':', version) FROM task WHERE id = $taskId"
    if ($committedState -ne "DOING:2") {
        throw "The event was observed before the matching task state was committed."
    }
    $checks.Add("TASK_MOVED payload matches the already committed database version")

    $conflict = Invoke-WebSocketApi -Method "PUT" -Path "/api/tasks/$taskId/status" `
        -Token $owner.Token -Body @{ status = "DONE"; sortOrder = 30; version = 1 }
    Assert-WebSocketApi $conflict 409 "VERSION_CONFLICT" "stale task update rejected"
    Send-WebSocketJson $ownerSocket @{ type = "PING"; requestId = "after-conflict" }
    $afterConflict = Receive-WebSocketMessage $ownerSocket
    Assert-WebSocketMessage $afterConflict "PONG" $null "version conflict emits no event"
    Send-WebSocketJson $outsiderSocket @{ type = "PING"; requestId = "outsider-ping" }
    $outsiderPong = Receive-WebSocketMessage $outsiderSocket
    Assert-WebSocketMessage $outsiderPong "PONG" $null "non-subscriber receives no project event"

    $ownerSecondSocket = New-TaskFlowSocket -OriginHeader $origin
    $ownerSecondAuth = Send-WebSocketAuth $ownerSecondSocket $ownerSecondToken
    Assert-WebSocketMessage $ownerSecondAuth "AUTH_OK" $null "second owner session authenticates"
    Send-WebSocketJson $ownerSecondSocket @{ type = "SUBSCRIBE"; projectId = $projectId }
    $ownerSecondSubscription = Receive-WebSocketMessage $ownerSecondSocket
    Assert-WebSocketMessage $ownerSecondSubscription "SUBSCRIBED" $null "second owner session subscribes"

    $removed = Invoke-WebSocketApi -Method "DELETE" `
        -Path "/api/projects/$projectId/members/$($member.UserId)" -Token $owner.Token
    Assert-WebSocketApi $removed 200 "OK" "remove subscribed project member"
    $secondMove = Invoke-WebSocketApi -Method "PUT" -Path "/api/tasks/$taskId/status" `
        -Token $owner.Token -Body @{ status = "DONE"; sortOrder = 30; version = 3 }
    Assert-WebSocketApi $secondMove 200 "OK" "task update after membership removal"
    $ownerSecondEvent = Receive-WebSocketMessage $ownerSocket
    Assert-WebSocketMessage $ownerSecondEvent "TASK_MOVED" $null "remaining owner receives later event"
    $ownerSecondSessionEvent = Receive-WebSocketMessage $ownerSecondSocket
    Assert-WebSocketMessage $ownerSecondSessionEvent "TASK_MOVED" $null `
        "second active owner session receives committed event"
    $removedMemberClose = Receive-WebSocketMessage $memberSocket
    if (-not $removedMemberClose.Closed) {
        throw "A removed project member kept receiving project events."
    }
    $checks.Add("removed member subscription is closed before later event delivery")

    $logoutSecond = Invoke-WebSocketApi -Method "POST" -Path "/api/auth/logout" -Token $ownerSecondToken
    Assert-WebSocketApi $logoutSecond 200 "OK" "revoke second WebSocket session"
    $thirdMove = Invoke-WebSocketApi -Method "PUT" -Path "/api/tasks/$taskId/status" `
        -Token $owner.Token -Body @{ status = "TODO"; sortOrder = 40; version = 4 }
    Assert-WebSocketApi $thirdMove 200 "OK" "task update after peer session revocation"
    $ownerThirdEvent = Receive-WebSocketMessage $ownerSocket
    Assert-WebSocketMessage $ownerThirdEvent "TASK_MOVED" $null "active owner receives third event"
    $revokedSocketClose = Receive-WebSocketMessage $ownerSecondSocket
    if (-not $revokedSocketClose.Closed) {
        throw "A revoked auth session continued receiving project events."
    }
    $checks.Add("revoked database session subscription is closed before later event delivery")

    Send-WebSocketJson $ownerSocket @{ type = "UNSUBSCRIBE"; requestId = "owner-unsub"; projectId = $projectId }
    $unsubscribed = Receive-WebSocketMessage $ownerSocket
    Assert-WebSocketMessage $unsubscribed "UNSUBSCRIBED" $null "project unsubscription"
    $fourthMove = Invoke-WebSocketApi -Method "PUT" -Path "/api/tasks/$taskId/status" `
        -Token $owner.Token -Body @{ status = "DOING"; sortOrder = 50; version = 5 }
    Assert-WebSocketApi $fourthMove 200 "OK" "task update after unsubscription"
    Send-WebSocketJson $ownerSocket @{ type = "PING"; requestId = "after-unsubscribe" }
    $afterUnsubscribe = Receive-WebSocketMessage $ownerSocket
    Assert-WebSocketMessage $afterUnsubscribe "PONG" $null "unsubscribed connection receives no event"

    $observerSocket = New-TaskFlowSocket -OriginHeader $origin
    $observerAuth = Send-WebSocketAuth $observerSocket $owner.Token
    Assert-WebSocketMessage $observerAuth "AUTH_OK" $null "disconnect observer authenticates"
    Send-WebSocketJson $observerSocket @{ type = "SUBSCRIBE"; projectId = $projectId }
    $observerSubscription = Receive-WebSocketMessage $observerSocket
    Assert-WebSocketMessage $observerSubscription "SUBSCRIBED" $null "disconnect observer subscribes"

    $disconnectSocket = New-TaskFlowSocket -OriginHeader $origin
    $disconnectAuth = Send-WebSocketAuth $disconnectSocket $owner.Token
    Assert-WebSocketMessage $disconnectAuth "AUTH_OK" $null "disconnecting client authenticates"
    Send-WebSocketJson $disconnectSocket @{ type = "SUBSCRIBE"; projectId = $projectId }
    $disconnectSubscription = Receive-WebSocketMessage $disconnectSocket
    Assert-WebSocketMessage $disconnectSubscription "SUBSCRIBED" $null "disconnecting client subscribes"
    [void]$disconnectSocket.CloseAsync(
        [System.Net.WebSockets.WebSocketCloseStatus]::NormalClosure,
        "test disconnect",
        [System.Threading.CancellationToken]::None
    ).GetAwaiter().GetResult()
    if ($disconnectSocket.State -ne [System.Net.WebSockets.WebSocketState]::Closed) {
        throw "The client-initiated WebSocket close handshake did not complete."
    }

    $disconnectMove = Invoke-WebSocketApi -Method "PUT" -Path "/api/tasks/$taskId/status" `
        -Token $owner.Token -Body @{ status = "DONE"; sortOrder = 60; version = 6 }
    Assert-WebSocketApi $disconnectMove 200 "OK" "task update after client disconnect"
    $observerEvent = Receive-WebSocketMessage $observerSocket
    Assert-WebSocketMessage $observerEvent "TASK_MOVED" $null `
        "remaining subscriber receives event after peer disconnect"
    $checks.Add("client-initiated close completes and subscription processing continues")

    $rateSocket = New-TaskFlowSocket -OriginHeader ""
    $rateAuth = Send-WebSocketAuth $rateSocket $owner.Token
    Assert-WebSocketMessage $rateAuth "AUTH_OK" $null "native WebSocket without Origin authenticates"
    for ($index = 1; $index -le 30; $index++) {
        Send-WebSocketJson $rateSocket @{ type = "PING"; requestId = "rate-$index" }
    }
    for ($index = 1; $index -le 29; $index++) {
        $ratePong = Receive-WebSocketMessage $rateSocket
        if ($ratePong.Closed -or $ratePong.Data.type -ne "PONG") {
            throw "A message below the per-connection rate limit was rejected."
        }
    }
    $rateLimited = Receive-WebSocketMessage $rateSocket
    Assert-WebSocketMessage $rateLimited "ERROR" "RATE_LIMITED" "message rate limit enforced"

    $boundarySocket = New-TaskFlowSocket -OriginHeader $origin
    $boundaryAuth = Send-WebSocketAuth $boundarySocket $owner.Token
    Assert-WebSocketMessage $boundaryAuth "AUTH_OK" $null "message-boundary test authenticates"
    $boundaryPayload = New-WebSocketPayloadOfBytes 8192
    Send-WebSocketText $boundarySocket $boundaryPayload
    $boundaryPong = Receive-WebSocketMessage $boundarySocket
    Assert-WebSocketMessage $boundaryPong "PONG" $null "8192-byte WebSocket message is accepted"

    $oversizedSocket = New-TaskFlowSocket -OriginHeader $origin
    $oversizedAuth = Send-WebSocketAuth $oversizedSocket $owner.Token
    Assert-WebSocketMessage $oversizedAuth "AUTH_OK" $null "oversized-message test authenticates"
    $oversizedPayload = New-WebSocketPayloadOfBytes 8193
    Send-WebSocketText $oversizedSocket $oversizedPayload
    $oversizedResult = Receive-WebSocketMessage $oversizedSocket
    if (-not $oversizedResult.Closed) {
        if ($oversizedResult.Data.type -ne "ERROR" -or
                $oversizedResult.Data.code -ne "VALIDATION_ERROR") {
            throw "An oversized WebSocket message did not return a validation error or close."
        }
        $oversizedClose = Receive-WebSocketMessage $oversizedSocket
        if (-not $oversizedClose.Closed) {
            throw "The connection stayed open after an oversized WebSocket message."
        }
    }
    $checks.Add("messages over 8192 UTF-8 bytes are rejected and closed")

    [pscustomobject]@{
        Passed = $true
        Checks = $checks.Count
        Results = $checks
        TestAccounts = "generated and not printed"
    }
}
finally {
    foreach ($socket in $sockets) {
        $socket.Dispose()
    }
    $client.Dispose()
}
