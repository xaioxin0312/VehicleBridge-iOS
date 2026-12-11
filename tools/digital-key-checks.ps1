param(
    [string]$JavaHome = $env:JAVA_HOME,
    [string]$AndroidSdk = $env:ANDROID_HOME,
    [string]$JsonJar = '',
    [switch]$SkipAndroidCompile
)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$checkRoot = Join-Path $root 'phone-diagnostics\build\digital-key-checks'
if (!$JavaHome) { $JavaHome = Join-Path (Split-Path $root -Parent) 'lx-car\toolchain\jdk\jdk-17.0.21+9' }
if (!$AndroidSdk) { $AndroidSdk = $env:ANDROID_SDK_ROOT }
if (!$AndroidSdk) { $AndroidSdk = Join-Path (Split-Path $root -Parent) 'lx-car\sdk' }
$javac = Join-Path $JavaHome 'bin\javac.exe'
$java = Join-Path $JavaHome 'bin\java.exe'
if (!(Test-Path -LiteralPath $javac -PathType Leaf) -or !(Test-Path -LiteralPath $java -PathType Leaf)) {
    throw 'Set -JavaHome to a local JDK 17 or newer installation.'
}
if (!$JsonJar) { $JsonJar = Join-Path $checkRoot 'deps\json-20240303.jar' }
if (!(Test-Path -LiteralPath $JsonJar -PathType Leaf)) {
    throw 'Missing offline test provider: pass -JsonJar for org.json:json:20240303. Reference URL: https://repo.maven.apache.org/maven2/org/json/json/20240303/json-20240303.jar. This script performs no download.'
}
$JsonJar = (Resolve-Path -LiteralPath $JsonJar).Path
$expectedJsonHash = '3CF6CD6892E32E2B4C1C39E0F52F5248A2F5B37646FDFBB79A66B46B618414ED'
if ((Get-FileHash -LiteralPath $JsonJar -Algorithm SHA256).Hash -ne $expectedJsonHash) { throw 'JSON JVM provider SHA-256 mismatch.' }
$androidJar = Join-Path $AndroidSdk 'platforms\android-36\android.jar'
if (!$SkipAndroidCompile -and !(Test-Path -LiteralPath $androidJar -PathType Leaf)) { throw 'Missing local Android API 36 android.jar; set -AndroidSdk.' }
$runId = (Get-Date -Format 'yyyyMMdd-HHmmss-fff') + '-' + [guid]::NewGuid().ToString('N').Substring(0, 8)
$runDir = Join-Path $checkRoot ('runs\' + $runId)
$jvmClasses = Join-Path $runDir 'jvm-classes'
$androidClasses = Join-Path $runDir 'android-classes'
New-Item -ItemType Directory -Path $jvmClasses, $androidClasses -Force | Out-Null
$transcript = Join-Path $runDir 'checks.log'
Start-Transcript -Path $transcript | Out-Null
function Invoke-Checked([string]$Name, [string]$Executable, [string[]]$Arguments) {
    Write-Host ('RUN ' + $Name)
    # Windows PowerShell wraps native stderr (including java -version and javac warnings)
    # as non-terminating errors; the native exit code remains the source of truth.
    $nativeExit = -1
    $priorPreference = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        & $Executable @Arguments 2>&1 | ForEach-Object { $_.ToString() } | Tee-Object -FilePath (Join-Path $runDir ($Name + '.log')) | ForEach-Object { Write-Host $_ }
        $nativeExit = $LASTEXITCODE
    } finally { $ErrorActionPreference = $priorPreference }
    if ($nativeExit -ne 0) { throw ($Name + ' failed with exit code ' + $nativeExit) }
}
function Java-Sources([string]$Relative) {
    @(Get-ChildItem -LiteralPath (Join-Path $root $Relative) -Filter '*.java' -Recurse -File | Sort-Object FullName | ForEach-Object { $_.FullName })
}
function Write-ArgFile([string]$Path, [string[]]$Sources) {
    $quoted = @($Sources | ForEach-Object { '"' + $_.Replace('\', '/') + '"' })
    [System.IO.File]::WriteAllLines($Path, $quoted, [System.Text.UTF8Encoding]::new($false))
}
try {
    Write-Host ('Workspace: ' + $root)
    Write-Host ('JVM org.json provider: 20240303; SHA-256 ' + $expectedJsonHash)
    Write-Host 'Android production compiles against platform org.json only; JVM provider is test-only.'
    Invoke-Checked 'jdk-version' $java @('-version')
    $coreSources = @(Java-Sources 'protocol-lab\java\src\main\java') + @(Java-Sources 'protocol-lab\dk-wire\src\main\java') + @(Java-Sources 'protocol-lab\proximity-java\src\main\java')
    $ble = Join-Path $root 'phone-diagnostics\src\main\java\com\vehiclebridge\diagnostics\ble'
    $jvmSources = $coreSources + @('ControlTransactionGuard.java', 'KeyBinding.java', 'StrictBindingJson.java', 'CounterHighWater.java', 'ProximityPreview.java' | ForEach-Object { Join-Path $ble $_ }) + @(Java-Sources 'phone-diagnostics\src\test\java') + @(Java-Sources 'protocol-lab\proximity-java\src\test\java')
    $jvmArgs = Join-Path $runDir 'jvm-sources.args'
    Write-ArgFile $jvmArgs $jvmSources
    Invoke-Checked 'jvm-compile' $javac @('-J-Duser.language=en', '-J-Duser.country=US', '--release', '8', '-encoding', 'UTF-8', '-cp', $JsonJar, '-d', $jvmClasses, ('@' + $jvmArgs))
    $classpath = $jvmClasses + [System.IO.Path]::PathSeparator + $JsonJar
    foreach ($test in @('ControlTransactionGuardTest', 'KeyBindingTest', 'CounterHighWaterTest', 'ProximityPreviewTest')) {
        Invoke-Checked $test $java @('-cp', $classpath, ('com.vehiclebridge.diagnostics.ble.' + $test))
    }
    Invoke-Checked 'ProximityPolicyTest' $java @('-cp', $classpath, 'com.vehiclebridge.proximity.ProximityPolicyTest')
    if (!$SkipAndroidCompile) {
        $androidSources = @(Java-Sources 'phone-diagnostics\src\main\java') + $coreSources
        $androidArgs = Join-Path $runDir 'android-sources.args'
        Write-ArgFile $androidArgs $androidSources
        Invoke-Checked 'android-source-compile' $javac @('-J-Duser.language=en', '-J-Duser.country=US', '-encoding', 'UTF-8', '-source', '8', '-target', '8', '-cp', $androidJar, '-d', $androidClasses, ('@' + $androidArgs))
        Write-Host ('PASS full Android Java source compilation: ' + $androidSources.Count + ' files; API 36 platform jar; no JSON test jar')
    }
    $sourceSet = @($jvmSources + $androidSources + @($PSCommandPath) | Sort-Object -Unique)
    $sourceHashes = @($sourceSet | ForEach-Object {
        (Get-FileHash -LiteralPath $_ -Algorithm SHA256).Hash + '  ' + $_.Substring($root.Length + 1)
    })
    [System.IO.File]::WriteAllLines((Join-Path $runDir 'source-sha256.txt'), $sourceHashes, [System.Text.UTF8Encoding]::new($false))
    Write-Host 'PASS digital-key offline checks (no BLE, network, credential or vehicle operation)'
    Write-Host ('Logs: ' + $runDir)
} finally {
    Stop-Transcript | Out-Null
}
