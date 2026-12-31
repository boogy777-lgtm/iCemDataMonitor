#requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$RepositoryRoot = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
Import-Module (Join-Path $RepositoryRoot 'shared/icem-addin/tools/LegacyAddin.psm1')

function Join-PayloadPath([string] $Root, [string] $Relative) {
    $Parts = $Relative -split '[\\/]'
    if ([string]::IsNullOrWhiteSpace($Relative) -or [IO.Path]::IsPathRooted($Relative) -or
        $Relative.Contains(':') -or @($Parts | Where-Object { $_ -in @('', '.', '..') }).Count) {
        throw "Expected a relative payload path: $Relative"
    }
    Join-Path $Root ($Parts -join [IO.Path]::DirectorySeparatorChar)
}
function Assert-PeX64([string] $Path) {
    $Reader = [IO.BinaryReader]::new([IO.File]::OpenRead($Path))
    try {
        if ($Reader.BaseStream.Length -lt 64 -or $Reader.ReadUInt16() -ne 0x5A4D) { throw "Not a Windows PE: $Path" }
        $Reader.BaseStream.Position = 0x3C
        $Offset = $Reader.ReadUInt32()
        if ($Offset -lt 64 -or $Offset -gt 1048576 -or $Offset -gt $Reader.BaseStream.Length - 26) { throw "Invalid PE header: $Path" }
        $Reader.BaseStream.Position = $Offset
        if ($Reader.ReadUInt32() -ne 0x00004550 -or $Reader.ReadUInt16() -ne 0x8664) { throw "Expected Windows AMD64 PE: $Path" }
        $Reader.BaseStream.Position = $Offset + 24
        if ($Reader.ReadUInt16() -ne 0x20B) { throw "Expected PE32+ executable: $Path" }
    } finally { $Reader.Dispose() }
}
function Read-WindowsPayloadPlan([string] $RepositoryRoot) {
    $Plan = Get-Content -Raw -LiteralPath (Join-Path $RepositoryRoot 'rust/installer/windows-payload.json') | ConvertFrom-Json
    if ($Plan.schema_version -ne 2 -or $Plan.target -ne 'x86_64-pc-windows-msvc' -or $Plan.addin_directory -cne 'addin' -or
        (@($Plan.binaries.role | Sort-Object) -join ',') -cne 'emulator,host,opc-da-sidecar,shell') {
        throw 'Invalid Windows payload schema/target/binaries'
    }
    return $Plan
}
function Get-ExternalAddinPin([string] $Root) {
    $Pin = Get-Content -Raw -LiteralPath (Join-Path $Root 'rust/installer/external-addin.json') | ConvertFrom-Json
    if (($Pin.PSObject.Properties.Name | Sort-Object) -join ',' -cne 'dll_bytes,dll_sha256,manifest_sha256,source_commit' -or
        $Pin.source_commit -cnotmatch '\A[0-9a-f]{40}\z' -or
        $Pin.dll_sha256 -cnotmatch '\A[0-9a-f]{64}\z' -or $Pin.manifest_sha256 -cnotmatch '\A[0-9a-f]{64}\z' -or
        $Pin.dll_bytes -notmatch '\A[1-9][0-9]{0,8}\z') { throw 'Invalid external AddIn pin' }
    return $Pin
}
function Test-WindowsPayload([string] $Directory, [switch] $ExternalAddin, [string] $RepositoryRoot = $script:RepositoryRoot) {
    $ManifestName = 'release-manifest.json'
    $Manifest = Get-Content -Raw -LiteralPath (Join-Path $Directory $ManifestName) | ConvertFrom-Json
    $Schema = if ($ExternalAddin) { 3 } else { 2 }
    if ($Manifest.schema_version -ne $Schema -or $Manifest.target -ne 'x86_64-pc-windows-msvc' -or $Manifest.readiness -ne 'development' -or $Manifest.addin_directory -cne 'addin') {
        throw 'Invalid release manifest'
    }
    # Schema 2 archives created before profiles have no such field; keep them
    # readable without guessing which provider they actually used.
    $Identity = $Manifest.PSObject.Properties['ordinal_identity_provider']
    if ($null -ne $Identity -and ($Identity.Value -isnot [string] -or $Identity.Value -cnotin @('icu-19045', 'icu-26100'))) {
        throw 'Invalid ordinal identity provider in release manifest'
    }
    $Expected = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($Entry in $Manifest.files) {
        $Path = Join-PayloadPath $Directory $Entry.path
        if (-not $Expected.Add($Entry.path) -or $Entry.path -ieq $ManifestName) { throw "Duplicate/reserved payload path: $($Entry.path)" }
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "Missing payload file: $($Entry.path)" }
        if ((Get-Item -LiteralPath $Path).Length -ne $Entry.bytes -or
            (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash -ine $Entry.sha256) { throw "Payload hash/size mismatch: $($Entry.path)" }
    }
    $Actual = @(Get-ChildItem -LiteralPath $Directory -Recurse -File -Force | Where-Object {
        [IO.Path]::GetRelativePath($Directory, $_.FullName) -cne $ManifestName
    })
    if ($Actual.Count -ne $Expected.Count) { throw 'Unexpected payload file count' }
    foreach ($File in $Actual) {
        $Relative = [IO.Path]::GetRelativePath($Directory, $File.FullName).Replace('\', '/')
        if (-not $Expected.Contains($Relative)) { throw "Unexpected payload file: $Relative" }
    }
    foreach ($Binary in $Manifest.binaries) {
        if (-not $Expected.Contains($Binary.destination)) { throw "Unlisted executable: $($Binary.destination)" }
        Assert-PeX64 (Join-PayloadPath $Directory $Binary.destination)
        if ($Binary.role -in @('host', 'emulator')) {
            $null = Join-PayloadPath $Directory $Binary.templates_directory
            if (-not $Expected.Contains("$($Binary.templates_directory)/variable_registry.json")) { throw "Missing role registry: $($Binary.role)" }
        }
    }
    if ($ExternalAddin) {
        $Pin = Get-ExternalAddinPin $RepositoryRoot
        if (($Manifest.external_addin | ConvertTo-Json -Compress) -cne ($Pin | ConvertTo-Json -Compress)) {
            throw 'External AddIn contract differs from the checked-in pin'
        }
        if (@($Expected | Where-Object { $_ -match '(^|[\\/])addin[\\/]|\.dll$|addin-manifest\.json$' }).Count) {
            throw 'External archive must not embed AddIn files or SDK libraries'
        }
    } else {
        $null = Test-LegacyAddinBundle (Join-Path $Directory $Manifest.addin_directory)
    }
    return $Manifest
}
# SDK/local builds retain the original source inventory check. For an independent
# release, the trusted lock pins the exact manifest including all producer inputs.
function Assert-WindowsAddin([string] $Directory, [string] $RepositoryRoot, $ReleasePin) {
    if ($null -eq $ReleasePin) {
        $null = Test-LegacyAddinBundle $Directory $RepositoryRoot
        return
    }
    $Json = Join-Path $Directory 'addin-manifest.json'
    if ((Get-FileHash -LiteralPath $Json).Hash -ine $ReleasePin.manifest_sha256) {
        throw 'AddIn manifest differs from the release lock'
    }
    $Bundle = Test-LegacyAddinBundle $Directory
    if ($ReleasePin.mmf_layout -ne 5 -or $Bundle.source_commit -cne $ReleasePin.source_commit -or
        $Bundle.sha256 -cne $ReleasePin.dll_sha256 -or $Bundle.bytes -ne $ReleasePin.dll_bytes) {
        throw 'AddIn provenance differs from the release lock'
    }
    $Sdk = @(Get-LegacyAddinSdkReferences $RepositoryRoot)
    if (!$Sdk.Count -or (Compare-Object @($Sdk.name) @($Bundle.sdk_references.name) -CaseSensitive)) {
        throw 'Unexpected AddIn SDK inventory'
    }
}
function New-WindowsArchive {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $RepositoryRoot,
        [Parameter(Mandatory)] [string] $BinaryDirectory,
        [Parameter(Mandatory, ParameterSetName = 'Embedded')] [string] $AddinDirectory,
        [Parameter(ParameterSetName = 'Embedded')] $ReleasePin,
        [Parameter(Mandatory, ParameterSetName = 'External')] [switch] $ExternalAddin,
        [Parameter(Mandatory)] [string] $OutputDirectory,
        [Parameter(Mandatory)] [ValidatePattern('^\d+\.\d+\.\d+(?:-[0-9A-Za-z]+(?:[.-][0-9A-Za-z]+)*)?$')] [string] $Version,
        [Parameter(Mandatory)] [ValidatePattern('^[0-9a-f]{40}$')] [string] $Commit,
        [Parameter(Mandatory)] [string] $Compiler,
        [Parameter(Mandatory)] [ValidateSet('icu-19045', 'icu-26100', IgnoreCase = $false)] [string] $OrdinalProvider
    )
    $RepositoryRoot = (Resolve-Path -LiteralPath $RepositoryRoot).Path
    $Plan = Read-WindowsPayloadPlan $RepositoryRoot
    if ($ExternalAddin) {
        $Pin = Get-ExternalAddinPin $RepositoryRoot
    } else {
        Assert-WindowsAddin $AddinDirectory $RepositoryRoot $ReleasePin
    }
    $OutputDirectory = [IO.Path]::GetFullPath($OutputDirectory, $RepositoryRoot)
    [IO.Directory]::CreateDirectory($OutputDirectory) | Out-Null
    $Name = "iCemDataMonitor-rust-dev-$Version-windows-x64.zip"
    $Archive = Join-Path $OutputDirectory $Name
    $Checksum = "$Archive.sha256"
    if ((Test-Path -LiteralPath $Archive) -or (Test-Path -LiteralPath $Checksum)) { throw "Release already exists: $Archive" }
    $Work = Join-Path $OutputDirectory ('.package-' + [guid]::NewGuid().ToString('N'))
    $Stage = Join-Path $Work 'payload'
    [IO.Directory]::CreateDirectory($Stage) | Out-Null
    try {
        $Entries = @($Plan.files)
        if (-not $ExternalAddin) {
            foreach ($AddinFileName in @('Burservis.iCem.DataMonitor.dll', 'addin-manifest.json')) {
                $Entries += [pscustomobject]@{ source = (Join-Path $AddinDirectory $AddinFileName); destination = "$($Plan.addin_directory)/$AddinFileName"; binary = $true }
            }
        }
        foreach ($Directory in $Plan.directories) {
            $Source = Join-PayloadPath $RepositoryRoot $Directory.source
            $Files = @(Get-ChildItem -LiteralPath $Source -File -Filter $Directory.pattern | Sort-Object Name)
            if ($Files.Count -eq 0) { throw "Empty payload directory: $Source" }
            foreach ($File in $Files) {
                $Entries += [pscustomobject]@{ source = "$($Directory.source)/$($File.Name)"; destination = "$($Directory.destination)/$($File.Name)" }
            }
        }
        foreach ($Binary in $Plan.binaries) {
            $Source = Join-Path $BinaryDirectory ($Binary.bin + '.exe')
            Assert-PeX64 $Source
            $Entries += [pscustomobject]@{ source = $Source; destination = $Binary.destination; binary = $true }
        }
        $Destinations = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($Entry in $Entries) {
            $Destination = Join-PayloadPath $Stage $Entry.destination
            if (-not $Destinations.Add($Entry.destination) -or $Entry.destination -ieq 'release-manifest.json') { throw "Duplicate/reserved payload path: $($Entry.destination)" }
            $Source = if ($Entry.PSObject.Properties['binary']) { $Entry.source } else { Join-PayloadPath $RepositoryRoot $Entry.source }
            if (-not (Test-Path -LiteralPath $Source -PathType Leaf)) { throw "Missing source: $Source" }
            [IO.Directory]::CreateDirectory((Split-Path $Destination -Parent)) | Out-Null
            Copy-Item -LiteralPath $Source -Destination $Destination
        }
        $Files = @(Get-ChildItem -LiteralPath $Stage -Recurse -File | Sort-Object FullName | ForEach-Object {
            [ordered]@{ path = [IO.Path]::GetRelativePath($Stage, $_.FullName).Replace('\', '/'); bytes = $_.Length; sha256 = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant() }
        })
        $Manifest = [ordered]@{
            schema_version = 2; artifact_version = $Version; source_commit = $Commit; compiler = $Compiler
            ordinal_identity_provider = $OrdinalProvider
            addin_directory = $Plan.addin_directory
            target = $Plan.target; profile = 'release'; crt = 'static'; readiness = 'development'
            binaries = $Plan.binaries; files = $Files
            note = 'File hashes exclude this manifest. Hardware/UI/installer parity and Authenticode signing are separate acceptance gates.'
        }
        if ($ExternalAddin) {
            $Manifest.schema_version = 3
            $Manifest.external_addin = $Pin
        }
        [IO.File]::WriteAllText((Join-Path $Stage 'release-manifest.json'), ($Manifest | ConvertTo-Json -Depth 8))
        if ((Test-WindowsPayload $Stage -ExternalAddin:$ExternalAddin -RepositoryRoot $RepositoryRoot).ordinal_identity_provider -cne $OrdinalProvider) { throw 'Staged ordinal identity provider mismatch' }
        $Zip = Join-Path $Work $Name
        [IO.Compression.ZipFile]::CreateFromDirectory($Stage, $Zip)
        $Extracted = Join-Path $Work 'verify'
        [IO.Compression.ZipFile]::ExtractToDirectory($Zip, $Extracted)
        if ((Test-WindowsPayload $Extracted -ExternalAddin:$ExternalAddin -RepositoryRoot $RepositoryRoot).ordinal_identity_provider -cne $OrdinalProvider) { throw 'Extracted ordinal identity provider mismatch' }
        $Hash = (Get-FileHash -LiteralPath $Zip -Algorithm SHA256).Hash.ToLowerInvariant()
        [IO.File]::WriteAllText((Join-Path $Work 'checksum'), "$Hash  $Name`n")
        [IO.File]::Move($Zip, $Archive) # no overwrite; publish only after roundtrip validation
        [IO.File]::Move((Join-Path $Work 'checksum'), $Checksum)
        [pscustomobject]@{ archive = $Archive; checksum = $Checksum; sha256 = $Hash; bytes = (Get-Item -LiteralPath $Archive).Length }
    } finally { if (Test-Path -LiteralPath $Work) { Remove-Item -LiteralPath $Work -Recurse -Force } }
}
Export-ModuleMember -Function Assert-WindowsAddin, Read-WindowsPayloadPlan, New-WindowsArchive, Test-WindowsPayload
