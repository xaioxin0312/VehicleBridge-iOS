param(
    [string]$Jdk = 'D:\RJ\AI\AIII\lx-car\toolchain\jdk\jdk-17.0.21+9'
)
$ErrorActionPreference = 'Stop'
$workspace = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$output = Join-Path $PSScriptRoot 'out'
New-Item -ItemType Directory -Path $output -Force | Out-Null
$javac = Join-Path $Jdk 'bin\javac.exe'
$java = Join-Path $Jdk 'bin\java.exe'
$sources = @(
    (Join-Path $workspace 'app\src\main\java\com\vehiclebridge\collector\LocalTcpFrames.java'),
    (Join-Path $workspace 'app\src\main\java\com\vehiclebridge\collector\LocalHeadUnitLink.java'),
    (Join-Path $PSScriptRoot 'LocalHeadUnitLinkSocketTest.java')
)
& $javac --release 8 -encoding UTF-8 -Xlint:all -Werror -d $output @sources
if ($LASTEXITCODE -ne 0) { throw "JVM compilation failed: $LASTEXITCODE" }
& $java -ea -cp $output com.vehiclebridge.collector.LocalHeadUnitLinkSocketTest
if ($LASTEXITCODE -ne 0) { throw "JVM socket contracts failed: $LASTEXITCODE" }
