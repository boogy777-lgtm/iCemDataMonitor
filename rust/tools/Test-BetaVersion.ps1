#requires -Version 7.4
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
Import-Module (Join-Path $PSScriptRoot '../installer/WindowsInstaller.psm1') -Force

function Assert-Selection([string] $Expected, [string] $Request, [string[]] $Tags) {
    $Actual = Select-WindowsReleaseVersion $Request $Tags
    if ($Actual -isnot [string] -or $Actual -cne $Expected) {
        throw "Expected $Expected for $Request with tags [$Tags], got [$Actual]"
    }
}
function Assert-Rejection([scriptblock] $Operation) {
    try { & $Operation | Out-Null } catch { return }
    throw "Accepted an invalid version: $Operation"
}

# Both git refs and draft release names reserve a version. Legacy tags are independent.
$Betas = @('rust-v0.2.0-beta.10', 'refs/tags/rust-v0.2.0-beta.2', 'rust-v0.1.9', 'v1.4.5')
Assert-Selection '0.1.0' 'next' @('v1.4.5', 'refs/tags/v2.0.0')
Assert-Selection '0.1.11' 'next' @('rust-v0.1.10', 'refs/tags/rust-v0.1.9')
Assert-Selection '0.2.0-beta.1' '0.2.0-beta.1' @('rust-v0.1.10')
Assert-Selection '0.2.0-beta.11' '0.2.0-beta.11' $Betas
Assert-Selection '0.2.0' '0.2.0' $Betas
Assert-Selection '0.2.0' 'next' $Betas
Assert-Selection '0.2.1' 'next' ($Betas + 'refs/tags/rust-v0.2.0')
Assert-Selection '0.3.0-beta.1' '0.3.0-beta.1' ($Betas + 'rust-v0.2.0')
Assert-Rejection { Select-WindowsReleaseVersion '0.2.0-beta.9' $Betas }
Assert-Rejection { Select-WindowsReleaseVersion '0.2.0-beta.10' $Betas }
Assert-Rejection { Select-WindowsReleaseVersion '0.2.0-beta.11' ($Betas + 'rust-v0.2.0') }
Assert-Rejection { Select-WindowsReleaseVersion 'next' @('rust-v0.2.65535') }
Assert-Rejection { Assert-WindowsMsiVersion '0.2.0-beta.1' }
foreach ($Bad in @('0.2.0-beta', '0.2.0-beta.0', '0.2.0-beta.01', '0.2.0-beta.2147483648',
    '0.2.0-BETA.1', '0.2.0-beta.1+build', '0.2.0-rc.1', '0.02.0', '0.2.0.1',
    '0.2.65536-beta.1', '256.0.0', 'rust-v0.2.0', "0.2.0`n", "0.2.0-beta.1`n")) {
    Assert-Rejection { Select-WindowsReleaseVersion $Bad @() }
    Assert-Rejection { Select-WindowsReleaseVersion 'next' @("rust-v$Bad") }
}
Write-Host 'PASS Rust stable and beta release order, draft reservations and numeric Windows versions'
