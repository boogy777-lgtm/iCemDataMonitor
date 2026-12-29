#requires -Version 7.6
# Obtain the expected SHA-256 from the trusted build, separately from the input ZIP.
[CmdletBinding(DefaultParameterSetName = 'Local')]
param(
    [Parameter(Mandatory)] [string] $Archive,
    [Parameter(Mandatory)] [ValidatePattern('\A[0-9a-fA-F]{64}\z')] [string] $Sha256,
    [Parameter(ParameterSetName = 'Local')] [string] $AddinDirectory,
    [Parameter(Mandatory, ParameterSetName = 'Release')] [string] $AddinReleaseDirectory,
    [Parameter(Mandatory, ParameterSetName = 'Release')] [string] $AddinTag,
    [Parameter(Mandatory, ParameterSetName = 'Release')] [string] $AddinLockSha256,
    [string] $CompilerPath,
    [string] $OutputDirectory,
    [switch] $VerifyOnly
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot -Parent
$RepositoryRoot = Split-Path $Root -Parent
$Work = [IO.Directory]::CreateTempSubdirectory('icem-completion-').FullName
$Stage = $null
try {
    # Verify and extract from the same open handle. Never run scripts from the ZIP.
    $Extracted = Join-Path $Work 'external'
    $Stream = [IO.File]::OpenRead((Resolve-Path -LiteralPath $Archive).Path)
    try {
        if ((Get-FileHash -InputStream $Stream -Algorithm SHA256).Hash -ine $Sha256) {
            throw 'External archive SHA256 mismatch'
        }
        $Stream.Position = 0
        [IO.Compression.ZipFile]::ExtractToDirectory($Stream, $Extracted)
    } finally { $Stream.Dispose() }

    $Commit = & git -C $RepositoryRoot rev-parse --verify HEAD
    if ($LASTEXITCODE -ne 0 -or $Commit -cnotmatch '\A[0-9a-f]{40}\z') { throw 'A Git checkout is required' }
    $Dirty = & git -C $RepositoryRoot status --porcelain --untracked-files=normal
    if ($LASTEXITCODE -ne 0 -or $Dirty) { throw 'Completion requires a clean checkout' }
    Import-Module (Join-Path $Root 'installer/WindowsPayload.psm1') -Force
    Import-Module (Join-Path $Root 'installer/WindowsInstaller.psm1') -Force
    $Manifest = Test-WindowsPayload $Extracted -ExternalAddin -RepositoryRoot $RepositoryRoot
    if ($Manifest.source_commit -cne $Commit) { throw 'External archive source commit differs from HEAD' }
    $Plan = Read-WindowsPayloadPlan $RepositoryRoot
    if (($Manifest.binaries | ConvertTo-Json -Compress) -cne ($Plan.binaries | ConvertTo-Json -Compress) -or
        $Manifest.profile -cne 'release' -or $Manifest.crt -cne 'static' -or
        $Manifest.ordinal_identity_provider -cnotin @('icu-19045', 'icu-26100')) {
        throw 'Unexpected release binary inventory or profile'
    }
    $Version = $Manifest.artifact_version
    Assert-WindowsMsiVersion $Version
    if (-not $OutputDirectory) { $OutputDirectory = "dist/rust/integrated-$Version" }
    $Target = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($OutputDirectory, $RepositoryRoot))
    if (Test-Path -LiteralPath $Target) { throw "Output already exists: $Target" }
    $ReleasePin = $null
    if ($PSCmdlet.ParameterSetName -eq 'Release') {
        $AddinDirectory = Join-Path $Work 'component'
        $ReleasePin = & (Join-Path $PSScriptRoot 'Expand-AddinRelease.ps1') -Directory $AddinReleaseDirectory `
            -Tag $AddinTag -LockSha256 $AddinLockSha256 -Destination $AddinDirectory
    }
    if ($VerifyOnly) { return $Manifest }

    if (-not $IsWindows -or -not [Environment]::Is64BitOperatingSystem) { throw 'Complete the installer on Windows x64' }
    if ($AddinDirectory) {
        $AddinDirectory = (Resolve-Path -LiteralPath $AddinDirectory).Path
    } else {
        $AddinDirectory = Join-Path $Work 'addin'
        & (Join-Path $RepositoryRoot 'shared/icem-addin/tools/Build-LegacyAddin.ps1') -OutputDirectory $AddinDirectory
    }
    # Reuse only the verified PE files. The checkout supplies catalogs, scripts and the AddIn contract.
    $Parent = Split-Path $Target -Parent
    $Stage = (New-Item -ItemType Directory -Path (Join-Path $Parent ('.integrating-' + [guid]::NewGuid().ToString('N')))).FullName
    $Params = @{
        RepositoryRoot = $RepositoryRoot; BinaryDirectory = $Extracted; AddinDirectory = $AddinDirectory
        OutputDirectory = $Stage; Version = $Version; Commit = $Commit
        Compiler = $Manifest.compiler; OrdinalProvider = $Manifest.ordinal_identity_provider
    }
    $Full = New-WindowsArchive @Params -ReleasePin $ReleasePin
    $Setup = & (Join-Path $PSScriptRoot 'Build-WindowsInno.ps1') -Archive $Full.archive -OutputDirectory $Stage -CompilerPath $CompilerPath -ReleasePin $ReleasePin
    & (Join-Path $PSScriptRoot 'Test-WindowsRelease.ps1') -Archive $Full.archive
    [IO.Directory]::Move($Stage, $Target)
    $Stage = $null
    [pscustomobject]@{
        setup = Join-Path $Target (Split-Path $Setup.setup -Leaf)
        sha256 = $Setup.sha256; source_commit = $Commit; ordinal_identity_provider = $Manifest.ordinal_identity_provider
    }
} finally {
    if ($Stage) { Remove-Item -LiteralPath $Stage -Recurse -Force }
    Remove-Item -LiteralPath $Work -Recurse -Force
}
