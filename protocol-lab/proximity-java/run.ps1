param(
    [string] $JdkHome = 'D:\RJ\AI\AIII\lx-car\toolchain\jdk\jdk-17.0.21+9'
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$moduleRoot = $PSScriptRoot
$buildRoot = Join-Path $moduleRoot 'build'
$mainClasses = Join-Path $buildRoot 'main-classes'
$testClasses = Join-Path $buildRoot 'test-classes'
$java = Join-Path $JdkHome 'bin\java.exe'
$javac = Join-Path $JdkHome 'bin\javac.exe'
$jar = Join-Path $JdkHome 'bin\jar.exe'
$javap = Join-Path $JdkHome 'bin\javap.exe'
foreach ($tool in @($java, $javac, $jar, $javap)) {
    if (-not (Test-Path -LiteralPath $tool -PathType Leaf)) {
        throw "Missing JDK tool: $tool"
    }
}
if (Test-Path -LiteralPath $buildRoot) {
    $resolvedBuild = (Resolve-Path -LiteralPath $buildRoot).Path
    $expectedBuild = Join-Path $PSScriptRoot 'build'
    if ($resolvedBuild -ne $expectedBuild -or (Split-Path -Parent $resolvedBuild) -ne $moduleRoot) {
        throw "Unexpected build path: $resolvedBuild"
    }
    $buildItem = Get-Item -LiteralPath $resolvedBuild -Force
    if (-not $buildItem.PSIsContainer -or ($buildItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
        throw "Expected an ordinary module-local build directory: $resolvedBuild"
    }
    # Delete only the verified module-local output directory, never source paths.
    Remove-Item -LiteralPath $resolvedBuild -Recurse -Force
}
New-Item -ItemType Directory -Force -Path $buildRoot, $mainClasses, $testClasses | Out-Null
$mainSource = Join-Path $moduleRoot 'src\main\java\com\vehiclebridge\proximity\ProximityPolicy.java'
$testSource = Join-Path $moduleRoot 'src\test\java\com\vehiclebridge\proximity\ProximityPolicyTest.java'
$logPath = Join-Path $buildRoot 'selftest.log'
$jarPath = Join-Path $buildRoot 'proximity-policy-java8.jar'
& $java --version | Set-Content -LiteralPath (Join-Path $buildRoot 'toolchain.log') -Encoding utf8
if ($LASTEXITCODE -ne 0) { throw 'java version probe failed' }
& $javac --release 8 -Xlint:all -Werror -encoding UTF-8 -d $mainClasses $mainSource
if ($LASTEXITCODE -ne 0) { throw 'Java 8 main compilation failed' }
& $javac --release 8 -Xlint:all -Werror -encoding UTF-8 -cp $mainClasses -d $testClasses $testSource
if ($LASTEXITCODE -ne 0) { throw 'Java 8 test compilation failed' }
& $java -cp "$mainClasses;$testClasses" com.vehiclebridge.proximity.ProximityPolicyTest 2>&1 | Tee-Object -FilePath $logPath
if ($LASTEXITCODE -ne 0) { throw 'Offline policy tests failed' }
$report = Get-Content -LiteralPath $logPath
if ($report[-1] -notmatch '^PASS tests=\d+ assertions=\d+$') {
    throw 'Self-test summary is missing'
}
& $jar --create --file $jarPath --date=2021-01-01T00:00:00Z -C $mainClasses com/vehiclebridge/proximity
if ($LASTEXITCODE -ne 0) { throw 'Library JAR packaging failed' }
& $jar --list --file $jarPath | Set-Content -LiteralPath (Join-Path $buildRoot 'jar-entries.txt') -Encoding utf8
if ($LASTEXITCODE -ne 0) { throw 'Library JAR inspection failed' }
& $javap -verbose -classpath $mainClasses com.vehiclebridge.proximity.ProximityPolicy | Set-Content -LiteralPath (Join-Path $buildRoot 'bytecode.txt') -Encoding utf8
if ($LASTEXITCODE -ne 0) { throw 'Java 8 bytecode inspection failed' }
$bytecode = Get-Content -LiteralPath (Join-Path $buildRoot 'bytecode.txt')
if (-not ($bytecode -match 'major version: 52')) { throw 'Expected Java 8 class major version 52' }
$hashInputs = @($mainSource, $testSource, (Join-Path $moduleRoot 'run.ps1'), (Join-Path $moduleRoot 'README.md'), $jarPath)
$hashInputs | ForEach-Object {
    $digest = Get-FileHash -LiteralPath $_ -Algorithm SHA256
    '{0}  {1}' -f $digest.Hash.ToLowerInvariant(), $digest.Path.Substring($moduleRoot.Length + 1).Replace('\', '/')
} | Set-Content -LiteralPath (Join-Path $buildRoot 'SHA256SUMS.txt') -Encoding utf8
Write-Output "Evidence: $buildRoot"
