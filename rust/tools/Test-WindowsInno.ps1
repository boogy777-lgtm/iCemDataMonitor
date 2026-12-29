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
$Config = Join-Path $App 'StationData/config.ini'
$LegacyNetworkFile = Join-Path $App 'station-network.ini'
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
    if ($WithLegacyFile) {
        Assert-Unchanged $LegacyNetworkFile 'unmanaged settings'
    } elseif (Test-Path -LiteralPath $LegacyNetworkFile) {
        throw 'Setup created an obsolete network settings file'
    }
    Assert-Unchanged $Foreign 'other module'
    Assert-Unchanged $Config 'operator configuration'
}

function Assert-Uninstalled {
    if ((Test-Path -LiteralPath "HKLM:\$ProgKey") -or (Test-Path -LiteralPath "HKLM:\$ClassKey")) {
        throw 'Uninstall left the owned OPC DA identity'
    }
    Assert-Unchanged $LegacyNetworkFile 'unmanaged settings'
    Assert-Unchanged $Config 'operator configuration'
    Assert-Unchanged $Foreign 'other module'
    Assert-Unchanged $VendorExe 'vendor executable'
    Assert-Unchanged $VendorDll 'vendor library'
    if ((Test-Path -LiteralPath $Registration) -or (Test-Path -LiteralPath $Addin) -or
        @(Get-ChildItem -LiteralPath $App -File -Force -Recurse).Count -ne 2 -or
        @(Get-ChildItem -LiteralPath $Modules -File -Force -Recurse).Count -ne 1) {
        throw 'Uninstall left installer-owned files or registration'
    }
}

