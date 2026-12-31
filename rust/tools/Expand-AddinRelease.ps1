#requires -Version 7.6
# Pin the lock independently (approved release job output). No network or SDK required.
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Directory,
    [Parameter(Mandatory)] [ValidatePattern('\A[0-9a-f]{64}\z')] [string] $LockSha256,
    [Parameter(Mandatory)] [string] $Tag,
    [Parameter(Mandatory)] [string] $Destination
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$Root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
Import-Module (Join-Path $Root 'rust/installer/WindowsPayload.psm1') -Force
$Bytes = [IO.File]::ReadAllBytes((Get-Item -LiteralPath (Join-Path $Directory 'addin.lock.json')).FullName)
if ([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes)) -ine $LockSha256) {
    throw 'Unexpected AddIn lock SHA256'
}
$Pin = [Text.Encoding]::UTF8.GetString($Bytes) | ConvertFrom-Json
if ($Pin.tag -cne $Tag -or $Tag -cnotmatch '\Aaddin-v(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\z' -or
    $Pin.schema_version -ne 1 -or $Pin.repository -cne 'boogy777-lgtm/iCemDataMonitor-AddIn' -or
    $Pin.asset -cne 'AddIn-win-x64.zip' -or $Pin.sha256 -cnotmatch '\A[a-f0-9]{64}\z' -or
    $Pin.source_commit -cnotmatch '\A[a-f0-9]{40}\z' -or $Pin.mmf_layout -ne 5 -or
    $Pin.dll_bytes -notmatch '\A[1-9][0-9]{0,8}\z' -or $Pin.dll_sha256 -cnotmatch '\A[a-f0-9]{64}\z' -or
    $Pin.manifest_sha256 -cnotmatch '\A[a-f0-9]{64}\z') { throw 'Unexpected AddIn release contract' }

$Stream = [IO.File]::OpenRead((Get-Item -LiteralPath (Join-Path $Directory 'AddIn-win-x64.zip')).FullName)
$Stage = $null
try {
    if ((Get-FileHash -InputStream $Stream).Hash -ine $Pin.sha256) { throw 'Unexpected AddIn ZIP SHA256' }
    $Stream.Position = 0
    $Zip = [IO.Compression.ZipArchive]::new($Stream, [IO.Compression.ZipArchiveMode]::Read)
    try {
        $Dll = 'Burservis.iCem.DataMonitor.dll'
        $Json = 'addin-manifest.json'
        if ($Zip.Entries.Count -ne 2 -or !$Zip.GetEntry($Dll) -or !$Zip.GetEntry($Json) -or
            $Zip.GetEntry($Dll).Length -ne $Pin.dll_bytes -or $Zip.GetEntry($Json).Length -gt 1MB) {
            throw 'Unexpected AddIn ZIP inventory or sizes'
        }
        $Target = [IO.Path]::GetFullPath($Destination)
        if (Test-Path -LiteralPath $Target) { throw 'AddIn destination already exists' }
        $Stage = (New-Item -ItemType Directory -Path (Join-Path (Split-Path $Target -Parent) ('.addin-' + [guid]::NewGuid()))).FullName
        foreach ($Name in $Dll, $Json) {
            [IO.Compression.ZipFileExtensions]::ExtractToFile($Zip.GetEntry($Name), (Join-Path $Stage $Name))
        }
        Assert-WindowsAddin $Stage $Root $Pin
        [IO.Directory]::Move($Stage, $Target)
        $Stage = $null
        return $Pin
    } finally { $Zip.Dispose() }
} finally {
    $Stream.Dispose()
    if ($Stage) { Remove-Item -LiteralPath $Stage -Recurse -Force }
}
