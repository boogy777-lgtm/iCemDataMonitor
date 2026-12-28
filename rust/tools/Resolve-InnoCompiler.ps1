#requires -Version 7.4
[CmdletBinding()]
param([string] $CompilerPath)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not $IsWindows) { throw 'Inno Setup requires Windows.' }

$version = '6.7.4'
$sha256 = 'a549929319f9120716677c685535ca4671e4b937b5fdc87e2585f32d8eb30e8c'
$uri = "https://github.com/jrsoftware/issrc/releases/download/is-$($version.Replace('.', '_'))/innosetup-$version.exe"

# Probe the actual compiler engine and preprocessor without creating an installer.
function Test-InnoCompiler([string] $Path) {
    if ((Split-Path -Leaf $Path) -ine 'ISCC.exe' -or
        -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    $PSNativeCommandUseErrorActionPreference = $false
    @"
#if Ver != EncodeVer($($version.Replace('.', ', ')))
#error Unexpected compiler version
#endif
[Setup]
AppName=iCem compiler probe
AppVersion=1
DefaultDirName={autopf}\iCem
"@ | & $Path /Q /O- - *> $null
    return $LASTEXITCODE -eq 0
}

if ($CompilerPath) {
    $path = (Get-Item -LiteralPath $CompilerPath).FullName
    if (-not (Test-InnoCompiler $path)) { throw "Expected Inno Setup $version with ISPP at $path." }
    return $path
}

foreach ($root in @(
    [Environment]::GetFolderPath('ProgramFilesX86')
    (Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Programs')
)) {
    $path = Join-Path $root 'Inno Setup 6\ISCC.exe'
    if (Test-InnoCompiler $path) { return $path }
}

if (-not $env:RUNNER_TEMP) {
    throw "Install Inno Setup $version or pass -CompilerPath pointing to its ISCC.exe."
}

# GitHub Actions cleans RUNNER_TEMP after the job. Never overwrite another installation.
$work = New-Item -ItemType Directory -Path (Join-Path $env:RUNNER_TEMP "inno-$([guid]::NewGuid())")
$setup = Join-Path $work.FullName 'setup.exe'
$target = Join-Path $work.FullName 'compiler'
try {
    Invoke-WebRequest -Uri $uri -OutFile $setup -TimeoutSec 120 -MaximumRetryCount 2
    if ((Get-FileHash -LiteralPath $setup -Algorithm SHA256).Hash -ine $sha256) {
        throw "SHA-256 mismatch for $uri."
    }
    $options = @('/CURRENTUSER', '/PORTABLE=1', '/SP-', '/VERYSILENT', '/SUPPRESSMSGBOXES',
        '/NORESTART', '/NOICONS', ('/DIR="{0}"' -f $target))
    $process = Start-Process -FilePath $setup -ArgumentList $options -Wait -PassThru
    if ($process.ExitCode -ne 0) { throw "Inno Setup installation failed with exit code $($process.ExitCode)." }
}
finally {
    Remove-Item -LiteralPath $setup -ErrorAction SilentlyContinue
}
$path = Join-Path $target 'ISCC.exe'
if (-not (Test-InnoCompiler $path)) { throw "Inno Setup $version failed the compiler probe at $path." }
return $path
