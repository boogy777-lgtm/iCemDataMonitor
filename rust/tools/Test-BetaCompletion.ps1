#requires -Version 7.6
# Exercise validation only. The fixture never reaches Inno or a process launch.
[CmdletBinding()]
param()
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot -Parent
$Repo = Split-Path $Root -Parent
Import-Module (Join-Path $Root 'installer/WindowsPayload.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'WindowsPackagingFixture.psm1') -Force
$Temp = [IO.Directory]::CreateTempSubdirectory('icem-check-completion-').FullName
$Complete = Join-Path $PSScriptRoot 'Complete-WindowsBeta.ps1'
# Simulate checkout states without modifying the developer's repository.
function git {
    $global:LASTEXITCODE = 0
    if ($args[2] -eq 'rev-parse') { return $Revision }
    if ($args[2] -eq 'status') { return $Changes }
    throw "Unexpected git operation: $args"
}
function Assert-Rejection([string] $Reason) {
    try { & $Complete @Options -VerifyOnly | Out-Null }
    catch { if ($_.Exception.Message.Contains($Reason)) { return }; throw }
    throw "Expected validation to reject: $Reason"
}
try {
    $Fixture = New-WindowsPackagingFixture $Temp
    $Revision = 'a' * 40
    $Changes = $null
    $Zip = New-WindowsArchive -RepositoryRoot $Repo -BinaryDirectory $Fixture.bins -ExternalAddin `
        -OutputDirectory $Temp -Version 0.2.0 -Commit $Revision -Compiler 'fixture' -OrdinalProvider icu-26100
    $Options = @{ Archive = $Zip.archive; Sha256 = '0' * 64; OutputDirectory = Join-Path $Temp 'output' }
    Assert-Rejection 'SHA256 mismatch'
    $Options.Sha256 = $Zip.sha256
    $Changes = ' M rust/installer/Setup.iss'
    Assert-Rejection 'clean checkout'
    $Changes = $null
    $Revision = 'b' * 40
    Assert-Rejection 'differs from HEAD'
    $Revision = 'a' * 40
    $Result = & $Complete @Options -VerifyOnly
    if ($Result.source_commit -cne $Revision -or (Test-Path -LiteralPath $Options.OutputDirectory)) {
        throw 'Unexpected verify-only output or side effect'
    }
    [IO.File]::WriteAllText($Options.OutputDirectory, 'preserve')
    Assert-Rejection 'Output already exists'
    if ([IO.File]::ReadAllText($Options.OutputDirectory) -cne 'preserve') { throw 'Output was overwritten' }
    Write-Host 'PASS external archive verification, clean checkout, matching source and no overwrite'
} finally { Remove-Item -LiteralPath $Temp -Recurse -Force }
