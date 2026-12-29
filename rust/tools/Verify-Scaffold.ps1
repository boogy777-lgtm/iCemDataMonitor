[CmdletBinding()]
param([switch] $RequireCompleteBaseline, [switch] $OrdinalIcu26100)
$ErrorActionPreference = 'Stop'
$Root = Split-Path $PSScriptRoot -Parent
$IdentityFeatures = if ($OrdinalIcu26100) { @('--features', 'icem-emulation/ordinal-icu-26100') } else { @() }
Push-Location $Root
try {
    & (Join-Path $PSScriptRoot 'Verify-ScaffoldInputs.ps1') -RequireCompleteBaseline:$RequireCompleteBaseline
    & cargo check --release --workspace --all-targets --locked --offline @IdentityFeatures
    if ($LASTEXITCODE -ne 0) { throw 'cargo check failed' }
    & cargo build --release --workspace --locked --offline @IdentityFeatures
    if ($LASTEXITCODE -ne 0) { throw 'cargo build failed' }
    & cargo test --release --workspace --locked --offline @IdentityFeatures
    if ($LASTEXITCODE -ne 0) { throw 'cargo tests failed' }
    # Run after the workspace build, outside the proxy/stub fixture. Do not start
    # a real COM server on an operator's workstation during ordinary validation.
    if ($env:GITHUB_ACTIONS -eq 'true' -and $env:RUNNER_ENVIRONMENT -ne 'self-hosted') {
        if (-not $IsWindows -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted') { throw 'Expected a hosted Windows runner' }
        $DaTest = 'optional_consumers::tests::real_da_sidecar_owned_start_and_stop'
        & cargo test --release --workspace --locked --offline @IdentityFeatures --bin icem-host-dev -- --ignored --exact $DaTest --format pretty --color never | Tee-Object -Variable DaOutput
        if ($LASTEXITCODE -ne 0) { throw 'Host OPC DA lifecycle failed' }
        # Cargo also returns zero when a renamed test no longer matches.
        if ($DaOutput -cnotcontains "test $DaTest ... ok") { throw 'Host OPC DA lifecycle did not run' }
    }
    & cargo clippy --release --workspace --all-targets --locked --offline @IdentityFeatures -- -D warnings
    if ($LASTEXITCODE -ne 0) { throw 'clippy failed' }
} finally { Pop-Location }
