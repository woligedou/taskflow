param(
    [string]$BaseUrl = "http://127.0.0.1:8080",
    [ValidateSet("UP", "NOT_CONFIGURED", "DOWN")]
    [string]$ExpectedDatabase = "UP"
)

Add-Type -AssemblyName System.Net.Http

$expectedStatus = if ($ExpectedDatabase -eq "UP") { 200 } else { 503 }
$expectedCode = switch ($ExpectedDatabase) {
    "UP" { "OK" }
    "NOT_CONFIGURED" { "DATABASE_NOT_CONFIGURED" }
    "DOWN" { "DATABASE_UNAVAILABLE" }
}

$client = [System.Net.Http.HttpClient]::new()
try {
    $response = $client.GetAsync("$($BaseUrl.TrimEnd('/'))/api/health").GetAwaiter().GetResult()
    $body = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
    $contentType = $response.Content.Headers.ContentType
    $result = $body | ConvertFrom-Json

    $passed = (
        [int]$response.StatusCode -eq $expectedStatus -and
        $result.code -eq $expectedCode -and
        $result.data.application -eq "UP" -and
        $result.data.database -eq $ExpectedDatabase -and
        $response.Headers.CacheControl.NoStore -and
        $contentType.MediaType -eq "application/json" -and
        $contentType.CharSet -ieq "UTF-8" -and
        $body -notmatch "jdbc:mysql|SQLException|Access denied|stack trace"
    )

    [pscustomobject]@{
        Passed = $passed
        Status = [int]$response.StatusCode
        Code = $result.code
        Database = $result.data.database
        ContentType = $contentType.ToString()
    }

    if (-not $passed) {
        throw "Health response did not match the expected contract: $body"
    }
}
finally {
    $client.Dispose()
}
