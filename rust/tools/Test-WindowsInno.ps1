#requires -Version 7.4
# Compile and exercise real Inno installers with synthetic, non-release payloads only.
[CmdletBinding()]
param([string] $CompilerPath, [switch] $AllowMachineChanges)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
if (-not $IsWindows -or -not [Environment]::Is64BitProcess -or
    ($env:GITHUB_ACTIONS -ne 'true' -and -not $AllowMachineChanges)) {
    throw 'Use a disposable x64 Windows runner or pass -AllowMachineChanges on a disposable Windows VM.'
}
$Root = Split-Path $PSScriptRoot -Parent
Import-Module (Join-Path $Root 'installer/WindowsPayload.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'WindowsPackagingFixture.psm1') -Force
$Iscc = & (Join-Path $PSScriptRoot 'Resolve-InnoCompiler.ps1') -CompilerPath $CompilerPath
$Id = [guid]::NewGuid().ToString('N')
$Work = Join-Path ([IO.Path]::GetTempPath()) "icem-inno-$Id"
$Output = Join-Path $Work 'out'
$Logs = Join-Path $Root 'artifacts/inno'
$App = Join-Path $Work "installed $([char]0x0442) files"
$Icem = Join-Path $Work 'iCem target'
$Modules = Join-Path $Icem 'Bin/Modules'
$AddinName = 'Burservis.iCem.DataMonitor.dll'
$Addin = Join-Path $Modules $AddinName
$Foreign = Join-Path $Modules 'unrelated.dll'
$Config = Join-Path $App 'StationData/config.ini'
$LegacyNetworkFile = Join-Path $App 'station-network.ini'
$Uninstall = Join-Path $App 'unins000.exe'
$Registration = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\iCemTest.$($Id)_is1"

function New-TestInstaller([string] $Version) {
    $Archive = New-WindowsArchive -RepositoryRoot $Fixture.repo -BinaryDirectory $Fixture.bins `
        -AddinDirectory $Fixture.addin -OutputDirectory $Output -Version $Version -Commit ('1' * 40) `
        -Compiler 'synthetic Inno fixture' -OrdinalProvider 'icu-19045'
    $Payload = Join-Path $Work $Version
    [IO.Compression.ZipFile]::ExtractToDirectory($Archive.archive, $Payload)
    $Manifest = Test-WindowsPayload $Payload
    $Build = & (Join-Path $PSScriptRoot 'Build-WindowsInno.ps1') -Archive $Archive.archive `
        -OutputDirectory $Output -CompilerPath $Iscc -FixtureRoot $Fixture.repo -FixtureId $Id
    $Hash = (Get-FileHash -LiteralPath $Build.setup -Algorithm SHA256).Hash
    if ([version](Get-Item -LiteralPath $Build.setup).VersionInfo.FileVersion -ne [version]"$Version.0") {
        throw 'Incorrect Inno Setup version resource'
    }
    if ($Build.version -cne $Version -or $Build.sha256 -ine $Hash -or
        [IO.File]::ReadAllText($Build.checksum).Trim() -ine "$Hash  $([IO.Path]::GetFileName($Build.setup))") {
        throw "Unexpected setup version or checksum for $Version"
    }
    return [pscustomobject]@{
        setup = $Build.setup
        manifest = $Manifest
        manifestHash = (Get-FileHash -LiteralPath (Join-Path $Payload 'release-manifest.json')).Hash
    }
}

function Invoke-Inno([string] $Exe, [string] $Label, [string[]] $Options = @(), [string] $Reject) {
    $Log = Join-Path $Logs "$Id-$Label.log"
    $Arguments = @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/SP-', ('/LOG="{0}"' -f $Log)) + $Options
    # Inno's uninstaller runs a second phase from a temporary copy. Wait for the process tree.
    Write-Host "Testing Inno $Label"
    $Process = Start-Process -FilePath $Exe -ArgumentList $Arguments -Wait -PassThru
    if (-not (Test-Path -LiteralPath $Log -PathType Leaf)) { throw "Missing Inno log $Log" }
    if ($Reject) {
        if ($Process.ExitCode -eq 0 -or -not (Select-String -LiteralPath $Log -SimpleMatch $Reject -Quiet)) {
            throw "Expected rejection '$Reject' in $Log, exit $($Process.ExitCode)"
        }
    } elseif ($Process.ExitCode -ne 0) { throw "Inno exit $($Process.ExitCode), see $Log" }
}

function Assert-Unchanged([string] $Path, [string] $Text) {
    if ([IO.File]::ReadAllText($Path) -cne $Text) { throw "Unexpected change to $Path" }
}

function Assert-NoInstallation {
    if ((Test-Path -LiteralPath $Registration) -or (Test-Path -LiteralPath $App)) {
        throw 'Rejected setup created an installation or registration'
    }
    Assert-Unchanged $Foreign 'other module'
}

function Assert-Installed($Expected, [switch] $WithLegacyFile) {
    $Entry = Get-ItemProperty -LiteralPath $Registration
    if ($Entry.DisplayVersion -cne $Expected.manifest.artifact_version -or
        -not (Test-Path -LiteralPath $Uninstall -PathType Leaf)) { throw 'Incorrect Inno registration' }
    $ManifestPath = Join-Path $App 'release-manifest.json'
    if ((Get-FileHash -LiteralPath $ManifestPath).Hash -ine $Expected.manifestHash) {
        throw 'Installed release manifest differs from the original archive'
    }
    foreach ($File in $Expected.manifest.files) {
        $Path = if ($File.path -ceq "addin/$AddinName") { $Addin } else { Join-Path $App $File.path }
        if ((Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash -ine $File.sha256) {
            throw "Installed file differs from the original archive at $Path"
        }
    }
    if (Test-Path -LiteralPath (Join-Path $App "addin/$AddinName")) { throw 'Duplicate AddIn under application directory' }
    if ($WithLegacyFile) {
        Assert-Unchanged $LegacyNetworkFile 'unmanaged settings'
    } elseif (Test-Path -LiteralPath $LegacyNetworkFile) {
        throw 'Setup created an obsolete network settings file'
    }
    Assert-Unchanged $Foreign 'other module'
    Assert-Unchanged $Config 'operator configuration'
}

try {
    [IO.Directory]::CreateDirectory($Logs) | Out-Null
    [IO.Directory]::CreateDirectory($Modules) | Out-Null
    $Fixture = New-WindowsPackagingFixture $Work
    $First = New-TestInstaller '0.1.9'
    # A successful upgrade must replace payload bytes as well as update the version.
    [IO.File]::AppendAllText((Join-Path $Fixture.repo 'rust/installer/windows/README-Windows.txt'), ' fixture N+1')
    $Next = New-TestInstaller '0.1.10'
    $Paths = @(('/DIR="{0}"' -f $App), ('/ICEMDIR="{0}"' -f $Icem))
    [IO.File]::WriteAllText($Foreign, 'other module')
    [IO.File]::WriteAllText($Addin, 'pre-existing module')
    Invoke-Inno $First.setup 'reject-conflict' $Paths 'Existing AddIn'
    Assert-NoInstallation
    Assert-Unchanged $Addin 'pre-existing module'
    Remove-Item -LiteralPath $Addin

    Invoke-Inno $First.setup 'install' $Paths
    if (Test-Path -LiteralPath $Config) { throw 'Setup created station config.ini' }
    [IO.File]::WriteAllText($Config, 'operator configuration')
    Assert-Installed $First
    [IO.File]::WriteAllText((Join-Path $App 'README-Windows.txt'), 'corrupt')
    Remove-Item -LiteralPath (Join-Path $App 'icem-host-dev.exe')
    Invoke-Inno $First.setup 'repair'
    Assert-Installed $First
    # Previous development builds could leave a file with this name.
    # Setup must not validate, overwrite or claim it.
    [IO.File]::WriteAllText($LegacyNetworkFile, 'unmanaged settings')
    Invoke-Inno $Next.setup 'upgrade'
    Assert-Installed $Next -WithLegacyFile
    Invoke-Inno $First.setup 'reject-older' -Reject 'Downgrade'
    Assert-Installed $Next -WithLegacyFile

    Invoke-Inno $Uninstall 'uninstall'
    Assert-Unchanged $LegacyNetworkFile 'unmanaged settings'
    Assert-Unchanged $Config 'operator configuration'
    Assert-Unchanged $Foreign 'other module'
    if ((Test-Path -LiteralPath $Registration) -or (Test-Path -LiteralPath $Addin) -or
        @(Get-ChildItem -LiteralPath $App -File -Force -Recurse).Count -ne 2 -or
        @(Get-ChildItem -LiteralPath $Modules -File -Force -Recurse).Count -ne 1) {
        throw 'Uninstall left installer-owned files or registration'
    }
    Write-Host 'PASS Inno fixture install, repair, upgrade, rejection and uninstall. User data preserved.'
} finally {
    if (Test-Path -LiteralPath $Uninstall -PathType Leaf) { Invoke-Inno $Uninstall 'cleanup' }
    if (Test-Path -LiteralPath $Work) { Remove-Item -LiteralPath $Work -Recurse -Force }
}
