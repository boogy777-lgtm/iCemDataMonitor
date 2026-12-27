# Windows installer: Rust applications + original net48 AddIn

Build on Windows x64 in PowerShell 7.6 (.NET 10), with Git, rustup, MSVC x64/Windows SDK,
.NET SDK 10 and the installed Halliburton iCem SDK. Rust is pinned by
`rust-toolchain.toml`; WiX/extensions use the existing 5.0.2 pin in
`shared/installer/.config/dotnet-tools.json`. No Linux application build is required.
Put this PowerShell executable first on PATH: differential tests launch `pwsh`
to run original net10 code; PowerShell 7.4/.NET 8 has incompatible BCL semantics.

From the repository root:

```powershell
pwsh -NoProfile -File .\rust\tools\Build-WindowsRelease.ps1 -Version 0.1.0
```

Interactive entry point: `dist/rust/iCemDataMonitor-rust-dev-0.1.0-windows-x64-Setup.exe`
and `.exe.sha256`. It embeds the MSI and lists both registered .NET and Rust MSI
families. Select a product and explicitly confirm removal to invoke that product's
own Windows Installer uninstaller; installation never removes another family silently.
The launcher re-enumerates the selected ProductCode before removal, waits for MSI,
reports failure/reboot results and refreshes the list. It does not erase user data
or change the installed product's own uninstall policy. .NET Framework 4.8 is required
by this small Windows launcher, not by the Rust applications.

Direct MSI: `dist/rust/iCemDataMonitor-rust-dev-0.1.0-windows-x64.msi` and
`.msi.sha256`. Direct MSI still blocks cross-family installation; use Setup.exe
for cross-family removal. Previously issued MSI files cannot gain this UI retroactively.
`shared/installer/tools/Build-WindowsSetup.ps1 -Msi PATH` wraps either family's MSI with the same launcher;
the embedded payload family is read from the MSI UpgradeCode, not a caller flag.
`shared/installer/tools/Test-WindowsSetup.ps1` validates removal targets, payload hash and the UI inventory
without uninstalling anything on the SDK workstation.

The two delivery pipelines are independent: `legacy-release` (`vX.Y.Z`) emits
the .NET MSI/Setup under `dist/legacy/`; `rust-windows-release` emits Rust MSI/Setup
under `dist/rust/` and uses `rust-vX.Y.Z` tags. Each Setup can explicitly remove
either registered family without building or embedding the other application's
payload. Neither installer silently takes ownership of the other family or of
third-party OPC registrations. Legacy application tests run only in `legacy-ci`;
they do not gate Rust CI or release. Shared immutable inputs, C# compatibility
oracles and the real net48 AddIn remain required for Rust where applicable.

A ZIP/checksum remains an internal verified build intermediate. `-OutputDirectory` selects
another output folder: relative paths are resolved from the repository root,
absolute paths are honored. The standalone `Build-WindowsMsi.ps1` defaults to
the supplied archive's directory and uses the same override rule. Existing
files/versions are not overwritten. Cargo `rust/target/` and .NET `bin/obj`
are build intermediates, not delivery folders.

## AddIn is mandatory

The builder first compiles the unchanged
`Burservis.iCem.DataMonitor/Burservis.iCem.DataMonitor.csproj` as Release x64,
.NET Framework 4.8, using its original vendor reference paths under
`C:\Program Files\Halliburton\iCem\Bin`. Every SDK reference must exist; absence
fails before the expensive Rust build. The previous legacy script's warning/skip
behavior is deliberately not used for a complete package. No SDK stubs are used.
Intermediate/output files go to an owned temporary folder; the .NET source/project
and original build script are not rewritten.

An SDK machine can prepare a bundle separately:

