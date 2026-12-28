#requires -Version 7.4
# TEST ONLY. Compiles native fixtures; does not run MSI or touch registry.
[CmdletBinding()]
param([Parameter(Mandatory)][string] $OutputDirectory)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$output = [IO.Path]::GetFullPath($OutputDirectory)
if (Test-Path -LiteralPath $output) { throw 'Probe build output must not already exist.' }
$badChars = [char[]]@('%', '!', [char]13, [char]10)
if ($output.IndexOfAny($badChars) -ge 0 -or $output -cmatch '[^\x20-\x7e]') { throw 'Unsupported command interpreter character in output path.' }
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
$vs = & $vswhere -latest -version '[17.0,18.0)' -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if ($LASTEXITCODE -ne 0 -or @($vs).Count -ne 1 -or -not $vs) { throw 'A VS2022 C++ toolchain is required.' }
$vcvars = Join-Path $vs 'VC/Auxiliary/Build/vcvarsall.bat'
$source = Join-Path $PSScriptRoot 'BoundaryProbe.cpp'
$testSource = Join-Path $PSScriptRoot 'BoundaryProbeSelfTest.cpp'
$rawTestSource = Join-Path $PSScriptRoot 'RawRegistrySnapshotTests.cpp'
$rawHeader = Join-Path $PSScriptRoot '../RawRegistrySnapshot.h'
$descriptorTestSource = Join-Path $PSScriptRoot 'BoundedSecurityDescriptorTests.cpp'
$descriptorHeader = Join-Path $PSScriptRoot '../BoundedSecurityDescriptor.h'
$snapshotSource = Join-Path $PSScriptRoot '../OpcRepairSnapshot.cpp'
$snapshotHeader = Join-Path $PSScriptRoot '../OpcRepairSnapshot.h'
$snapshotTestSource = Join-Path $PSScriptRoot 'OpcRepairSnapshotTests.cpp'
$snapshotInventoryTest = Join-Path $PSScriptRoot 'Test-RepairSnapshotInventory.ps1'
$candidateSource = Join-Path $PSScriptRoot 'TestOnlyRepairSnapshot.cpp'
$planTestSource = Join-Path $PSScriptRoot 'TestOnlyDescriptorPlanTests.cpp'
foreach ($path in @($planTestSource, $vcvars, $source, $testSource, $rawTestSource, $rawHeader, $descriptorTestSource, $descriptorHeader, $snapshotSource, $snapshotHeader, $snapshotTestSource, $snapshotInventoryTest, $candidateSource)) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf) -or $path.IndexOfAny($badChars) -ge 0 -or $path -cmatch '[^\x20-\x7e]') { throw 'Missing or unsupported probe build input.' }
}
[IO.Directory]::CreateDirectory($output) | Out-Null
$command = Join-Path $output 'build.cmd'
$dll = Join-Path $output 'BoundaryProbe.dll'
$obj = Join-Path $output 'BoundaryProbe.obj'
$test = Join-Path $output 'BoundaryProbeSelfTest.exe'
$testObj = Join-Path $output 'BoundaryProbeSelfTest.obj'
$rawTest = Join-Path $output 'RawRegistrySnapshotTests.exe'
$rawTestObj = Join-Path $output 'RawRegistrySnapshotTests.obj'
$descriptorTest = Join-Path $output 'BoundedSecurityDescriptorTests.exe'
$descriptorTestObj = Join-Path $output 'BoundedSecurityDescriptorTests.obj'
$snapshotObj = Join-Path $output 'OpcRepairSnapshot.obj'
$snapshotTest = Join-Path $output 'OpcRepairSnapshotTests.exe'
$snapshotTestObj = Join-Path $output 'OpcRepairSnapshotTests.obj'
$candidateDll = Join-Path $output 'TestOnlyRepairSnapshot.dll'
$candidateObj = Join-Path $output 'TestOnlyRepairSnapshot.obj'
$planTest = Join-Path $output 'TestOnlyDescriptorPlanTests.exe'
$planObj = Join-Path $output 'TestOnlyDescriptorPlanTests.obj'
$candidateExports = Join-Path $output 'TestOnlyRepairSnapshot.exports.txt'
$content = @"
@echo off
call "$vcvars" amd64 >nul
if errorlevel 1 exit /b 1
cl.exe /nologo /EHsc /O2 /W4 /WX /LD /DUNICODE /D_UNICODE /Fo:"$obj" /Fe:"$dll" "$source" /link /INCREMENTAL:NO advapi32.lib msi.lib
if errorlevel 1 exit /b 1
cl.exe /nologo /EHsc /O2 /W4 /WX /DUNICODE /D_UNICODE /Fo:"$testObj" /Fe:"$test" "$testSource" /link /INCREMENTAL:NO advapi32.lib msi.lib
if errorlevel 1 exit /b 1
"$test"
if errorlevel 1 exit /b 1
cl.exe /nologo /EHsc /O2 /W4 /WX /Fo:"$rawTestObj" /Fe:"$rawTest" "$rawTestSource" /link /INCREMENTAL:NO
if errorlevel 1 exit /b 1
"$rawTest"
if errorlevel 1 exit /b 1
cl.exe /nologo /EHsc /O2 /W4 /WX /Fo:"$descriptorTestObj" /Fe:"$descriptorTest" "$descriptorTestSource" /link /INCREMENTAL:NO advapi32.lib
if errorlevel 1 exit /b 1
"$descriptorTest"
if errorlevel 1 exit /b 1
cl.exe /nologo /EHsc /O2 /W4 /WX /DUNICODE /D_UNICODE /c /Fo:"$snapshotObj" "$snapshotSource"
if errorlevel 1 exit /b 1
cl.exe /nologo /EHsc /O2 /W4 /WX /Fo:"$planObj" /Fe:"$planTest" "$planTestSource" /link /INCREMENTAL:NO
if errorlevel 1 exit /b 1
"$planTest"
if errorlevel 1 exit /b 1
cl.exe /nologo /EHsc /O2 /W4 /WX /DUNICODE /D_UNICODE /c /Fo:"$candidateObj" "$candidateSource"
if errorlevel 1 exit /b 1
link.exe /nologo /DLL /INCREMENTAL:NO /OUT:"$candidateDll" "$candidateObj" "$snapshotObj" advapi32.lib msi.lib
if errorlevel 1 exit /b 1
dumpbin.exe /nologo /exports "$candidateDll" > "$candidateExports"
if errorlevel 1 exit /b 1
cl.exe /nologo /EHsc /O2 /W4 /WX /DUNICODE /D_UNICODE /Fo:"$snapshotTestObj" /Fe:"$snapshotTest" "$snapshotTestSource" /link /INCREMENTAL:NO advapi32.lib
if errorlevel 1 exit /b 1
"$snapshotTest"
exit /b %errorlevel%
"@
[IO.File]::WriteAllText($command, $content, [Text.Encoding]::ASCII)
& $env:ComSpec /d /c $command
if ($LASTEXITCODE -ne 0) { throw 'Release fixture compilation or process-local API test failed.' }
$exports = [IO.File]::ReadAllText($candidateExports)
foreach ($name in @('TestOnlyRepairSnapshot', 'TestOnlyTamperSnapshot')) {
    if ($exports -notmatch "(?m)^\s*\d+\s+[0-9A-F]+\s+[0-9A-F]+\s+$name\s*\r?$") { throw "Missing native test-only MSI export: $name" }
}
& $snapshotInventoryTest -Executable $snapshotTest
foreach ($file in @($dll, $candidateDll, $snapshotTest)) {
    if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { throw 'Missing compiled test fixture.' }
    $hash = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant()
    [IO.File]::WriteAllText("$file.sha256", "$hash  $([IO.Path]::GetFileName($file))`n", [Text.Encoding]::ASCII)
    Write-Output "TEST ONLY fixture: $file SHA256 $hash"
}
