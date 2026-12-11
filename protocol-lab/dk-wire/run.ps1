[CmdletBinding()]
param([Parameter(Mandatory = $true)][string]$JdkHome)
$ErrorActionPreference = 'Stop'
$moduleRoot = $PSScriptRoot
$authMain = Join-Path $moduleRoot '..\java\src\main\java'
$buildRoot = Join-Path $moduleRoot 'build'
$classesRoot = Join-Path $buildRoot 'classes'
$jdkRoot = (Resolve-Path -LiteralPath $JdkHome).Path
$javacExe = Join-Path $jdkRoot 'bin\javac.exe'
$javaExe = Join-Path $jdkRoot 'bin\java.exe'
foreach ($executable in @($javacExe, $javaExe)) {
    if (-not (Test-Path -LiteralPath $executable -PathType Leaf)) { throw "Missing JDK executable: $executable" }
}
New-Item -ItemType Directory -Force -Path $classesRoot | Out-Null
$sourceRoots = @($authMain, (Join-Path $moduleRoot 'src\main\java'), (Join-Path $moduleRoot 'src\test\java'))
$sources = @(Get-ChildItem -LiteralPath $sourceRoots -Recurse -File -Filter '*.java' |
    Sort-Object FullName | ForEach-Object { $_.FullName })
& $javacExe --release 8 -Xlint:all -Werror -encoding UTF-8 -d $classesRoot @sources
if ($LASTEXITCODE -ne 0) { throw 'DK wire compilation failed' }
$lines = @(& $javaExe -cp $classesRoot com.vehiclebridge.protocol.WireSelfTest (Join-Path $moduleRoot 'tests\wire-vectors.properties'))
if ($LASTEXITCODE -ne 0) { throw 'DK wire offline tests failed' }
$lines | Set-Content -LiteralPath (Join-Path $buildRoot 'selftest.log') -Encoding utf8
$lines | Write-Output
