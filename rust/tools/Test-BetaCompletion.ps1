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
    # A separate producer revision with independent inputs. This is a test-only DLL.
    Import-Module (Join-Path $Repo 'shared/icem-addin/tools/LegacyAddin.psm1') -Force
    $Producer = 'b' * 40
    $Release = Join-Path $Temp 'release'
    $null = New-Item -ItemType Directory -Path $Release
    $ManifestPath = Join-Path $Fixture.addin 'addin-manifest.json'
    $Bundle = Get-Content -Raw -LiteralPath $ManifestPath | ConvertFrom-Json
    $Bundle.source_commit = $Producer
    $Bundle.sdk_references = @(Get-LegacyAddinSdkReferences $Repo | ForEach-Object {
        [pscustomobject]@{ name = $_.name; sha256 = '0' * 64 }
    })
    [IO.File]::WriteAllText($ManifestPath, ($Bundle | ConvertTo-Json -Depth 8))
    $Component = Join-Path $Release 'AddIn-win-x64.zip'
    [IO.Compression.ZipFile]::CreateFromDirectory($Fixture.addin, $Component)
    $Pin = [ordered]@{
        schema_version = 1; repository = 'boogy777-lgtm/iCemDataMonitor-AddIn'
        asset = 'AddIn-win-x64.zip'; tag = 'addin-v1.0.0'; mmf_layout = 5
        sha256 = (Get-FileHash $Component).Hash.ToLowerInvariant()
        source_commit = $Producer; dll_bytes = $Bundle.bytes; dll_sha256 = $Bundle.sha256
        manifest_sha256 = (Get-FileHash $ManifestPath).Hash.ToLowerInvariant()
    }
    function Write-TestPin {
        $Lock = Join-Path $Release 'addin.lock.json'
        [IO.File]::WriteAllText($Lock, ($Pin | ConvertTo-Json))
        $Options.AddinLockSha256 = (Get-FileHash $Lock).Hash.ToLowerInvariant()
    }
    $Options.AddinReleaseDirectory = $Release
    $Options.AddinTag = $Pin.tag
    Write-TestPin
    $null = & $Complete @Options -VerifyOnly
    $Verified = Join-Path $Temp 'verified'
    $VerifiedPin = & (Join-Path $PSScriptRoot 'Expand-AddinRelease.ps1') -Directory $Release `
        -Tag $Pin.tag -LockSha256 $Options.AddinLockSha256 -Destination $Verified
    $Integrated = New-WindowsArchive -RepositoryRoot $Repo -BinaryDirectory $Fixture.bins -AddinDirectory $Verified `
        -OutputDirectory (Join-Path $Temp 'integrated') -Version 0.2.0 -Commit $Revision -Compiler 'fixture' `
        -OrdinalProvider icu-26100 -ReleasePin $VerifiedPin
    if (!(Test-Path -LiteralPath $Integrated.archive)) { throw 'Verified package missing' }
    $Options.AddinLockSha256 = '0' * 64
    Assert-Rejection 'lock SHA256'
    foreach ($Case in @(
        @('repository', 'other/repository', 'release contract'),
        @('tag', 'addin-v2.0.0', 'release contract'),
        @('mmf_layout', 6, 'release contract'),
        @('sha256', ('0' * 64), 'ZIP SHA256'),
        @('source_commit', $Revision, 'provenance differs'),
        @('manifest_sha256', ('0' * 64), 'manifest differs'),
        @('dll_sha256', ('0' * 64), 'provenance differs')
    )) {
        $Key = $Case[0]
        $Saved = $Pin[$Key]
        $Pin[$Key] = $Case[1]
        Write-TestPin
        Assert-Rejection $Case[2]
        $Pin[$Key] = $Saved
    }
    $Extra = [IO.Compression.ZipFile]::Open($Component, [IO.Compression.ZipArchiveMode]::Update)
    try { $null = $Extra.CreateEntry('vendor-sdk.dll') } finally { $Extra.Dispose() }
    $Pin.sha256 = (Get-FileHash $Component).Hash.ToLowerInvariant()
    Write-TestPin
    Assert-Rejection 'ZIP inventory'
    Write-Host 'PASS independent producer, release pin, MMF and ZIP contract'
    [IO.File]::WriteAllText($Options.OutputDirectory, 'preserve')
    Assert-Rejection 'Output already exists'
    if ([IO.File]::ReadAllText($Options.OutputDirectory) -cne 'preserve') { throw 'Output was overwritten' }
    Write-Host 'PASS external archive verification, clean checkout, matching source and no overwrite'
} finally { Remove-Item -LiteralPath $Temp -Recurse -Force }
