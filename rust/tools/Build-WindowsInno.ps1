#requires -Version 7.4
[CmdletBinding(DefaultParameterSetName = 'Release')]
param(
    [Parameter(Mandatory)] [string] $Archive,
    [string] $OutputDirectory,
    [string] $CompilerPath,
    [switch] $ExternalAddin,
    [Parameter(ParameterSetName = 'Release')] $ReleasePin,
    [Parameter(Mandatory, ParameterSetName = 'Contract')] [string] $FixtureRoot,
    [Parameter(Mandatory, ParameterSetName = 'Contract')] [ValidatePattern('^[0-9a-f]{32}$')] [string] $FixtureId
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$Root = Split-Path $PSScriptRoot -Parent
$RepositoryRoot = Split-Path $Root -Parent
Import-Module (Join-Path $Root 'installer/WindowsPayload.psm1') -Force
Import-Module (Join-Path $Root 'installer/WindowsInstaller.psm1') -Force
Import-Module (Join-Path $RepositoryRoot 'shared/icem-addin/tools/LegacyAddin.psm1') -Force
$Archive = (Resolve-Path -LiteralPath $Archive).Path
$Hash = (Get-FileHash -LiteralPath $Archive -Algorithm SHA256).Hash.ToLowerInvariant()
if ([IO.File]::ReadAllText("$Archive.sha256").TrimEnd() -cne "$Hash  $([IO.Path]::GetFileName($Archive))") {
    throw 'Archive SHA256 or filename mismatch'
}
if (-not $OutputDirectory) { $OutputDirectory = Split-Path $Archive -Parent }
$OutputDirectory = [IO.Path]::GetFullPath($OutputDirectory, $RepositoryRoot)
$Work = Join-Path $OutputDirectory ('.inno-' + [guid]::NewGuid().ToString('N'))
[IO.Directory]::CreateDirectory($Work) | Out-Null
try {
    $SourceRoot = if ($FixtureId) { (Resolve-Path -LiteralPath $FixtureRoot).Path } else { $RepositoryRoot }
    $Payload = Join-Path $Work 'payload'
    [IO.Compression.ZipFile]::ExtractToDirectory($Archive, $Payload)
    $Manifest = Test-WindowsPayload $Payload -ExternalAddin:$ExternalAddin -RepositoryRoot $SourceRoot
    $Version = $Manifest.artifact_version
    Assert-WindowsMsiVersion $Version
    $Stem = "iCemDataMonitor-rust-dev-$Version-windows-x64-Setup"
    if ($FixtureId) { $Stem = "fixture-$FixtureId-$Version" }
    $Setup = Join-Path $OutputDirectory "$Stem.exe"
    if ((Test-Path -LiteralPath $Setup) -or (Test-Path -LiteralPath "$Setup.sha256")) { throw "Release already exists: $Setup" }

    # Validate exactly the reviewed inventory before emitting any ISPP input.
    $Plan = Read-WindowsPayloadPlan $SourceRoot
    $Dll = 'addin/Burservis.iCem.DataMonitor.dll'
    $Expected = @($Plan.binaries.destination) + @($Plan.files.destination)
    if ($ExternalAddin) {
        # Test-WindowsPayload compares the entire pin against the source tree.
        # Only pass canonical values to ISCC, never paths from the manifest.
        $Pin = $Manifest.external_addin
        if ($Manifest.schema_version -ne 3 -or $Pin.dll_sha256 -cnotmatch '\A[0-9a-f]{64}\z' -or
            $Pin.manifest_sha256 -cnotmatch '\A[0-9a-f]{64}\z' -or $Pin.dll_bytes -notmatch '\A[1-9][0-9]{0,8}\z') {
            throw 'Invalid external AddIn pin for Inno Setup'
        }
    } else {
        Assert-WindowsAddin (Join-Path $Payload $Plan.addin_directory) $SourceRoot $ReleasePin
        $Expected += @($Dll, 'addin/addin-manifest.json')
    }
    foreach ($Folder in $Plan.directories) {
        foreach ($File in Get-ChildItem -LiteralPath (Join-Path $SourceRoot $Folder.source) -File -Filter $Folder.pattern) {
            $Expected += "$($Folder.destination)/$($File.Name)"
        }
    }
    if (Compare-Object $Expected $Manifest.files.path -CaseSensitive) { throw 'Inno payload inventory mismatch' }
    $Lines = foreach ($Relative in @($Manifest.files.path) + 'release-manifest.json') {
        if ($Relative -cnotmatch '^[A-Za-z0-9._/-]+$') { throw "Invalid Inno source path: $Relative" }
        $Source = $Relative.Replace('/', '\')
        $Destination = if ($Relative -ceq $Dll) { '{code:GetIcemDir}\Bin\Modules' }
            elseif ($Relative.Contains('/')) { '{app}\' + [IO.Path]::GetDirectoryName($Relative).Replace('/', '\') }
            else { '{app}' }
        'Source: "payload\{0}"; DestDir: "{1}"; Flags: ignoreversion' -f $Source, $Destination
    }
    $Utf8Bom = [Text.UTF8Encoding]::new($true)
    [IO.File]::WriteAllLines((Join-Path $Work 'Payload.iss'), [string[]]$Lines, $Utf8Bom)
    $Script = Join-Path $Work 'Setup.iss'
    [IO.File]::WriteAllText($Script, [IO.File]::ReadAllText((Join-Path $Root 'installer/Setup.iss')), $Utf8Bom)
    $Iscc = & (Join-Path $PSScriptRoot 'Resolve-InnoCompiler.ps1') -CompilerPath $CompilerPath
    $Options = @('/Qp', "/DProductVersion=$Version", "/F$Stem", "/O$Work")
    if ($ExternalAddin) {
        $Options += @('/DExternalAddin', "/DAddinHash=$($Pin.dll_sha256)",
            "/DAddinBytes=$($Pin.dll_bytes)", "/DAddinManifestHash=$($Pin.manifest_sha256)")
    }
    if ($FixtureId) {
        # Do not compile synthetic external pins with a real installation identity.
        if (-not $ExternalAddin) {
            & $Iscc /Qp /O- "/DProductVersion=$Version" $Script | Out-Host
            if ($LASTEXITCODE -ne 0) { throw 'Inno release script validation failed' }
        }
        $Options += "/DFixtureId=$FixtureId"
    }
    & $Iscc @Options $Script | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "Inno Setup compilation failed ($LASTEXITCODE)" }
    $Built = Join-Path $Work "$Stem.exe"
    $Hash = (Get-FileHash -LiteralPath $Built -Algorithm SHA256).Hash.ToLowerInvariant()
    [IO.File]::WriteAllText((Join-Path $Work 'checksum'), "$Hash  $Stem.exe`n")
    [IO.File]::Move($Built, $Setup)
    [IO.File]::Move((Join-Path $Work 'checksum'), "$Setup.sha256")
    Write-Host "Inno Setup: $Setup ($($Lines.Count) files)"
    return [pscustomobject]@{ setup = $Setup; checksum = "$Setup.sha256"; sha256 = $Hash; version = $Version }
} finally {
    if (Test-Path -LiteralPath $Work) { Remove-Item -LiteralPath $Work -Recurse -Force }
}
