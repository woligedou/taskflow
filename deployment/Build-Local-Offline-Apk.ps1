param(
    [Parameter(Mandatory = $true)][string]$AppKey,
    [Parameter(Mandatory = $true)][string]$StorePassword,
    [string]$KeyPassword = "",
    [string]$Alias = "__uni__0cbee0f",
    [string]$WorkRoot = "E:\TaskFlowOfflineBuild",
    [string]$GradleUserHome = "E:\TaskFlowGradleHome",
    [string]$OfflineSdkRoot = "E:\开发工具\安卓本地打包\最新版\5.39\Android-SDK@5.39.82703_20261209\Android-SDK@5.39.82703_20261209",
    [string]$AndroidSdk = "E:\开发工具\安卓开发工具\Sdk",
    [string]$JavaHome = "E:\开发工具\uni-app安卓开发\HBuilderX\plugins\amazon-corretto",
    [string]$GradleBat = "E:\开发工具\安卓本地打包\gradle-8.14.3\bin\gradle.bat",
    [string]$KeystoreFile = "",
    [string]$AppId = "__UNI__0CBEE0F",
    [string]$PackageName = "cn.taskflow.mobile",
    [string]$AppName = "TaskFlow",
    [string]$VersionName = "0.1.0",
    [string]$VersionCode = "100",
    [string]$OutputApk = "",
    [switch]$SkipResourceExport,
    [switch]$SkipGradleBuild
)

$ErrorActionPreference = "Stop"
if ([string]::IsNullOrWhiteSpace($KeyPassword)) { $KeyPassword = $StorePassword }

$repoRoot = Split-Path -Parent $PSScriptRoot
$mobileDir = Join-Path $repoRoot "mobile"
if ([string]::IsNullOrWhiteSpace($KeystoreFile)) {
    $KeystoreFile = Join-Path $mobileDir "unpackage\cache\cloudcertificate\package.keystore"
}
if ([string]::IsNullOrWhiteSpace($OutputApk)) {
    $OutputApk = Join-Path $repoRoot "TaskFlow-local-offline-$VersionName.apk"
}

foreach ($required in @(
    (Join-Path $OfflineSdkRoot "SDK\libs\lib.5plus.base-release.aar"),
    (Join-Path $OfflineSdkRoot "SDK\assets\data\dcloud_properties.xml"),
    (Join-Path $OfflineSdkRoot "HBuilder-Integrate-AS\settings.gradle"),
    $AndroidSdk,
    $JavaHome,
    $GradleBat,
    $KeystoreFile
)) {
    if (-not (Test-Path -LiteralPath $required)) {
        throw "Required path not found: $required"
    }
}

if (-not $SkipResourceExport) {
    $cli = "E:\开发工具\uni-app安卓开发\HBuilderX\cli.exe"
    if (-not (Test-Path -LiteralPath $cli)) { throw "HBuilderX cli.exe not found: $cli" }
    Write-Host "[1/6] Exporting latest uni-app resources via HBuilderX CLI..."
    & $cli open | Out-Null
    Start-Sleep -Seconds 8
    $exportOut = & $cli publish app-android --project $mobileDir --type appResource 2>&1 | Out-String
    Write-Host $exportOut
    if ($exportOut -notmatch "导出成功|success|AppResource" -and -not (Test-Path -LiteralPath (Join-Path $mobileDir "unpackage\resources\$AppId\www\manifest.json"))) {
        throw "HBuilderX resource export failed."
    }
}

$exportedAppDir = Join-Path $mobileDir "unpackage\resources\$AppId"
if (-not (Test-Path -LiteralPath "$exportedAppDir\www\manifest.json")) {
    throw "Exported app resource missing: $exportedAppDir"
}

# WorkRoot must be an ASCII path to avoid AGP/aapt2 non-ASCII path issues.
if ($WorkRoot -match '[^\x00-\x7F]') { throw "WorkRoot must be an ASCII-only path: $WorkRoot" }
if (Test-Path -LiteralPath $WorkRoot) {
    $marker = Join-Path $WorkRoot ".taskflow-offline-build"
    if (-not (Test-Path -LiteralPath $marker)) {
        throw "Refusing to clean non-managed WorkRoot (missing .taskflow-offline-build marker): $WorkRoot"
    }
    Remove-Item -LiteralPath $WorkRoot -Recurse -Force
}
New-Item -ItemType Directory -Path $WorkRoot -Force | Out-Null
Set-Content -LiteralPath (Join-Path $WorkRoot ".taskflow-offline-build") -Value "TaskFlowOffline" -Encoding ASCII

