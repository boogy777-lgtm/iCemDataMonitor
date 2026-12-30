iCem Data Monitor - Rust development candidate, Windows x64

The Rust Host, Shell and independent emulator require an original net48 AddIn
for live iCem data. For external Setup, retain the original DLL and addin-manifest.json
in the addin folder beside Setup for repair. Integrated Setup embeds both files.
This is a test build. Keep the installed EXEs/assets/templates together.

Applications: %ProgramFiles%\Burservis\iCem Data Monitor
Station data: %ProgramData%\Halliburton\iCem\DataMonitoring
AddIn: selected iCem folder\Bin\Modules\Burservis.iCem.DataMonitor.dll

Close iCem, Host, Shell and the emulator before maintenance. Run Setup as
administrator. Setup creates missing folders and replaces existing program
files. It removes C# Data Monitor MSI packages automatically, including
hidden packages. Remove a historical Rust MSI separately if present.

DATA DELETION IS PERMANENT. Migration from C# MSI, replacement of an AddIn
without Inno registration and full removal through Installed apps delete the
entire station data directory, including configuration, Data.dat, captures
and logs. They also clear the current user's dashboard selection and old
emulator settings. No backups are made. Uninstall removes the installed
AddIn and manifest without requiring the original distribution.

On a new station only OPC UA starts. Use opc.tcp://HOSTNAME:4840/ with
Anonymous and None. Any reachable client can read, subscribe and temporarily
write typed values under Objects / Bus / varN without authentication or encryption.
New successful MMF captures restore values. The station does not write to MMF.
Enable other protocols in Shell. When saving is enabled, Host keeps UA, DA and
MQTT choices in config.protocols.json beside config.ini.
MQTT publishes to a local broker on 1883, topic icem/state.
Web changes take effect after Host restart. No client IP list is required.

When modbus_on=1, Host listens on all station IPv4 interfaces using
modbus_port from config.ini (default 502). No IP setup or client list is
required. Firewall rules stay unchanged. Local and external clients can
use FC03, FC04, FC06 and FC16.
Writes affect only the shared mirror. A fresh scan overwrites active zones.
Inactive zones and spare registers can retain values. No write reaches MMF.

Optional PowerShell 7.4+ launchers:
  .\Start-Host.ps1   (optional: -StationConfig 'C:\path\to\config.ini')
  .\Start-Shell.ps1
  .\Start-Emulator.ps1

Open the desktop shortcut or icem-shell-dev.exe. Shell starts an absent Host
once and waits up to 30 seconds. Existing Host is reused. Missing config.ini is
created with standard defaults; legacy station.ini is copied without deletion.
Invalid existing configuration is preserved and reported; correct it before
restarting. Repair restores program files and preserves your settings.
Shell uses the local Windows pipe independently of Web. The original AddIn owns Data.dat in the iCem process.
The emulator remains independent and fresh COM/LAN streams default OFF.
No live config, Data.dat or proprietary SDK DLL is shipped.

The optional desktop shortcut targets Shell. The optional autostart entry targets
Host --autostart, never the emulator. Host creates missing config after acquiring its existing singleton.
Use the same paths when repairing a registered Rust Inno installation.
Numeric version downgrades are blocked. Beta revisions share the same numeric
version, so use the latest beta for repairs. Removal via Installed apps keeps station configuration, data and logs.

Rust/.NET SDK is not needed to run Rust EXEs. The AddIn uses the .NET Framework
runtime of the original iCem application. Npcap/COM drivers remain external.
No .NET10/WinAppSDK/WebView2 runtime is bundled. Manifest hashes establish file
integrity and source traceability, not Authenticode signing or functional parity.
Hardware, MMF/ACL, Explorer/GPU/DPI/IME, visual and production cutover acceptance
remain separate gates.


OPC DA is off by default. When enabled Host starts icem-opc-da-sidecar.exe.
DA2 supports known ItemIDs, callbacks and synchronous writes to the DA mirror.
Inno maps the existing iCem.Rust.ReadOnlyDA.1 ProgID to the x64 CLSID for
clients of the running server. A conflicting third-party identity is preserved.
No server-side Browse or asynchronous writes. OPC Foundation proxy/stubs,
OPCEnum and DCOM permissions remain separate Windows prerequisites.
