# Windows x64 installer for Rust

Rust ships a native Inno Setup executable and its SHA-256 file. This package
contains Host, Shell, the independent emulator, the OPC DA sidecar, catalogs,
launchers and the original .NET Framework 4.8 AddIn. It remains a development
candidate. The legacy .NET MSI and separate OPC Runtime have their own builders.

## Build from the repository root

Use Windows x64, Git, PowerShell 7.6 on .NET 10 first on PATH, MSVC with the
Windows SDK, .NET SDK 10, rustup with the pinned Rust toolchain, Inno Setup
6.7.4 and the real iCem SDK or a verified AddIn bundle. Use `-CompilerPath`
for a nonstandard ISCC.exe location. In GitHub Actions the resolver can extract
a private compiler into RUNNER_TEMP after verifying the pinned download hash.

```powershell
pwsh -NoProfile -File .\rust\tools\Build-WindowsRelease.ps1 -Version 0.1.0
```

The example creates `dist/rust/iCemDataMonitor-rust-dev-0.1.0-windows-x64-Setup.exe`
and `.exe.sha256`. The checked ZIP and its checksum are intermediate files.
Relative output directories resolve against the repository root. Existing outputs
are never replaced. The build requires a clean checkout.

## Installation and maintenance

Run Setup as administrator and select the iCem folder that contains Bin.
For unattended installation use the following command.

```powershell
.\iCemDataMonitor-rust-dev-0.1.0-windows-x64-Setup.exe /VERYSILENT /NORESTART /ICEMDIR="C:\Program Files\Halliburton\iCem"
```

| Resource | Location and ownership |
|---|---|
| Applications | `%ProgramFiles%\Burservis\iCem Data Monitor` by default, configurable via `/DIR` |
| Station | `%ProgramData%\Halliburton\iCem\DataMonitoring` retains config.ini, Data.dat and logs. Setup creates the directory and leaves the data in place on uninstall. |
| Module | `<ICEMDIR>\Bin\Modules\Burservis.iCem.DataMonitor.dll`. Provenance stays in `addin` beside Host. |
| Optional tasks | Desktop shortcut opens Shell. The installing user's Run entry starts Host with `--autostart`. Both default off. The emulator always starts separately. |

On a fresh station only OPC UA starts. Connect to `opc.tcp://HOSTNAME:4840/`
using Anonymous and None. Every client that can reach the station can read
and temporarily write Bus variables. The next fresh MMF capture restores values.
The native panel uses the local Windows pipe even with Web off. Use the panel
to enable Modbus, DA, MQTT, Web or passive capture. Web changes apply after restart.

With Modbus enabled, Host listens on all station IPv4 interfaces on the
configured port (default 502). Setup requires no IP address. Host does not filter
clients by IP. LAN and local clients have the same FC03/04/06/16 contract.
Writes affect the shared register mirror only. Each fresh tick restores active
zones. Inactive and reserve registers retain their values. Verify station firewall
and network policy separately. Setup never changes firewall rules, installs OPC
Core Components or configures DCOM. See [station profiles](../docs/STATION_RECOVERY.ru.md).

Setup maps the x64 OPC DA ProgID `iCem.Rust.ReadOnlyDA.1` to the sidecar CLSID
for clients of the running server. It skips an existing foreign identity and
logs the conflict. It does not configure COM autoactivation, OPCEnum or DCOM.
The original ProgID remains compatible with existing clients.

Setup blocks both registered Data Monitor MSI families and an existing unowned
AddIn. Back up station data and remove any previous MSI through Installed apps
before switching. Earlier MSI installers cannot detect this new Inno identity.
Do not install them over an Inno installation. Close iCem and the monitor before
upgrading. Re-run the same version to repair program files. Later versions reuse
the saved paths and selected tasks. Downgrades are rejected. Uninstall
first to change destinations. Remove via Installed apps.

## AddIn is mandatory

