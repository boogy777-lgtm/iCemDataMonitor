# Windows x64 installer for Rust

The [Windows beta](../docs/BETA_STATION.ru.md) ships as an Inno Setup executable
and its SHA-256 file. The external installer includes Host, Shell, the
independent emulator, the OPC DA sidecar, catalogs and launchers. It requires
the original .NET Framework 4.8 AddIn at installation and repair time.
The integrated installer embeds the AddIn. The legacy .NET MSI and separate
OPC Runtime have their own builders.

## Build from the repository root

Use Windows x64, Git, PowerShell 7.6 on .NET 10 first on PATH, MSVC with the
Windows SDK, .NET SDK 10, rustup with the pinned Rust toolchain, Inno Setup
6.7.4 and a clean Git checkout with full history. Use `-CompilerPath`
for a nonstandard ISCC.exe location. In GitHub Actions the resolver can extract
a private compiler into RUNNER_TEMP after verifying the pinned download hash.

To build the external installer on a matching [ICU 26100 host](../docs/ORDINAL_PROVIDERS_2026-11-11.ru.md),
run the following command. This step does not require the iCem SDK.

```powershell
pwsh -NoProfile -File .\rust\tools\Build-WindowsRelease.ps1 -Version 0.2.0 -OrdinalProvider icu-26100 -ExternalAddin
```

The example creates `dist/rust/iCemDataMonitor-rust-dev-0.2.0-windows-x64-Setup.exe`
and `.exe.sha256`. GitHub Actions adds the beta number and package type
to the delivery filename. The ZIP and its checksum support validation and
[offline integration](../../docs/release.md) on an SDK machine. Relative output
paths resolve against the repository root. Use separate output directories
for different packages of the same version. Existing files are never replaced.

## Installation and maintenance

For the external beta, put `Burservis.iCem.DataMonitor.dll` and
`addin-manifest.json` from `turnkey-sdk-addin-7d7c840` in an `addin` folder next
to Setup. Both files must match the [approved hashes](external-addin.json).
Keep the original pair for repairs. For the published **0.2.0-beta.2** follow
[its original instructions](../../docs/install.md). The following procedure
applies to **0.2.0-beta.3**.

### Installation over existing files and clean removal

Class — a registered Rust installation is repaired in place. A C# MSI or
an unregistered AddIn is replaced with a clean installation.
Invariant — validate the incoming bundle, paths and file access first.
After removal no Data Monitor station files remain. The vendor program and
unrelated modules survive. Test-WindowsInno.ps1 uses isolated test paths.
N+1 — Build-WindowsInno.ps1 generates Inventory.iss from the package manifest.
Keep new application data in the station directory or extend StationData
and its lifecycle test.

1. Close iCem, Host, Shell and the independent emulator (Exit in the tray).
   Run Setup as administrator from outside the DataMonitoring directory.
   Choose the iCem root or pass <code>/ICEMDIR="C:\Program Files\Halliburton\iCem"</code>.
   Setup creates missing directories including Bin\Modules. The AddIn can be
   installed before iCem. Its operation requires the actual vendor software.
2. Setup overwrites matching program files. When a C# MSI is registered,
   Setup removes each detected product of that family through Windows Installer,
   including hidden packages. The separate historical Rust MSI must still be
   uninstalled first. The shared OPC Runtime is outside this installation.
3. **Replacing C# or an unregistered AddIn permanently deletes Data Monitor
   data.** Setup creates an empty station directory. A normal repair or upgrade
   of a registered Rust installation keeps active settings in place.
4. Uninstallation removes the installed AddIn, its manifest and the complete
   DataMonitoring directory including settings, Data.dat, captures and logs.
   It also clears the dashboard selection and legacy emulator settings for
   the account running Setup. There is no data recovery step. Neither operation
   archives previous files. The original source bundle remains outside the
   installation. Custom profiles outside the product directories are untouched.
5. On a file lock close the owning application and retry. A reboot requested by
   Windows Installer must complete before retrying. C# removal and Rust
   installation are separate operations. Exit code 10 means installed file
   verification failed. Check the source files and rerun the same installer.
6. Verify AddIn loading in iCem, operator autostart, protocol settings and a
   changing test signal.

| Resource | Location and ownership |
|---|---|
| Applications | `%ProgramFiles%\Burservis\iCem Data Monitor` by default, configurable via `/DIR` |
| Station | `%ProgramData%\Halliburton\iCem\DataMonitoring` is created by Setup and deleted in full on uninstall. |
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

Close iCem and the monitor before upgrading. Re-run the same installer to
repair program files. Later versions reuse saved paths and selected tasks.
Setup rejects lower numeric versions. All beta builds of 0.2.0 share the same
numeric version, so verify the filename and SHA-256 before running Setup.
To change destinations, uninstall the Inno package via Installed apps first.

## AddIn is mandatory

For an integrated build, omit `-ExternalAddin`. Unless `-AddinDirectory` is
provided, the builder compiles the unchanged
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
.\rust\tools\Build-WindowsRelease.ps1 -Version 0.2.0 -OrdinalProvider icu-26100 -AddinDirectory D:\Builds\net48-addin -OutputDirectory dist/rust/integrated-0.2.0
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

`release-manifest.json` (schema 2 for integrated builds, 3 for external builds)
records source commit, compiler, release/static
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

## GitHub builds and external AddIn

The [release workflow](../../.github/workflows/rust-windows-release.yml)
compares external AddIn inputs with their recorded Git revision. Setup checks
both external files before, during and after copying. Exit code 10 indicates
that the installed pair failed final validation. GitHub Actions permits
integrated builds only on the main branch of a private repository with an
`icem-sdk` Windows x64 runner or a verified manual `rust-addin-build` run.
See the [beta runbook](../../docs/release.md) for versioning and publication.
