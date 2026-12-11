param(
    [string] $JdkRoot,
    [string] $JsonJar,
    [string] $ZxingJar,
    [switch] $CompileAndroid
)
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$workspaceParent = Split-Path $repoRoot -Parent
if (-not $JdkRoot) { $JdkRoot = Join-Path $workspaceParent 'lx-car\toolchain\jdk\jdk-17.0.21+9' }
if (-not $JsonJar) { $JsonJar = Join-Path $repoRoot 'phone-diagnostics\build\digital-key-checks\deps\json-20240303.jar' }
if (-not $ZxingJar) { $ZxingJar = Join-Path $PSScriptRoot 'deps\core-3.5.3.jar' }
$javacPath = Join-Path $JdkRoot 'bin\javac.exe'
$javaPath = Join-Path $JdkRoot 'bin\java.exe'
foreach ($dependency in @($javacPath, $javaPath, $JsonJar, $ZxingJar)) {
    if (-not (Test-Path -LiteralPath $dependency -PathType Leaf)) { throw "Existing dependency missing: $dependency" }
}
$buildPath = Join-Path $PSScriptRoot 'build'
$classesPath = Join-Path $buildPath 'classes'
$emptyPath = Join-Path $buildPath 'empty-sourcepath'
New-Item -ItemType Directory -Force -Path $classesPath,$emptyPath | Out-Null
$collectorPath = Join-Path $repoRoot 'app\src\main\java\com\vehiclebridge\collector'
$productionNames = @('SimpleMqttClient','PairingConfig','PairingQr','HeadUnitJson','HeadUnitCommand','HeadUnitCommandProcessor','HeadUnitSnapshot')
$productionFiles = $productionNames | ForEach-Object { Join-Path $collectorPath "$_.java" }
$testFiles = @((Join-Path $repoRoot 'tools\MqttCollectorLoopbackTest.java'),(Join-Path $PSScriptRoot 'HeadUnitPairingContractTest.java'))
$classpath = "$JsonJar;$ZxingJar"
& $javacPath --release 8 -encoding UTF-8 -Xlint:all -Werror -sourcepath $emptyPath -cp $classpath -d $classesPath @productionFiles @testFiles
if ($LASTEXITCODE -ne 0) { throw "Production contract javac failed: $LASTEXITCODE" }
& $javaPath -cp "$classesPath;$classpath" MqttCollectorLoopbackTest
if ($LASTEXITCODE -ne 0) { throw "Production MQTT loopback failed: $LASTEXITCODE" }
& $javaPath -cp "$classesPath;$classpath" HeadUnitPairingContractTest
if ($LASTEXITCODE -ne 0) { throw "Production pairing/command contract failed: $LASTEXITCODE" }
if ($CompileAndroid) {
    $androidJar = Join-Path $workspaceParent 'lx-car\sdk\platforms\android-36\android.jar'
    $androidClasses = Join-Path $buildPath 'android-classes'
    New-Item -ItemType Directory -Force -Path $androidClasses | Out-Null
    $androidFiles = @('CollectorService','MainActivity','BydVehicleSource','LocalTcpFrames','LocalHeadUnitLink') | ForEach-Object { Join-Path $collectorPath "$_.java" }
    & $javacPath --release 8 -encoding UTF-8 -sourcepath $emptyPath -cp "$androidJar;$ZxingJar" -d $androidClasses @productionFiles @androidFiles
    if ($LASTEXITCODE -ne 0) { throw "Narrow Android javac failed: $LASTEXITCODE" }
    Write-Output 'Android collector/UI narrow javac: PASS (android-36.jar; production OEM source read only)'
}
