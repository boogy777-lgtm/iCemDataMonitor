#requires -Version 7.4
# Compile and exercise real Inno installers with synthetic, non-release payloads only.
[CmdletBinding()]
param([string] $CompilerPath, [switch] $AllowMachineChanges, [switch] $CheckMsiCompatibility)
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
$VendorExe = Join-Path $Icem 'Bin/iCem.exe'
$VendorDll = Join-Path $Icem 'Bin/Halliburton.iCem.dll'
$Modules = Join-Path $Icem 'Bin/Modules'
$AddinName = 'Burservis.iCem.DataMonitor.dll'
$Addin = Join-Path $Modules $AddinName
$Foreign = Join-Path $Modules 'unrelated.dll'
$Station = Join-Path $App 'StationData'
$Dashboard = Join-Path $App 'UserData/native-dashboard-selection.json'
$Emulator = Join-Path $App 'EmulatorData/settings.xml'
$StationText = @{
    (Join-Path $Station 'config.ini') = 'operator configuration'
    (Join-Path $Station 'logs/history/operator.log') = 'operator log'
    (Join-Path $Station 'legacy/private/cache.bin') = 'old C# runtime data'
    $Dashboard = '{"selected":3}'
    $Emulator = '<settings />'
}
$Unmanaged = @(
    (Join-Path $App 'station-network.ini')
    (Join-Path $App 'UserData/other.json')
    (Join-Path $App 'EmulatorData/other.xml')
)
$Data = Join-Path $Station 'Data.dat'
$DataBytes = [byte[]](0, 255, 13, 10, 128, 26, 0)
$HostExe = Join-Path $App 'icem-host-dev.exe'
$Uninstall = Join-Path $App 'unins000.exe'
$Registration = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\iCemTest.$($Id)_is1"

# Verify the release constants, but create and inspect only the synthetic pair.
$Codec = [IO.File]::ReadAllText((Join-Path $Root 'crates/icem-opc-da-codec/src/lib.rs'))
$Inno = [IO.File]::ReadAllText((Join-Path $Root 'installer/Setup.iss'))
$Legacy = [xml](Get-Content -Raw -LiteralPath (Join-Path $Root '../dotnet/installer/Product.wxs'))
$Rust = Get-Content -Raw -LiteralPath (Join-Path $Root 'installer/windows-installer.json') | ConvertFrom-Json
if (-not $Inno.Contains('#define LegacyUpgradeCode "' + $Legacy.Wix.Package.UpgradeCode + '"') -or
    -not $Inno.Contains('#define RustUpgradeCode "{' + $Rust.upgrade_code + '}"')) {
    throw 'Inno previous MSI detection differs from the two installer families'
}
foreach ($Entry in @{ PROG_ID = 'DaProgId'; CLSID = 'DaClassId' }.GetEnumerator()) {
    if ($Codec -cnotmatch ('pub const ' + $Entry.Key + ': &str = "([^"]+)";') -or
        -not $Inno.Contains(('#define {0} "{1}"' -f $Entry.Value, $Matches[1]))) {
        throw "OPC DA identifier mismatch for $($Entry.Key)"
    }
}

$ProgId = "iCem.$Id"
$Clsid = ([guid]$Id).ToString('B')
$ProgKey = "SOFTWARE\Classes\$ProgId"
$ClassKey = "SOFTWARE\Classes\CLSID\$Clsid"
$Machine = [Microsoft.Win32.Registry]::LocalMachine
foreach ($Key in $ProgKey, $ClassKey) {
    if (Test-Path -LiteralPath "HKLM:\$Key") { throw "Synthetic key already exists $Key" }
}

function Assert-DaIdentity {
    foreach ($Key in $ProgKey, $ClassKey) {
        if ([Microsoft.Win32.Registry]::GetValue("HKEY_LOCAL_MACHINE\$Key", 'iCemInstaller', '') -cne "iCemTest.$Id") {
            throw "Missing Inno owner at $Key"
        }
    }
    if ([Microsoft.Win32.Registry]::GetValue("HKEY_LOCAL_MACHINE\$ProgKey\CLSID", '', '') -ine $Clsid -or
        [Microsoft.Win32.Registry]::GetValue("HKEY_LOCAL_MACHINE\$ClassKey\ProgID", '', '') -cne $ProgId -or
        (Test-Path -LiteralPath "HKLM:\$ClassKey\LocalServer32")) {
        throw 'Incorrect DA mapping or unintended COM activation'
    }
}

