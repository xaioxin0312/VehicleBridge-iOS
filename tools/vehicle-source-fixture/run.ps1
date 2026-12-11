param(
    [string] $JdkRoot,
    [string] $JsonJar
)
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
$workspaceParent = Split-Path $repoRoot -Parent
if (-not $JdkRoot) { $JdkRoot = Join-Path $workspaceParent 'lx-car\toolchain\jdk\jdk-17.0.21+9' }
if (-not $JsonJar) { $JsonJar = Join-Path $repoRoot 'phone-diagnostics\build\digital-key-checks\deps\json-20240303.jar' }
$javacPath = Join-Path $JdkRoot 'bin\javac.exe'
$javaPath = Join-Path $JdkRoot 'bin\java.exe'
foreach ($dependency in @($javacPath, $javaPath, $JsonJar)) {
    if (-not (Test-Path -LiteralPath $dependency -PathType Leaf)) { throw "Existing dependency missing: $dependency" }
}
$buildPath = Join-Path $PSScriptRoot 'build'
$classesPath = Join-Path $buildPath 'classes'
$sdkClassesPath = Join-Path $buildPath 'sdk-classes'
$emptySourcePath = Join-Path $buildPath 'empty-sourcepath'
New-Item -ItemType Directory -Force -Path $classesPath, $sdkClassesPath, $emptySourcePath | Out-Null
$productionPath = Join-Path $repoRoot 'app\src\main\java\com\vehiclebridge\collector\BydVehicleSource.java'
$testPath = Join-Path $repoRoot 'tools\BydVehicleSourceContractTest.java'
$annotationPath = Join-Path $PSScriptRoot 'android\annotation\SuppressLint.java'
$contextPath = Join-Path $PSScriptRoot 'android\content\Context.java'
$sdkFixturePath = Join-Path $PSScriptRoot 'sdk\android\hardware\bydauto\BYDAutoFeatureIds.java'
& $javacPath --release 8 -encoding UTF-8 -Xlint:all -Werror -sourcepath $emptySourcePath -cp $JsonJar -d $classesPath $annotationPath $contextPath $productionPath $testPath
if ($LASTEXITCODE -ne 0) { throw "Production adapter fixture javac failed: $LASTEXITCODE" }
& $javacPath --release 8 -encoding UTF-8 -Xlint:all -Werror -d $sdkClassesPath $sdkFixturePath
if ($LASTEXITCODE -ne 0) { throw "OEM SDK fixture javac failed: $LASTEXITCODE" }
& $javaPath -cp "$classesPath;$JsonJar" BydVehicleSourceContractTest no-sdk
if ($LASTEXITCODE -ne 0) { throw "Absent OEM SDK contract failed: $LASTEXITCODE" }
& $javaPath -cp "$classesPath;$JsonJar;$sdkClassesPath" BydVehicleSourceContractTest with-sdk
if ($LASTEXITCODE -ne 0) { throw "Runtime OEM SDK contract failed: $LASTEXITCODE" }