Write-Host "[2/6] Copying official HBuilder-Integrate-AS template to $WorkRoot ..."
$templateDir = Join-Path $OfflineSdkRoot "HBuilder-Integrate-AS"
Get-ChildItem -LiteralPath $templateDir -Force | Where-Object { $_.Name -notin @('.gradle', 'build', 'local.properties') } | ForEach-Object {
    Copy-Item -LiteralPath $_.FullName -Destination $WorkRoot -Recurse -Force
}
Rename-Item -LiteralPath (Join-Path $WorkRoot "simpleDemo") -NewName "app"
$appDir = Join-Path $WorkRoot "app"

# Clean demo resources
Get-ChildItem -LiteralPath "$appDir\src\main\assets\apps" -Force -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force
Get-ChildItem -LiteralPath "$appDir\libs" -Force -ErrorAction SilentlyContinue | Remove-Item -Force
Remove-Item -LiteralPath "$appDir\test.jks" -Force -ErrorAction SilentlyContinue

# Replace default DCloud launcher icon & splash with TaskFlow desktop icon (persistent across rebuilds)
$iconAssetsRoot = Join-Path $repoRoot "assets\android-icons"
if (Test-Path -LiteralPath $iconAssetsRoot) {
    Remove-Item -LiteralPath "$appDir\src\main\res\drawable\icon.png" -Force -ErrorAction SilentlyContinue
    $iconDirsCopied = 0
    Get-ChildItem -LiteralPath $iconAssetsRoot -Directory | Where-Object { $_.Name -like 'drawable-*' } | ForEach-Object {
        $destDir = Join-Path "$appDir\src\main\res" $_.Name
        New-Item -ItemType Directory -Path $destDir -Force | Out-Null
        Copy-Item -LiteralPath (Join-Path $_.FullName 'icon.png') -Destination (Join-Path $destDir 'icon.png') -Force
        $iconDirsCopied++
    }
    if ($iconDirsCopied -lt 4) { throw "TaskFlow launcher icons missing under $iconAssetsRoot" }
    $splashSrc = Join-Path $iconAssetsRoot 'splash.png'
    if (Test-Path -LiteralPath $splashSrc) {
        Copy-Item -LiteralPath $splashSrc -Destination "$appDir\src\main\res\drawable\splash.png" -Force
    }
} else {
    throw "Missing TaskFlow android icon directory: $iconAssetsRoot"
}

# Copy DCloud SDK base libs (minimal uni-app set + install-apk per official docs)
$sdkLibs = Join-Path $OfflineSdkRoot "SDK\libs"
foreach ($aar in @(
    'lib.5plus.base-release.aar',
    'uniapp-v8-release.aar',
    'android-gif-drawable-1.2.29.aar',
    'breakpad-build-release.aar',
    'oaid_sdk_1.0.25.aar',
    'install-apk-release.aar'
)) {
    Copy-Item -LiteralPath (Join-Path $sdkLibs $aar) -Destination "$appDir\libs\$aar" -Force
}

# Copy SDK data and latest app resources
Copy-Item -Path (Join-Path $OfflineSdkRoot "SDK\assets\data\*") -Destination "$appDir\src\main\assets\data" -Recurse -Force
Copy-Item -LiteralPath $exportedAppDir -Destination "$appDir\src\main\assets\apps\$AppId" -Recurse -Force

Write-Host "[3/6] Writing dcloud_control.xml, dcloud_properties.xml, AndroidManifest.xml ..."
$dcloudControl = @"
<?xml version="1.0" encoding="utf-8"?>
<hbuilder version="1.9.9.82703">
  <apps>
    <app appid="$AppId" appver="$VersionName"/>
  </apps>
</hbuilder>
"@
Set-Content -LiteralPath "$appDir\src\main\assets\data\dcloud_control.xml" -Value $dcloudControl -Encoding UTF8

