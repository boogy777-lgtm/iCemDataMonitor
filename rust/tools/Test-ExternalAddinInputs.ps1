#requires -Version 7.4
# Compare every source consumed by the AddIn with the revision of the approved pair.
# A changed project, linked C# source or build input requires requalification.
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$Repo = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
Import-Module (Join-Path $Repo 'shared/icem-addin/tools/LegacyAddin.psm1') -Force
$Pin = Get-Content -Raw -LiteralPath (Join-Path $Repo 'rust/installer/external-addin.json') | ConvertFrom-Json
if ($Pin.source_commit -cnotmatch '\A[a-f0-9]{40}\z') { throw 'Invalid source commit in AddIn pin' }
$Inputs = @(Get-LegacyAddinInputs $Repo)
$Paths = @($Inputs.path) + @('Directory.Build.props','Directory.Build.targets','dotnet/global.json')
& git -C $Repo diff --quiet $Pin.source_commit HEAD -- @Paths
if ($LASTEXITCODE -ne 0) { throw 'External AddIn inputs changed or history unavailable. Check out full history and qualify a matching AddIn.' }
Write-Host "External AddIn inputs match $($Pin.source_commit) ($($Inputs.Count) files)."
