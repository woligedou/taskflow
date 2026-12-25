param(
    [string]$JavaHome = "E:\开发工具\uni-app安卓开发\HBuilderX\plugins\amazon-corretto",
    [string]$AndroidSdk = "E:\开发工具\安卓开发工具\Sdk",
    [string]$GradleHome = "E:\开发工具\安卓本地打包\gradle-8.14.3",
    [string]$GradleUserHome = "E:\开发工具\安卓本地打包\Gradle缓存",
    [switch]$CheckOnly
)

$ErrorActionPreference = "Stop"
$JavaHome = (Resolve-Path -LiteralPath $JavaHome).Path
$AndroidSdk = (Resolve-Path -LiteralPath $AndroidSdk).Path
$GradleHome = (Resolve-Path -LiteralPath $GradleHome).Path
$GradleUserHome = [System.IO.Path]::GetFullPath($GradleUserHome)

$requiredFiles = @(
    (Join-Path $JavaHome "bin\java.exe"),
    (Join-Path $JavaHome "bin\javac.exe"),
    (Join-Path $JavaHome "release"),
    (Join-Path $AndroidSdk "platforms\android-36\android.jar"),
    (Join-Path $AndroidSdk "build-tools\36.0.0\aapt2.exe"),
    (Join-Path $AndroidSdk "build-tools\36.0.0\zipalign.exe"),
    (Join-Path $AndroidSdk "build-tools\36.0.0\apksigner.bat"),
    (Join-Path $GradleHome "bin\gradle.bat")
)
foreach ($file in $requiredFiles) {
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) {
        throw "Required Android build file is missing: $file"
    }
}
if ((Get-Content -LiteralPath (Join-Path $JavaHome "release") -Raw) -notmatch '(?m)^JAVA_VERSION="17\.') {
    throw "Select a JDK 17 installation for this Android build environment."
}

if (-not $CheckOnly) {
    # Process scope keeps the system Java and Android Studio runtime unchanged.
    $env:JAVA_HOME = $JavaHome
    $env:ANDROID_HOME = $AndroidSdk
    $env:ANDROID_SDK_ROOT = $AndroidSdk
    $env:GRADLE_HOME = $GradleHome
    $env:GRADLE_USER_HOME = $GradleUserHome
    $toolPaths = @(
        (Join-Path $JavaHome "bin"),
        (Join-Path $GradleHome "bin"),
        (Join-Path $AndroidSdk "platform-tools"),
        (Join-Path $AndroidSdk "cmdline-tools\latest\bin"),
        (Join-Path $AndroidSdk "build-tools\36.0.0")
    )
    $env:PATH = (($toolPaths + ($env:PATH -split ';')) | Select-Object -Unique) -join ';'
}

[pscustomobject]@{
    Mode = $(if ($CheckOnly) { "CheckOnly" } else { "CurrentProcessOnly" })
    JavaHome = $JavaHome
    AndroidSdk = $AndroidSdk
    CompileSdk = 36
    BuildTools = "36.0.0"
    GradleHome = $GradleHome
    GradleUserHome = $GradleUserHome
    NativeApkReady = $false
    RemainingGate = "Matching DCloud SDK/native project, AppKey, signing setup and an actual APK build"
}