$dcloudProperties = @'
<?xml version="1.0" encoding="utf-8"?>
<properties>
  <features>
    <feature name="Console" value="io.dcloud.feature.pdr.LoggerFeatureImpl"/>
    <feature name="Device" value="io.dcloud.feature.device.DeviceFeatureImpl"/>
    <feature name="File" value="io.dcloud.js.file.FileFeatureImpl"/>
    <feature name="Proximity" value="io.dcloud.feature.sensor.ProximityFeatureImpl"/>
    <feature name="Storage" value="io.dcloud.feature.pdr.NStorageFeatureImpl"/>
    <feature name="Cache" value="io.dcloud.feature.pdr.CoreCacheFeatureImpl"/>
    <feature name="Invocation" value="io.dcloud.invocation.Invocation"/>
    <feature name="Navigator" value="io.dcloud.feature.ui.navigator.NavigatorUIFeatureImpl"/>
    <feature name="NativeUI" value="io.dcloud.feature.ui.nativeui.NativeUIFeatureImpl"/>
    <feature name="UI" value="io.dcloud.feature.ui.UIFeatureImpl"/>
    <feature name="Gallery" value="io.dcloud.js.gallery.GalleryFeatureImpl"/>
    <feature name="Downloader" value="io.dcloud.net.DownloaderFeatureImpl"/>
    <feature name="Uploader" value="io.dcloud.net.UploadFeature"/>
    <feature name="Audio" value="io.dcloud.feature.audio.AudioFeatureImpl"/>
    <feature name="Runtime" value="io.dcloud.feature.pdr.RuntimeFeatureImpl"/>
    <feature name="XMLHttpRequest" value="io.dcloud.net.XMLHttpRequestFeature"/>
    <feature name="Accelerometer" value="io.dcloud.feature.sensor.AccelerometerFeatureImpl"/>
    <feature name="Orientation" value="io.dcloud.feature.sensor.OrientationFeatureImpl"/>
    <feature name="NativeObj" value="io.dcloud.feature.nativeObj.FeatureImpl"/>
    <feature name="Geolocation" value="io.dcloud.js.geolocation.GeolocationFeatureImpl"/>
    <feature name="Zip" value="io.dcloud.feature.pdr.ZipFeature"/>
    <feature name="Barcode" value="io.dcloud.feature.barcode2.BarcodeFeatureImpl"/>
    <feature name="Camera" value="io.dcloud.js.camera.CameraFeatureImpl"/>
  </features>
  <services></services>
</properties>
'@
Set-Content -LiteralPath "$appDir\src\main\assets\data\dcloud_properties.xml" -Value $dcloudProperties -Encoding UTF8

$manifestXml = @"
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android">
    <uses-permission android:name="android.permission.INTERNET" />
    <uses-permission android:name="android.permission.ACCESS_NETWORK_STATE" />
    <uses-permission android:name="android.permission.ACCESS_WIFI_STATE" />
    <uses-permission android:name="android.permission.CAMERA" />
    <uses-permission android:name="android.permission.VIBRATE" />
    <uses-permission android:name="android.permission.FLASHLIGHT" />
    <uses-feature android:name="android.hardware.camera" android:required="false" />
    <uses-feature android:name="android.hardware.camera.autofocus" android:required="false" />
    <application
        android:name="io.dcloud.application.DCloudApplication"
        android:allowBackup="false"
        android:allowClearUserData="true"
        android:icon="@drawable/icon"
        android:label="@string/app_name"
        android:largeHeap="true"
        android:extractNativeLibs="true"
        android:hardwareAccelerated="true"
        android:supportsRtl="true"
        android:usesCleartextTraffic="true"
        android:enableOnBackInvokedCallback="false">
        <activity
            android:name="io.dcloud.PandoraEntry"
            android:configChanges="orientation|keyboardHidden|keyboard|navigation|smallestScreenSize|screenLayout|screenSize|uiMode"
            android:label="@string/app_name"
            android:launchMode="singleTask"
            android:hardwareAccelerated="true"
            android:theme="@style/TranslucentTheme"
            android:screenOrientation="user"
            android:exported="true"
            android:windowSoftInputMode="adjustResize">
            <intent-filter>
                <action android:name="android.intent.action.MAIN" />
                <category android:name="android.intent.category.LAUNCHER" />
            </intent-filter>
        </activity>
        <activity
            android:name="io.dcloud.PandoraEntryActivity"
            android:launchMode="singleTask"
            android:configChanges="orientation|keyboardHidden|screenSize|mcc|mnc|fontScale|keyboard|smallestScreenSize|screenLayout|screenSize|uiMode"
            android:hardwareAccelerated="true"
            android:screenOrientation="portrait"
            android:theme="@style/DCloudTheme"
            android:exported="false"
            android:windowSoftInputMode="adjustResize" />
        <meta-data
            android:name="dcloud_appkey"
            android:value="$AppKey" />
        <meta-data
            android:name="android.notch_support"
            android:value="true" />
        <meta-data
            android:name="notch.config"
            android:value="portrait" />
    </application>