```powershell
.\rust\tools\Build-LegacyAddin.ps1 -OutputDirectory D:\Builds\net48-addin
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

## Audited MSI ownership (architecture v3.1)

See [the mechanism audit](../docs/INSTALLER_AUDIT.ru.md). Rust owns a small
`Product.wxs`; it no longer projects the entire legacy wizard/policy. The original
`gen-payload.ps1`, `gen-ui-bmps.ps1`, Burservis PNG and icon remain reused unchanged.
There is one inventory, not a second manually maintained MSI file list.

| Behavior | Rust MSI |
|---|---|
| Branding | Original Burservis logo, regenerated banner/dialog BMPs and original app icon; no post-build SQL patches |
| Runtime | `%ProgramData%\Halliburton\iCem\DataMonitoring` (`MONITORROOT`) |
| Registries | Original Host registry (3507 variables) under `templates/`; original emulator registry (140 variables) and other templates under `emulator/templates/`; launchers read role paths from manifest |
| AddIn | `[ICEMDIR]\Bin\Modules\Burservis.iCem.DataMonitor.dll`; provenance stays in runtime `addin/` |
| iCem path | Standard default in the directory wizard; explicit CLI/wizard ICEMDIR remains authoritative |
| In-use files | Native Restart Manager: graceful shutdown by default, explicit per-operation force checkbox for unresponsive file owners; no WMI/process-name kills; Cancel before execute leaves owners untouched, rollback cannot restore processes already closed by RM |
| Desktop/autostart | Opt-in, default OFF. Desktop targets Shell; installing user's HKCU Run targets Host `--autostart`; emulator never autostarts. Task Manager disable state is not erased |
| Replacement / N → N+1 | Separate stable Rust UpgradeCode and component GUID namespace; independent same-version ProductCodes replace transactionally, lower numeric versions are blocked; saved paths/options restored automatically |
| Uninstall | Removes only MSI-owned files/AddIn/options; preserves user-created config/data/logs. No recursive wipe |
| Registration | Visible in installed applications; standard MSI uninstall/repair |
| Legacy cutover | Registered legacy MSI detected with OnlyDetect blocks incoming installation; installed Rust maintenance/removal remains available; legacy is never automatically removed |

Repeat launching the same MSI repairs missing **and corrupt** owned files, with
saved runtime/AddIn paths and options. The maintenance wizard offers Repair and
shows the options page, including explicit force consent; silent repeated `/i`
also performs full repair. Explicit path/option properties override saved values.
`CREATEDESKTOPSHORTCUT=0 ADDAUTOSTART=0` disables the native option components;
subsequent launches preserve that choice. `MSIRMSHUTDOWN=1` is the silent equivalent
of the force checkbox; it is never saved. Restart Manager first requests graceful
closure, then can force unresponsive owners after native deadlines. User-created
config/data/logs are preserved. A reboot-required result is not a verified complete
installation; the release gate requires exit 0 and verifies the installed hashes.
No config or Data.dat is shipped/created by packaging. Legacy .NET MSI is separate
and retains its own install/uninstall policy; the new Setup wrapper does not
change historical MSI files or original .NET application behavior.

This remains a **Rust development candidate**, retaining `*-dev.exe` names.
Production cutover is not enabled merely by adding an installer. [Host E11](../docs/HOST_E11.ru.md) implements automatic Shell ensure, bounded startup,
CLI and copy-only configuration discovery/default creation. Invalid existing settings
remain intact and block startup with diagnostics. The MSI grants inherited
Users Modify on the canonical station directory, including relocated runtime installs, matching legacy. Supplied PowerShell
launchers remain optional. Hardware/UI/iCem acceptance stays open.

## Payload integrity

`windows-payload.json` schema 2 inventories Host, Shell, emulator and the OPC DA sidecar, original icons,
logo, launchers, canonical templates and mandatory AddIn mount. New runtime files
enter this inventory once. The unchanged legacy harvester receives a staged runtime
and a separate AddIn mount; its output must cover every file exactly once and
contain exactly one DLL in `Payload.Addin`. Manifest/source collisions, non-AMD64
EXEs, missing/extra/tampered files, absent/mismatched AddIn and escaping paths fail.

`release-manifest.json` schema 2 records source commit, compiler, release/static
CRT target, the explicitly selected `ordinal_identity_provider` and all payload
SHA256/size values. Unmarked older schema-2 archives remain readable without
guessing their provider. `Build-WindowsRelease.ps1 -OrdinalProvider icu-19045`
or `icu-26100` selects the same profile for the full test gate and the build;
the build host must match the selected measured provider. The binary does not
auto-switch for a different deployment machine. See
[provider policy](../docs/ORDINAL_PROVIDERS_2026-11-11.ru.md). ZIP staging/extraction is validated.
MSI is built with high CAB compression and warnings/validation errors fail the
build. No .NET10/WinAppSDK/WebView2 runtime payload is added; net48 belongs to the
original iCem process. Npcap/COM drivers remain external. Signing is not implemented.
Only owned temporary build directories are cleaned; unrelated bin/obj trees and
original assets are not deleted or regenerated in place.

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
   Legacy `vX.Y.Z` tags are separate. MSI limits are `255.255.65535`.
5. `publish: false` uploads an Actions artifact; `true` also creates a private-repo
   draft prerelease after all real release checks. It never merges PRs, retries
   mutations or replaces existing assets. Manual runs are serialized.

## Evidence: installer contracts versus real release

On PRs, the Windows `installer-contracts` job validates packaging and builds independent same-version, higher-version and test-only failing
MSIs with test runtime bytes (a Windows system EXE) and a synthetic managed DLL. It exercises
**native WiX authoring, original branding generation and Windows Installer**:
fresh wizard custom AddIn path and Cancel, install N, two mounts, shortcut/autostart targets, repeated repair of missing/corrupt files, saved preferences, graceful/explicit force file-owner shutdown with same-name foreign process isolation, independent same-version replacement, transaction failure after InstallExecute with restored prior hashes/registration/options/configuration, upgrade N+1, blocked downgrade,
then removal of owned resources while retaining unowned data. Default opt-out is also tested. It publishes logs, never a fixture MSI. This proves
installer mechanics, not an actual AddIn build or Rust runtime behavior.

The native wizard is also exercised through Windows UI Automation: checkbox
defaults, saved and explicit zero choices, force on/off, Back, live AddIn owner surviving Cancel with force checked, a repair that closes that owner with explicit UI force consent, maintenance Remove, and a repair
that commits opt-out, then reopens with it unchecked. UI uses null for unchecked;
only the execute sequence converts this to numeric zero. Force consent is never
saved. A registry-only MSI with the legacy UpgradeCode checks native family
detection, blocked incoming installation and available existing repair/removal.
Full UI also requires selecting “Close the applications and attempt to restart them”
and OK in the standard Files in Use dialog when it appears; the force checkbox
does not bypass that confirmation. Committed UI probes acknowledge only that
identified native dialog once, without accepting Ignore or reboot prompts.
Cancel is tested before execute; rollback cannot restore already closed processes. Interaction checks do not establish visual/DPI acceptance.

A manually requested real release additionally requires the real SDK-built AddIn,
full baseline/scaffold/Rust checks, optimized MSVC runtime binaries, extracted EXE
smoke checks and Chrome/theme contracts. The prior release attempt on `5d464d1`
failed before MSI creation in the unchanged Rust pipe rebind test; a separate full
Windows Rust CI passed that same head. That lifecycle race is recorded in PR #4,
not bypassed by packaging. SDK-backed release, visual wizard acceptance, iCem DLL
loading and production/offline/failure/running-process acceptance remain open. The new lifecycle fixture cases require a Windows run; test-only injected rollback is not production rollback evidence.

`shared/installer/tools/Test-WindowsSetupBuild.ps1` separately compiles both family launchers around
small TEST ONLY MSIs without building legacy applications or executing MSI.
It checks the exact embedded MSI/family, both removal policies, output/checksum,
no-overwrite, tamper and unsupported-family refusal. These are build/read-only
contracts, not evidence of real bidirectional uninstall, production cutover or a
turnkey OPC Setup. Existing OPC registrations on this VM are not modified.


For normal Host `--autostart`, the bundled `icem-opc-da-sidecar.exe` beside Host
is the default DA profile when the station's existing `opcda_on=1`. Explicit
`opcda_on=0` suppresses startup; a supplied `--opc-da-config` selects that profile
instead. A failed bundled DA startup is reported in the log and panel while other
services continue. An explicit profile still fails Host startup on error.
See [station startup and profiles](../docs/STATION_RECOVERY.ru.md). Development launches without `--autostart` still need
`--opc-da-config`. Installation itself does not start the sidecar or register
COM classes, proxy/stubs, OPCEnum or DCOM permissions.
Runtime class registration is not persistent discoverability or client acceptance;
the synchronous DA profile and its open gates are in [OPCDA_P7B](../docs/OPCDA_P7B.ru.md).