The builder first compiles the unchanged
`shared/icem-addin/src/Burservis.iCem.DataMonitor.csproj` as Release x64,
.NET Framework 4.8, using its original vendor reference paths under
`C:\Program Files\Halliburton\iCem\Bin`. Every SDK reference must exist; absence
fails before the expensive Rust build. The previous legacy script's warning/skip
behavior is deliberately not used for a complete package. No SDK stubs are used.
Intermediate/output files go to an owned temporary folder; the .NET source/project
and original build script are not rewritten.

An SDK machine can prepare a bundle separately:

```powershell
.\shared\icem-addin\tools\Build-LegacyAddin.ps1 -OutputDirectory D:\Builds\net48-addin
.\rust\tools\Build-WindowsRelease.ps1 -Version 0.1.0 -AddinDirectory D:\Builds\net48-addin
```

The directory contains exactly `Burservis.iCem.DataMonitor.dll` and
`addin-manifest.json`. The manifest records the source commit, canonical source
hashes (project, all explicit C# compile inputs and applicable root build files),
SDK reference hashes, build tool and DLL hash/size. Metadata inspection requires
AMD64 managed DLL, exact assembly identity and the net48 target attribute; it
never loads/executes the supplied assembly. The bundle must match current AddIn
sources. CRLF checkout conversion does not invalidate source hashes. Proprietary
SDK DLLs are never redistributed. Bundle metadata/hashes provide traceability and
integrity, not signing or independent proof of execution compatibility. Use a
trusted SDK machine; final iCem load/behavior acceptance remains open.

## Payload and lifecycle checks

`windows-payload.json` is the release inventory. `Build-WindowsInno.ps1`
rechecks ZIP, extracted file sizes and hashes, inventory, architecture and
AddIn inputs before generating the Inno file list. Only the AddIn DLL leaves
the application directory. Inno writes an uninstall log for its own entries.

`release-manifest.json` schema 2 records source commit, compiler, release/static
CRT target, the explicitly selected `ordinal_identity_provider` and all payload
SHA256/size values. Unmarked older schema-2 archives remain readable without
guessing their provider. `Build-WindowsRelease.ps1 -OrdinalProvider icu-19045`
or `icu-26100` selects the same profile for the full test gate and the build;
the build host must match the selected measured provider. The binary does not
auto-switch for a different deployment machine. See
[provider policy](../docs/ORDINAL_PROVIDERS_2026-11-11.ru.md). ZIP staging/extraction is validated.
No .NET 10 desktop runtime or SDK files are bundled. Signing and real iCem
load, upgrade under load, recovery after interruption and hardware acceptance
are open.

On a disposable elevated Windows VM run `rust/tools/Test-WindowsInno.ps1
-AllowMachineChanges`. CI compiles the production script with output disabled,
then runs two synthetic packages with isolated AppId, paths and station data.
The test checks conflicts, absence of network settings, install, repair, numeric upgrade,
downgrade rejection, removal, hashes of both destinations and preservation of
user files. It publishes only logs. The PR also checks historical WiX/MSI
compatibility separately. The Rust release workflow skips building the old MSI
and runs executable and browser checks on the real extracted ZIP.

## GitHub: N+1 and SDK build options

After the workflows reach main:

1. On a trusted Windows machine, register a self-hosted runner with labels
   `Windows`, `X64`, `icem-sdk` and the real licensed SDK at the original paths.
   Runner registration/SDK provisioning is external; this change does not perform it.
2. Either run **rust-windows-release** with `sdk_runner: true`, or first run
   **rust-addin-build** on that runner and supply its successful run ID as
   `addin_run_id` to a hosted **rust-windows-release** run.
3. The release workflow verifies the artifact comes from the successful manual SDK
   workflow in this repository, binds its manifest commit to that run, and compares
   AddIn input hashes with the current source. A plain hosted runner with neither
   SDK nor verified AddIn bundle cannot make a complete release.
4. `version: next` advances the highest `rust-vX.Y.Z` tag/release/draft patch,
   starting at `0.1.0`. Explicit higher `x.y.z` selects a minor/major version.
   Legacy `vX.Y.Z` tags are separate. Retained version limits are `255.255.65535`.
5. `publish: false` uploads an Actions artifact; `true` also creates a private-repo
   draft prerelease after all real release checks. It never merges PRs, retries
   mutations or replaces existing assets. Manual runs are serialized.