function Test-PreviousMsi {
    # Each hidden MSI owns one registry marker. Never use a production UpgradeCode or install the legacy payload.
    $Owned = [Collections.Generic.List[string]]::new()
    Push-Location (Join-Path $Fixture.repo 'shared/installer')
    try {
        & dotnet tool restore --tool-manifest .config/dotnet-tools.json | Out-Host
        if ($LASTEXITCODE -ne 0) { throw 'Pinned WiX tool restore failed' }
        foreach ($Family in 1, 2) {
            $Upgrade = ('{1000000' + $Family + $Clsid.Substring(9)).ToUpperInvariant()
            $Code = [guid]::NewGuid().ToString('B').ToUpperInvariant()
            $Source = Join-Path $Work "hidden-$Family.wxs"
            $Msi = Join-Path $Work "hidden-$Family.msi"
            @"
<Wix xmlns="http://wixtoolset.org/schemas/v4/wxs">
  <Package Name="iCem Inno test $Id $Family" Manufacturer="Test only" Version="1.0.0"
           ProductCode="$Code" UpgradeCode="$Upgrade" Scope="perMachine">
    <Property Id="ARPSYSTEMCOMPONENT" Value="1" />
    <StandardDirectory Id="ProgramFiles64Folder">
      <Component Id="Marker" Guid="$([guid]::NewGuid())">
        <RegistryValue Root="HKLM" Key="Software\iCemTest.$Id.$Family" Name="Owner"
                       Value="$Code" Type="string" KeyPath="yes" />
      </Component>
    </StandardDirectory>
    <Feature Id="Main" Level="1"><ComponentRef Id="Marker" /></Feature>
  </Package>
</Wix>
"@ | Set-Content -LiteralPath $Source -Encoding utf8
            & dotnet tool run wix -- build $Source -arch x64 -o $Msi | Out-Host
            if ($LASTEXITCODE -ne 0) { throw "Cannot create hidden MSI fixture $Family" }
            $Process = Start-Process msiexec.exe -ArgumentList "/i ""$Msi"" /qn /norestart" -Wait -PassThru
            if ($Process.ExitCode -ne 0) { throw "Cannot install hidden MSI fixture $Family, exit $($Process.ExitCode)" }
            $Owned.Add($Code)
            Invoke-Inno $First.setup "reject-msi-$Family" $Paths "msiexec.exe /x $Code"
            Assert-NoInstallation
            $Log = Join-Path $Logs "$Id-reject-msi-$Family.log"
            foreach ($Product in $Owned) {
                $Key = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\$Product"
                if ((Get-ItemPropertyValue -LiteralPath $Key -Name SystemComponent) -ne 1 -or
                    -not (Select-String -LiteralPath $Log -SimpleMatch "msiexec.exe /x $Product" -Quiet)) {
                    throw "Hidden MSI missing or not reported by ProductCode $Product"
                }
            }
        }
    } finally {
        Pop-Location
        $Failures = @()
        foreach ($Product in $Owned) {
            $Process = Start-Process msiexec.exe -ArgumentList "/x $Product /qn /norestart" -Wait -PassThru
            if ($Process.ExitCode -ne 0) { $Failures += $Product }
        }
        if ($Failures.Count) { throw "MSI fixture cleanup failed for $Failures" }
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
    Invoke-Inno $External.setup 'external-wrong-root' @($Paths[0], ('/ICEMDIR="{0}"' -f $Work)) 'Invalid iCem directory'
    Assert-Uninstalled
    Invoke-Inno $External.setup 'external-missing' $Paths $Reject
    Assert-Uninstalled
    Copy-Item -LiteralPath $Fixture.addin -Destination $Source -Recurse
    foreach ($Name in $AddinName, 'addin-manifest.json') {
        $File = Join-Path $Source $Name
        $Bytes = [IO.File]::ReadAllBytes($File)
        $Bytes[0] = $Bytes[0] -bxor 1
        [IO.File]::WriteAllBytes($File, $Bytes)
        Invoke-Inno $External.setup "external-modified-$Name" $Paths $Reject
        Assert-Uninstalled
        Copy-Item -LiteralPath (Join-Path $Fixture.addin $Name) -Destination $File -Force
    }
    Invoke-Inno $External.setup 'external-install' $Paths
    Assert-Installed $External -WithLegacyFile
    Remove-Item -LiteralPath $Addin
    [IO.File]::WriteAllText((Join-Path $App 'addin/addin-manifest.json'), 'damaged')
    Invoke-Inno $External.setup 'external-repair'
    Assert-Installed $External -WithLegacyFile
    # Removing the installation must not depend on continued availability of the bundle.
    Remove-Item -LiteralPath $Source -Recurse -Force
    Invoke-Inno $Uninstall 'external-uninstall'
    Assert-Uninstalled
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
    Invoke-Inno $First.setup 'reject-wrong-root' @($Paths[0], ('/ICEMDIR="{0}"' -f $Work)) 'Invalid iCem directory'
    Assert-NoInstallation
    if (Test-Path -LiteralPath (Join-Path $Work 'Bin')) { throw 'Setup created an invalid vendor path' }
    [IO.File]::WriteAllText($VendorExe, 'vendor executable')
    Invoke-Inno $First.setup 'reject-missing-library' $Paths 'Invalid iCem directory'
    Assert-NoInstallation
    [IO.File]::WriteAllText($VendorDll, 'vendor library')
    [IO.File]::WriteAllText($VendorExe, '')
    Invoke-Inno $First.setup 'reject-empty-executable' $Paths 'Invalid iCem directory'
    Assert-NoInstallation
    [IO.File]::WriteAllText($VendorExe, 'vendor executable')
    if ($CheckMsiCompatibility) { Test-PreviousMsi }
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
    $Machine.DeleteSubKey("$ClassKey\ProgID")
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
    Assert-Uninstalled
    Test-ExternalInstaller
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
    $Machine.DeleteSubKeyTree($ProgKey)
    Invoke-Inno $Next.setup 'repair-da'
    Assert-Installed $Next -WithLegacyFile
    [Microsoft.Win32.Registry]::SetValue($Mapping, '', $OtherId)
    Invoke-Inno $Uninstall 'uninstall-da-reassigned'
    if ((Test-Path -LiteralPath "HKLM:\$ClassKey") -or
        [Microsoft.Win32.Registry]::GetValue($Mapping, '', '') -cne $OtherId) {
        throw 'Uninstall changed a reassigned DA identity or retained the owned one'
    }
    Write-Host 'PASS Inno fixture install, repair, upgrade, rejection and uninstall. User data preserved.'
} finally {
    if (Test-Path -LiteralPath $Uninstall -PathType Leaf) { Invoke-Inno $Uninstall 'cleanup' }
    foreach ($Key in $ProgKey, $ClassKey) { $Machine.DeleteSubKeyTree($Key, $false) }
    if (Test-Path -LiteralPath $Work) { Remove-Item -LiteralPath $Work -Recurse -Force }
}