function New-TestInstaller([string] $Version, [switch] $ExternalAddin) {
    $Bundle = if ($ExternalAddin) { @{ ExternalAddin = $true } } else { @{ AddinDirectory = $Fixture.addin } }
    $Archive = New-WindowsArchive -RepositoryRoot $Fixture.repo -BinaryDirectory $Fixture.bins `
        @Bundle -OutputDirectory $Output -Version $Version -Commit ('1' * 40) `
        -Compiler 'synthetic Inno fixture' -OrdinalProvider 'icu-19045'
    $Payload = Join-Path $Work $Version
    [IO.Compression.ZipFile]::ExtractToDirectory($Archive.archive, $Payload)
    $Manifest = Test-WindowsPayload $Payload -ExternalAddin:$ExternalAddin -RepositoryRoot $Fixture.repo
    if ($ExternalAddin -and (Test-Path -LiteralPath (Join-Path $Payload 'addin'))) {
        throw 'External AddIn archive must not contain the bundle'
    }
    $Build = & (Join-Path $PSScriptRoot 'Build-WindowsInno.ps1') -Archive $Archive.archive `
        -OutputDirectory $Output -CompilerPath $Iscc -FixtureRoot $Fixture.repo -FixtureId $Id -ExternalAddin:$ExternalAddin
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
    if ((Test-Path -LiteralPath "$App.backups") -or
        (Test-Path -LiteralPath "HKLM:\Software\Burservis\iCemTest.$Id\Migration")) {
        throw "$Label created a backup or recovery marker"
    }
}

function Invoke-LockedRejection([string] $File, [string] $Exe, [string] $Label, [string[]] $Options = @()) {
    $Lock = [IO.File]::Open($File, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
    try {
        Invoke-Inno $Exe $Label $Options 'Close running applications'
    } finally {
        $Lock.Dispose()
    }
}

function Invoke-JunctionRejection([string] $Exe, [string] $Label, [string[]] $Options = @(),
                                  [string] $Link = (Join-Path $Station 'logs/redirect')) {
    $Outside = Join-Path $Work "outside-$Label"
    $Sentinel = Join-Path $Outside 'keep.txt'
    [IO.Directory]::CreateDirectory($Outside) | Out-Null
    [IO.File]::WriteAllText($Sentinel, 'unrelated data')
    New-Item -ItemType Junction -Path $Link -Target $Outside | Out-Null
    try {
        Invoke-Inno $Exe $Label $Options 'Unsafe data path'
        Assert-Unchanged $Sentinel 'unrelated data'
        if (-not (Test-Path -LiteralPath $Link)) { throw 'Rejected operation removed the junction' }
    } finally {
        # Delete only the junction itself. Both paths are inside this disposable fixture.
        if (Test-Path -LiteralPath $Link) { [IO.Directory]::Delete($Link, $false) }
    }
}

function Assert-Unchanged([string] $Path, [string] $Text) {
    if ([IO.File]::ReadAllText($Path) -cne $Text) { throw "Unexpected change to $Path" }
}

function Write-StationData {
    foreach ($Entry in $StationText.GetEnumerator()) {
        [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Entry.Key)) | Out-Null
        [IO.File]::WriteAllText($Entry.Key, $Entry.Value)
    }
    [IO.File]::WriteAllBytes($Data, $DataBytes)
}

function Assert-StationData {
    foreach ($Entry in $StationText.GetEnumerator()) { Assert-Unchanged $Entry.Key $Entry.Value }
    if ([Convert]::ToHexString([IO.File]::ReadAllBytes($Data)) -cne [Convert]::ToHexString($DataBytes)) {
        throw 'Unexpected change to Data.dat'
    }
}

function Assert-CleanStation([switch] $Removed) {
    if ($Removed) {
        if (Test-Path -LiteralPath $Station) { throw 'Uninstall left the station directory' }
    } elseif (-not (Test-Path -LiteralPath $Station -PathType Container) -or
              @(Get-ChildItem -LiteralPath $Station -Force).Count) {
        throw 'Expected an empty station after installation'
    }
    if ((Test-Path -LiteralPath $Dashboard) -or (Test-Path -LiteralPath $Emulator)) {
        throw 'User settings were not cleared'
    }
}

function Assert-Unmanaged {
    foreach ($Path in $Unmanaged) { Assert-Unchanged $Path 'unmanaged settings' }
    Assert-Unchanged $Foreign 'other module'
}

function Assert-Installed($Expected, [switch] $Clean) {
    Assert-DaIdentity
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
    if ($Expected.manifest.schema_version -eq 3) {
        $Pin = $Expected.manifest.external_addin
        if ((Get-FileHash -LiteralPath $Addin).Hash -ine $Pin.dll_sha256 -or
            (Get-FileHash -LiteralPath (Join-Path $App 'addin/addin-manifest.json')).Hash -ine $Pin.manifest_sha256) {
            throw 'External AddIn pair missing or incorrect at installed destinations'
        }
    }
    Assert-Unmanaged
    if ($Clean) { Assert-CleanStation } else { Assert-StationData }
}

function Assert-Uninstalled {
    if ((Test-Path -LiteralPath "HKLM:\$ProgKey") -or (Test-Path -LiteralPath "HKLM:\$ClassKey")) {
        throw 'Uninstall left the owned OPC DA identity'
    }
    Assert-CleanStation -Removed
    Assert-Unmanaged
    Assert-Unchanged $VendorExe 'vendor executable'
    Assert-Unchanged $VendorDll 'vendor library'
    if ((Test-Path -LiteralPath $Registration) -or (Test-Path -LiteralPath $Addin) -or
        @(Get-ChildItem -LiteralPath $App -File -Force -Recurse).Count -ne $Unmanaged.Count -or
        @(Get-ChildItem -LiteralPath $Modules -File -Force -Recurse).Count -ne 1) {
        throw 'Uninstall left installer-owned files or registration'
    }
}

function New-HiddenMsi([string] $Label, [int] $Family) {
    # These synthetic codes share the fixture's random suffix, never a production UpgradeCode.
    $Upgrade = ('{1000000' + $Family + $Clsid.Substring(9)).ToUpperInvariant()
    $Code = ([guid]::NewGuid().ToString('B')).ToUpperInvariant()
    $Source = Join-Path $Work "$Label.wxs"
    $Msi = Join-Path $Work "$Label.msi"
    $Key = "Software\iCemTest.$Id.$Label"
    # /norestart returns 3010 for this fixture. Never reboot a runner.
    $Schedule = if ($Label -eq 'legacy-reboot') {
        '<InstallExecuteSequence><ScheduleReboot After="InstallFinalize" Condition="REMOVE=&quot;ALL&quot;" /></InstallExecuteSequence>'
    } else { '' }
    # A registry-only MSI leaves all station files for Setup to clean.
@"
<Wix xmlns="http://wixtoolset.org/schemas/v4/wxs">
  <Package Name="iCem Inno test $Id $Label" Manufacturer="Test only" Version="1.0.0"
           ProductCode="$Code" UpgradeCode="$Upgrade" Scope="perMachine">
    <Property Id="ARPSYSTEMCOMPONENT" Value="1" />
    $Schedule
    <StandardDirectory Id="ProgramFiles64Folder">
      <Component Id="Marker" Guid="$([guid]::NewGuid().ToString('B'))">
        <RegistryValue Root="HKLM" Key="$Key" Name="Owner" Value="$Code" Type="string" KeyPath="yes" />
      </Component>
    </StandardDirectory>
    <Feature Id="Main" Level="1"><ComponentRef Id="Marker" /></Feature>
  </Package>
</Wix>
"@ | Set-Content -LiteralPath $Source -Encoding utf8
    & dotnet tool run wix -- build $Source -arch x64 -o $Msi | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "Cannot create hidden MSI fixture $Label" }
    return [pscustomobject]@{
        path = $Msi
        code = $Code
        marker = "HKLM:\$Key"
        registration = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\$Code"
    }
}

function Assert-HiddenMsi($Package) {
    if ((Get-ItemPropertyValue -LiteralPath $Package.registration -Name SystemComponent) -ne 1 -or
        (Get-ItemPropertyValue -LiteralPath $Package.marker -Name Owner) -cne $Package.code) {
        throw "Expected hidden fixture MSI $($Package.code)"
    }
}

function Install-HiddenMsi($Package) {
    $Arguments = '/i "{0}" /qn /norestart' -f $Package.path
    $Process = Start-Process msiexec.exe -ArgumentList $Arguments -Wait -PassThru
    if ($Process.ExitCode -ne 0) { throw "Cannot install $($Package.path), exit $($Process.ExitCode)" }
    Assert-HiddenMsi $Package
}

function Remove-HiddenMsi($Package) {
    $Process = Start-Process msiexec.exe -ArgumentList "/x $($Package.code) /qn /norestart" -Wait -PassThru
    if ($Process.ExitCode -notin 0, 3010) { throw "Cannot remove $($Package.path), exit $($Process.ExitCode)" }
}

function Assert-LegacyIntact([object[]] $Packages = @()) {
    foreach ($Package in $Packages) { Assert-HiddenMsi $Package }
    Assert-StationData
    Assert-Unmanaged
    Assert-Unchanged $VendorExe 'vendor executable'
    Assert-Unchanged $VendorDll 'vendor library'
    if ((Test-Path -LiteralPath $Registration) -or (Test-Path -LiteralPath $Uninstall) -or
        (Test-Path -LiteralPath "HKLM:\$ProgKey") -or (Test-Path -LiteralPath "HKLM:\$ClassKey")) {
        throw 'Rejected installation created a Rust registration'
    }
    if ($Packages.Count) {
        if ((Test-Path -LiteralPath $Addin) -or (Test-Path -LiteralPath $HostExe)) {
            throw 'Rejected migration installed program files'
        }
    } else {
        Assert-Unchanged $Addin 'old AddIn'
        Assert-Unchanged $HostExe 'old Host'
    }
}

function Test-PreviousMsi($External, [string] $BundlePath) {
    $Packages = @()
    Push-Location (Join-Path $Fixture.repo 'shared/installer')
    try {
        & dotnet tool restore --tool-manifest .config/dotnet-tools.json | Out-Host
        if ($LASTEXITCODE -ne 0) { throw 'Pinned WiX tool restore failed' }
        $LegacyA = New-HiddenMsi 'legacy-a' 1
        $LegacyB = New-HiddenMsi 'legacy-b' 1
        $RustMsi = New-HiddenMsi 'rust' 2
        $Unrelated = New-HiddenMsi 'other' 3
        $Packages = @($LegacyA, $LegacyB, $RustMsi, $Unrelated)

        # With no AddIn or Host on disk, the C# registration alone requires cleanup.
        $Previous = @($LegacyA, $LegacyB, $Unrelated)
        foreach ($Package in $Previous) { Install-HiddenMsi $Package }
        Write-StationData
        Invoke-Inno $External.setup 'legacy-missing-bundle' $Paths 'External AddIn verification failed'
        Assert-LegacyIntact $Previous

        Copy-Item -LiteralPath $Fixture.addin -Destination $BundlePath -Recurse
        $Manifest = Join-Path $BundlePath 'addin-manifest.json'
        [IO.File]::WriteAllText($Manifest, 'damaged')
        Invoke-Inno $External.setup 'legacy-bad-manifest' $Paths 'External AddIn verification failed'
        Assert-LegacyIntact $Previous
        Copy-Item -LiteralPath (Join-Path $Fixture.addin 'addin-manifest.json') -Destination $Manifest -Force

        Install-HiddenMsi $RustMsi
        Invoke-Inno $External.setup 'reject-rust-msi' $Paths "msiexec.exe /x $($RustMsi.code)"
        Assert-LegacyIntact $Packages
        Remove-HiddenMsi $RustMsi
        Invoke-LockedRejection $Data $External.setup 'legacy-locked-data' $Paths
        Assert-LegacyIntact $Previous
        Invoke-LockedRejection $Dashboard $External.setup 'legacy-locked-dashboard' $Paths
        Assert-LegacyIntact $Previous
        Invoke-JunctionRejection $External.setup 'legacy-junction' $Paths
        Assert-LegacyIntact $Previous

        Invoke-Inno $External.setup 'migrate-hidden-legacy' $Paths
        Assert-Installed $External -Clean
        foreach ($Package in $LegacyA, $LegacyB) {
            if ((Test-Path -LiteralPath $Package.registration) -or (Test-Path -LiteralPath $Package.marker)) {
                throw "Legacy MSI was not removed: $($Package.code)"
            }
        }
        Assert-HiddenMsi $Unrelated
        # Immediate removal must also delete the still-empty station directory.
        Invoke-Inno $Uninstall 'uninstall-after-migration'
        Assert-Uninstalled
        Assert-HiddenMsi $Unrelated

        $Reboot = New-HiddenMsi 'legacy-reboot' 1
        $Packages += $Reboot
        Install-HiddenMsi $Reboot
        Write-StationData
        Invoke-Inno $External.setup 'migration-requires-restart' $Paths '3010'
        if ((Test-Path -LiteralPath $Reboot.registration) -or (Test-Path -LiteralPath $Registration) -or
            (Test-Path -LiteralPath $Addin) -or (Test-Path -LiteralPath $HostExe)) {
            throw 'Reboot must interrupt the migration after MSI removal and before Rust installation'
        }
        Assert-CleanStation -Removed
        Assert-Unmanaged
        Assert-HiddenMsi $Unrelated
    } finally {
        Pop-Location
        $Failures = @()
        foreach ($Package in $Packages) {
            if (Test-Path -LiteralPath $Package.registration) {
                try { Remove-HiddenMsi $Package } catch { $Failures += $_.Exception.Message }
            }
        }
        if ($Failures.Count) { throw "MSI fixture cleanup failed: $Failures" }
    }
}

function Test-ExternalInstaller {
    # Pin only the synthetic pair in the disposable repository. No SDK files are staged.
    $Dll = Join-Path $Fixture.addin $AddinName
    $Manifest = Join-Path $Fixture.addin 'addin-manifest.json'
    $Pin = [ordered]@{
        dll_sha256 = (Get-FileHash -LiteralPath $Dll).Hash.ToLowerInvariant()
        manifest_sha256 = (Get-FileHash -LiteralPath $Manifest).Hash.ToLowerInvariant()
        dll_bytes = (Get-Item -LiteralPath $Dll).Length
        source_commit = '1' * 40
    }
    [IO.File]::WriteAllText((Join-Path $Fixture.repo 'rust/installer/external-addin.json'), ($Pin | ConvertTo-Json))
    $External = New-TestInstaller '0.1.11' -ExternalAddin
    $Source = Join-Path $Output 'addin'
    $Reject = 'External AddIn verification failed'
    # A stale AddIn without Inno registration is a separate cleanup trigger.
    Write-StationData
    [IO.File]::WriteAllText($Addin, 'old AddIn')
    [IO.File]::WriteAllText($HostExe, 'old Host')
    Invoke-Inno $External.setup 'external-missing' $Paths $Reject
    Assert-LegacyIntact
    Copy-Item -LiteralPath $Fixture.addin -Destination $Source -Recurse
    foreach ($Name in $AddinName, 'addin-manifest.json') {
        $File = Join-Path $Source $Name
        $Bytes = [IO.File]::ReadAllBytes($File)
        $Bytes[0] = $Bytes[0] -bxor 1
        [IO.File]::WriteAllBytes($File, $Bytes)
        Invoke-Inno $External.setup "external-modified-$Name" $Paths $Reject
        Assert-LegacyIntact
        Copy-Item -LiteralPath (Join-Path $Fixture.addin $Name) -Destination $File -Force
    }
    Invoke-LockedRejection $Addin $External.setup 'external-locked-addin' $Paths
    Assert-LegacyIntact
    Remove-Item -LiteralPath $VendorDll
    [IO.File]::WriteAllText($VendorExe, '')
    Invoke-Inno $External.setup 'external-replace-existing' $Paths
    Assert-Installed $External -Clean
    Assert-Unchanged $VendorExe ''
    if (Test-Path -LiteralPath $VendorDll) { throw 'Setup supplied a vendor library' }
    [IO.File]::WriteAllText($VendorExe, 'vendor executable')
    [IO.File]::WriteAllText($VendorDll, 'vendor library')
    Write-StationData
    Remove-Item -LiteralPath $Addin
    [IO.File]::WriteAllText((Join-Path $App 'addin/addin-manifest.json'), 'damaged')
    Invoke-Inno $External.setup 'external-repair'
    Assert-Installed $External
    # Removing the installation must not depend on continued availability of the bundle.
    Remove-Item -LiteralPath $Source -Recurse -Force
    Invoke-LockedRejection $Addin $Uninstall 'reject-locked-addin'
    Assert-Installed $External
    Invoke-LockedRejection $Data $Uninstall 'reject-locked-data'
    Assert-Installed $External
    Invoke-LockedRejection $Emulator $Uninstall 'reject-locked-emulator'
    Assert-Installed $External
    Invoke-JunctionRejection $Uninstall 'reject-junction'
    Assert-Installed $External
    Invoke-Inno $Uninstall 'external-uninstall'
    Assert-Uninstalled
    if ($CheckMsiCompatibility) { Test-PreviousMsi $External $Source }
}

try {
    [IO.Directory]::CreateDirectory($Logs) | Out-Null
    $Fixture = New-WindowsPackagingFixture $Work
    $First = New-TestInstaller '0.1.9'
    # A successful upgrade must replace payload bytes as well as update the version.
    [IO.File]::AppendAllText((Join-Path $Fixture.repo 'rust/installer/windows/README-Windows.txt'), ' fixture N+1')
    $Next = New-TestInstaller '0.1.10'
    $Paths = @(('/DIR="{0}"' -f $App), ('/ICEMDIR="{0}"' -f $Icem))
    if (Test-Path -LiteralPath $Icem) { throw 'Expected a missing iCem root before the first installation' }
    Invoke-Inno $First.setup 'install-create-tree' $Paths
    if (-not (Test-Path -LiteralPath $Addin -PathType Leaf) -or (Test-Path -LiteralPath $VendorExe) -or
        (Test-Path -LiteralPath $VendorDll)) { throw 'Setup must create Bin/Modules and install only its own DLL' }
    [IO.File]::WriteAllText($Foreign, 'other module')
    foreach ($Path in $Unmanaged) {
        if (Test-Path -LiteralPath $Path) { throw "Setup supplied unmanaged file $Path" }
        [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path)) | Out-Null
        [IO.File]::WriteAllText($Path, 'unmanaged settings')
    }
    Assert-Installed $First -Clean
    [IO.Directory]::Delete($Station, $false)
    Invoke-JunctionRejection $First.setup 'repair-redirected-root' -Link $Station
    Write-StationData
    Invoke-Inno $First.setup 'repeat'
    Assert-Installed $First
    [IO.File]::WriteAllText($VendorExe, 'vendor executable')
    [IO.File]::WriteAllText($VendorDll, 'vendor library')
    [IO.File]::WriteAllText((Join-Path $App 'README-Windows.txt'), 'corrupt')
    Remove-Item -LiteralPath $HostExe
    $Machine.DeleteSubKey("$ClassKey\ProgID")
    Invoke-Inno $First.setup 'repair'
    Assert-Installed $First
    Invoke-Inno $Next.setup 'upgrade'
    Assert-Installed $Next
    Invoke-Inno $First.setup 'reject-older' -Reject 'Downgrade'
    Assert-Installed $Next

    Invoke-Inno $Uninstall 'uninstall'
    Assert-Uninstalled
    Test-ExternalInstaller
    # An orphaned DLL alone must trigger the same cleanup, including in an integrated setup.
    Write-StationData
    [IO.File]::WriteAllText($Addin, 'orphaned AddIn')
    # Do not claim a foreign identity or install only the other half of the pair.
    $OtherId = [guid]::NewGuid().ToString('B')
    $Mapping = "HKEY_LOCAL_MACHINE\$ProgKey\CLSID"
    [Microsoft.Win32.Registry]::SetValue($Mapping, '', $OtherId)
    Invoke-Inno $Next.setup 'skip-unowned-da' $Paths
    if ((Test-Path -LiteralPath "HKLM:\$ClassKey") -or
        [Microsoft.Win32.Registry]::GetValue($Mapping, '', '') -cne $OtherId -or
        [Microsoft.Win32.Registry]::GetValue("HKEY_LOCAL_MACHINE\$ProgKey", 'iCemInstaller', 'absent') -cne 'absent') {
        throw 'Setup claimed an unowned DA identity'
    }
    Assert-CleanStation
    Assert-Unmanaged
    Write-StationData
    $Machine.DeleteSubKeyTree($ProgKey)
    Invoke-Inno $Next.setup 'repair-da'
    Assert-Installed $Next
    [Microsoft.Win32.Registry]::SetValue($Mapping, '', $OtherId)
    Invoke-Inno $Uninstall 'uninstall-da-reassigned'
    if ((Test-Path -LiteralPath "HKLM:\$ClassKey") -or
        [Microsoft.Win32.Registry]::GetValue($Mapping, '', '') -cne $OtherId) {
        throw 'Uninstall changed a reassigned DA identity or retained the owned one'
    }
    $Machine.DeleteSubKeyTree($ProgKey)
    Assert-Uninstalled
    Write-Host 'PASS Inno fixture install, repair, upgrade, safe rejection and complete data removal.'
} finally {
    if (Test-Path -LiteralPath $Uninstall -PathType Leaf) { Invoke-Inno $Uninstall 'cleanup' }
    foreach ($Key in $ProgKey, $ClassKey) { $Machine.DeleteSubKeyTree($Key, $false) }
    if (Test-Path -LiteralPath $Work) { Remove-Item -LiteralPath $Work -Recurse -Force }
}
