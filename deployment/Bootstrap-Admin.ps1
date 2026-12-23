param(
    [string]$JavaExe = "java.exe"
)

$ErrorActionPreference = "Stop"
$workspace = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot "..")).Path
$classes = Join-Path $workspace "backend\target\ROOT\WEB-INF\classes"
$libraries = Join-Path $workspace "backend\target\ROOT\WEB-INF\lib"

if ([string]::IsNullOrWhiteSpace($env:TASKFLOW_ADMIN_USERNAME) -or
        [string]::IsNullOrWhiteSpace($env:TASKFLOW_ADMIN_PASSWORD)) {
    throw "Set the one-time bootstrap credentials in the current process environment first."
}
if (-not (Test-Path -LiteralPath (Join-Path $classes "cn\taskflow\cli\AdminBootstrap.class") -PathType Leaf) -or
        -not (Test-Path -LiteralPath $libraries -PathType Container)) {
    throw "Build the backend WAR before running the administrator bootstrap."
}

$classPath = $classes + ";" + (Join-Path $libraries "*")
$stdoutPath = [System.IO.Path]::GetTempFileName()
$stderrPath = [System.IO.Path]::GetTempFileName()
try {
    $arguments = @("--class-path", $classPath, "cn.taskflow.cli.AdminBootstrap")
    $argumentLine = ($arguments | ForEach-Object {
        '"' + $_.Replace('"', '\"') + '"'
    }) -join ' '
    $process = Start-Process -FilePath $JavaExe -ArgumentList $argumentLine `
        -WindowStyle Hidden -PassThru -Wait `
        -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath
    if ($process.ExitCode -ne 0) {
        throw "Administrator bootstrap did not complete."
    }
    $stdout = Get-Content -Raw -LiteralPath $stdoutPath
}
finally {
    Remove-Item -LiteralPath $stdoutPath, $stderrPath -Force -ErrorAction SilentlyContinue
}

if ($stdout -notmatch 'Administrator initialized; first login must change the password\.') {
    throw "Administrator bootstrap did not complete."
}
Write-Output "Administrator initialized; first login must change the password."