</manifest>
"@
Set-Content -LiteralPath "$appDir\src\main\AndroidManifest.xml" -Value $manifestXml -Encoding UTF8

$stringsXml = @"
<resources>
    <string name="app_name">$AppName</string>
</resources>
"@
Set-Content -LiteralPath "$appDir\src\main\res\values\strings.xml" -Value $stringsXml -Encoding UTF8

Write-Host "[4/6] Writing Gradle build scripts and signing properties (kept outside repo) ..."
Copy-Item -LiteralPath $KeystoreFile -Destination "$WorkRoot\package.keystore" -Force
$keystoreProps = @"
storeFile=package.keystore
storePassword=$StorePassword
keyAlias=$Alias
keyPassword=$KeyPassword
"@
Set-Content -LiteralPath "$WorkRoot\keystore.properties" -Value $keystoreProps -Encoding ASCII

function ConvertTo-JavaPropPath([string]$path) {
    $p = $path.Replace('\', '\\')
    $sb = New-Object System.Text.StringBuilder
    foreach ($ch in $p.ToCharArray()) {
        $code = [int]$ch
        if ($code -gt 127) {
            [void]$sb.Append(('\u{0:x4}' -f $code))
        } else {
            [void]$sb.Append($ch)
        }
    }
    return $sb.ToString()
}
$sdkDirEscaped = ConvertTo-JavaPropPath $AndroidSdk
Set-Content -LiteralPath "$WorkRoot\local.properties" -Value "sdk.dir=$sdkDirEscaped" -Encoding ASCII

$settingsGradle = @"
rootProject.name = 'TaskFlowOffline'
include ':app'
"@
Set-Content -LiteralPath "$WorkRoot\settings.gradle" -Value $settingsGradle -Encoding UTF8

$rootBuildGradle = @'
buildscript {
    repositories {
        maven { url 'https://maven.aliyun.com/repository/google' }
        maven { url 'https://maven.aliyun.com/repository/central' }
        maven { url 'https://maven.aliyun.com/repository/public' }
        google()
        mavenCentral()
    }
    dependencies {
        classpath 'com.android.tools.build:gradle:8.12.0'
    }
}

allprojects {
    repositories {
        maven { url 'https://maven.aliyun.com/repository/google' }
        maven { url 'https://maven.aliyun.com/repository/central' }
        maven { url 'https://maven.aliyun.com/repository/public' }
        google()
        mavenCentral()
    }
}

tasks.register('clean', Delete) {
    delete rootProject.layout.buildDirectory
}
'@
Set-Content -LiteralPath "$WorkRoot\build.gradle" -Value $rootBuildGradle -Encoding UTF8

$gradleProps = @'
org.gradle.jvmargs=-Xmx4096m -Dfile.encoding=UTF-8
android.useAndroidX=true
android.enableJetifier=true
android.nonTransitiveRClass=false
'@
Set-Content -LiteralPath "$WorkRoot\gradle.properties" -Value $gradleProps -Encoding UTF8

$appBuildGradle = @"
apply plugin: 'com.android.application'

def keystoreProperties = new Properties()
def keystorePropertiesFile = rootProject.file('keystore.properties')
keystoreProperties.load(new FileInputStream(keystorePropertiesFile))

android {
    namespace '$PackageName'
    compileSdkVersion 36
    buildToolsVersion '36.0.0'

    defaultConfig {
        applicationId '$PackageName'
        minSdkVersion 21
        targetSdkVersion 33
        versionCode $VersionCode
        versionName '$VersionName'
        multiDexEnabled true
        ndk {
            abiFilters 'armeabi-v7a', 'arm64-v8a', 'x86', 'x86_64'
        }
        compileOptions {
            sourceCompatibility JavaVersion.VERSION_17
            targetCompatibility JavaVersion.VERSION_17
        }
    }

    signingConfigs {
        releaseConfig {
            storeFile rootProject.file(keystoreProperties['storeFile'])
            storePassword keystoreProperties['storePassword']
            keyAlias keystoreProperties['keyAlias']
            keyPassword keystoreProperties['keyPassword']
            v1SigningEnabled true
            v2SigningEnabled true
        }
    }

    buildTypes {
        debug {
            signingConfig signingConfigs.releaseConfig
            minifyEnabled false
            proguardFiles getDefaultProguardFile('proguard-android-optimize.txt'), 'proguard-rules.pro'
        }
        release {
            signingConfig signingConfigs.releaseConfig
            minifyEnabled false
            proguardFiles getDefaultProguardFile('proguard-android-optimize.txt'), 'proguard-rules.pro'
        }
    }

    aaptOptions {
        additionalParameters '--auto-add-overlay'
        ignoreAssetsPattern "!.svn:!.git:.*:!CVS:!thumbs.db:!picasa.ini:!*.scc:*~"
    }

    packagingOptions {
        jniLibs {
            useLegacyPackaging true
        }
        resources {
            excludes += ['META-INF/DEPENDENCIES', 'META-INF/LICENSE', 'META-INF/NOTICE', 'META-INF/LICENSE.txt', 'META-INF/NOTICE.txt']
        }
    }

    lint {
        checkReleaseBuilds false
        abortOnError false
    }
}

repositories {
    flatDir {
        dirs 'libs'
    }
}

dependencies {
    implementation fileTree(dir: 'libs', include: ['*.aar', '*.jar'])
    implementation 'androidx.appcompat:appcompat:1.1.0'
    implementation 'androidx.localbroadcastmanager:localbroadcastmanager:1.0.0'
    implementation 'androidx.core:core:1.6.0'
    implementation 'androidx.fragment:fragment:1.1.0'
    implementation 'androidx.recyclerview:recyclerview:1.1.0'
    implementation 'com.facebook.fresco:fresco:3.4.0'
    implementation 'com.facebook.fresco:middleware:3.4.0'
    implementation 'com.facebook.fresco:animated-gif:3.4.0'
    implementation 'com.facebook.fresco:webpsupport:3.4.0'
    implementation 'com.facebook.fresco:animated-webp:3.4.0'
    implementation 'com.github.bumptech.glide:glide:4.9.0'
    implementation 'com.alibaba:fastjson:1.2.83'
    implementation 'androidx.webkit:webkit:1.5.0'
    annotationProcessor 'com.github.bumptech.glide:compiler:4.9.0'
    implementation 'net.lingala.zip4j:zip4j:2.11.5'
}
"@
Set-Content -LiteralPath "$appDir\build.gradle" -Value $appBuildGradle -Encoding UTF8

if ($SkipGradleBuild) {
    Write-Host "SkipGradleBuild set; native project prepared at $WorkRoot"
    return
}

Write-Host "[5/6] Running Gradle assembleRelease ..."
$env:JAVA_HOME = $JavaHome
$env:ANDROID_HOME = $AndroidSdk
$env:ANDROID_SDK_ROOT = $AndroidSdk
$env:GRADLE_USER_HOME = $GradleUserHome
$env:PATH = "$(Join-Path $JavaHome 'bin');$(Split-Path -Parent $GradleBat);$(Join-Path $AndroidSdk 'build-tools\36.0.0');$env:PATH"

Push-Location $WorkRoot
try {
    & $GradleBat --no-daemon --console=plain assembleRelease
    if ($LASTEXITCODE -ne 0) {
        throw "Gradle assembleRelease failed with exit code $LASTEXITCODE"
    }
} finally {
    Pop-Location
}

$builtApk = Join-Path $WorkRoot "app\build\outputs\apk\release\app-release.apk"
if (-not (Test-Path -LiteralPath $builtApk)) {
    $candidate = Get-ChildItem -LiteralPath "$WorkRoot\app\build\outputs\apk" -Recurse -Filter "*.apk" -File | Select-Object -First 1
    if ($candidate) { $builtApk = $candidate.FullName } else { throw "Built APK not found under $WorkRoot\app\build\outputs\apk" }
}

Copy-Item -LiteralPath $builtApk -Destination $OutputApk -Force
Write-Host "[6/6] APK ready: $OutputApk ($((Get-Item -LiteralPath $OutputApk).Length) bytes)"
