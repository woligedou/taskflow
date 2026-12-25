param(
    [string]$BaseUrl = "http://127.0.0.1:8081",
    [ValidateSet("unconfigured", "success", "upstream", "timeout")]
    [string]$Mode = "unconfigured",
    [string]$Username = "",
    [string]$Password = "",
    [string]$Token = ""
)

$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Net.Http
$client = [System.Net.Http.HttpClient]::new()
$base = $BaseUrl.TrimEnd("/")

function Invoke-Json {
    param([string]$Method, [string]$Path, [object]$Body, [string]$Token)
    $request = [System.Net.Http.HttpRequestMessage]::new(
        [System.Net.Http.HttpMethod]::new($Method),
        "$base$Path"
    )
    if ($null -ne $Body) {
        $json = ConvertTo-Json -InputObject $Body -Depth 8 -Compress
        $request.Content = [System.Net.Http.StringContent]::new(
            $json,
            [Text.Encoding]::UTF8,
            "application/json"
        )
    }
    if (-not [string]::IsNullOrWhiteSpace($Token)) {
        $request.Headers.Authorization =
            [System.Net.Http.Headers.AuthenticationHeaderValue]::new("Bearer", $Token)
    }
    try {
        $response = $client.SendAsync($request).GetAwaiter().GetResult()
        try {
            $raw = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
            return [pscustomobject]@{
                Status = [int]$response.StatusCode
                Raw = $raw
                Body = ($raw | ConvertFrom-Json)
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

try {
    if ([string]::IsNullOrWhiteSpace($Token)) {
        if ([string]::IsNullOrWhiteSpace($Username)) {
            $Username = "ai" + [guid]::NewGuid().ToString("N")
        }
        if ([string]::IsNullOrWhiteSpace($Password)) {
            $Password = "AI-" + [guid]::NewGuid().ToString("N") + "Z9"
        }
        $register = Invoke-Json "POST" "/api/auth/register" @{
            username = $Username
            password = $Password
            nickname = "AI smoke"
        } $null
        if ($register.Status -ne 201 -or $register.Body.code -ne "OK") {
            throw "AI smoke account registration failed."
        }
        $login = Invoke-Json "POST" "/api/auth/login" @{
            username = $Username
            password = $Password
            rememberMe = $false
        } $null
        if (($login.Status -ne 200) -or ($login.Body.code -ne "OK") -or
                [string]::IsNullOrWhiteSpace($login.Body.data.token)) {
            throw "AI smoke account login failed."
        }
        $Token = $login.Body.data.token
    }
    $result = Invoke-Json "POST" "/api/ai/ask" @{
        question = "Give one short task-planning suggestion."
    } $Token

    $expected = switch ($Mode) {
        "unconfigured" { @{ Status = 503; Code = "AI_UNAVAILABLE" } }
        "success" { @{ Status = 200; Code = "OK" } }
        "upstream" { @{ Status = 502; Code = "AI_UPSTREAM_ERROR" } }
        "timeout" { @{ Status = 504; Code = "AI_TIMEOUT" } }
    }
    if ($result.Status -ne $expected.Status -or $result.Body.code -ne $expected.Code) {
        throw "AI $Mode expected HTTP $($expected.Status)/$($expected.Code), got HTTP $($result.Status)/$($result.Body.code)."
    }
    if ((-not [string]::IsNullOrWhiteSpace($env:TASKFLOW_AI_API_KEY)) -and
            ($result.Raw -match [regex]::Escape($env:TASKFLOW_AI_API_KEY))) {
        throw "AI response leaked the configured API key."
    }
    if (($Mode -eq "success") -and
            (([string]::IsNullOrWhiteSpace($result.Body.data.answer)) -or
                [string]::IsNullOrWhiteSpace($result.Body.data.model))) {
        throw "AI success response did not contain the safe answer/model fields."
    }
    [pscustomobject]@{
        Passed = $true
        Mode = $Mode
        Status = $result.Status
        Code = $result.Body.code
        AnswerPresent = (-not [string]::IsNullOrWhiteSpace($result.Body.data.answer))
    } | Format-List
}
finally {
    $client.Dispose()
}
