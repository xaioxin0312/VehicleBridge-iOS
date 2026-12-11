[CmdletBinding()]
param(
    [string]$JdkHome
)

$ErrorActionPreference = 'Stop'
$moduleRoot = $PSScriptRoot
$buildRoot = Join-Path $moduleRoot 'build'
$classesRoot = Join-Path $buildRoot 'classes'
$logPath = Join-Path $buildRoot 'selftest.log'
$jarPath = Join-Path $buildRoot 'dk-auth-protocol-lab.jar'

# Use an explicit local JDK, then JAVA_HOME, then the javac already on PATH.
if ($JdkHome) {
    $jdkRoot = (Resolve-Path -LiteralPath $JdkHome).Path
} elseif ($env:JAVA_HOME) {
    $jdkRoot = (Resolve-Path -LiteralPath $env:JAVA_HOME).Path
} else {
    $javacCommand = Get-Command javac -ErrorAction SilentlyContinue
    if (-not $javacCommand) {
        throw 'JDK 17 is required. Pass -JdkHome or set JAVA_HOME to a local JDK 17 installation.'
    }
    $jdkRoot = Split-Path (Split-Path $javacCommand.Source -Parent) -Parent
}

$javaExe = Join-Path $jdkRoot 'bin\java.exe'
$javacExe = Join-Path $jdkRoot 'bin\javac.exe'
$jarExe = Join-Path $jdkRoot 'bin\jar.exe'
foreach ($executable in @($javaExe, $javacExe, $jarExe)) {
    if (-not (Test-Path -LiteralPath $executable -PathType Leaf)) {
        throw "Missing local JDK executable: $executable"
    }
}

$versionLines = @(& $javacExe -version 2>&1)
if ($LASTEXITCODE -ne 0) {
    throw 'javac version check failed'
}
$compilerVersion = ($versionLines | ForEach-Object { $_.ToString() }) -join ' '
if ($compilerVersion -notmatch '^javac 17(?:\.|$)') {
    throw "Expected JDK 17; found $compilerVersion"
}

New-Item -ItemType Directory -Force -Path $buildRoot,$classesRoot | Out-Null
Set-Content -LiteralPath $logPath -Value @(
    'VehicleBridge DK auth protocol lab - OFFLINE SELF-TEST'
    $compilerVersion
    'Compile target: Java 8 (--release 8), JCE only, no external Java dependencies'
) -Encoding utf8

function Invoke-LoggedTool {
    param([string]$Executable, [string[]]$Arguments)
    & $Executable @Arguments 2>&1 | ForEach-Object {
        $line = $_.ToString()
        Add-Content -LiteralPath $logPath -Value $line -Encoding utf8
        Write-Output $line
    }
    if ($LASTEXITCODE -ne 0) {
        throw "$([System.IO.Path]::GetFileName($Executable)) exited with $LASTEXITCODE"
    }
}

$mainRoot = Join-Path $moduleRoot 'src\main\java'
$testRoot = Join-Path $moduleRoot 'src\test\java'
$sources = @(Get-ChildItem -LiteralPath $mainRoot,$testRoot -Filter '*.java' -Recurse -File |
    Sort-Object FullName | ForEach-Object { $_.FullName })
$compileArguments = @('--release','8','-Xlint:all','-Werror','-encoding','UTF-8','-d',$classesRoot) + $sources
Invoke-LoggedTool -Executable $javacExe -Arguments $compileArguments
Invoke-LoggedTool -Executable $javaExe -Arguments @('-cp',$classesRoot,
    'com.vehiclebridge.protocol.ProtocolSelfTest',
    (Join-Path $moduleRoot 'tests\vectors\golden-frames.properties'))

# Reproducible library jar: only the three production classes, fixed timestamps,
# no generated manifest, test executable or fixtures.
$jarArguments = @('--create','--file',$jarPath,'--no-manifest','--date=2000-01-01T00:00:00Z')
foreach ($classFile in @('Aes128.class','AesCmac.class','DkAuthFrames.class')) {
    $jarArguments += @('-C',$classesRoot,('com/vehiclebridge/protocol/' + $classFile))
}
Invoke-LoggedTool -Executable $jarExe -Arguments $jarArguments
$jarHash = (Get-FileHash -LiteralPath $jarPath -Algorithm SHA256).Hash.ToLowerInvariant()
$hashLine = "Library jar SHA-256=$jarHash"
Add-Content -LiteralPath $logPath -Value $hashLine -Encoding utf8
Write-Output $hashLine
Write-Output 'Offline checks complete. Outputs are confined to protocol-lab/java/build/.'
