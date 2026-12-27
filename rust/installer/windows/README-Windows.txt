iCem Data Monitor - Rust development candidate, Windows x64

This Inno Setup package contains the Rust Host, Shell, independent emulator and the original
.NET Framework 4.8 Burservis.iCem.DataMonitor AddIn DLL. It is not yet a proven
production replacement. Keep the installed EXEs/assets/templates together.

Applications: %ProgramFiles%\Burservis\iCem Data Monitor
Station data: %ProgramData%\Halliburton\iCem\DataMonitoring
AddIn: selected iCem folder\Bin\Modules\Burservis.iCem.DataMonitor.dll
Remove any previous Data Monitor MSI before installing this version.

For external Modbus TCP clients, enter the IPv4 address of the station's
network adapter in Setup, or pass /MODBUSIP=192.0.2.15 using the actual address.
Setup stores this in station-network.ini beside Host. Blank selects localhost.
The station config.ini supplies modbus_on and modbus_port (default 502).
An explicit --bind IP:PORT overrides the installed setting. Firewall rules stay
unchanged. Both local and LAN clients can use FC03, FC04, FC06 and FC16.
Writes affect only the shared mirror. A fresh scan overwrites active zones.
Inactive zones and spare registers can retain values. No write reaches MMF.

Optional PowerShell 7.4+ launchers:
  .\Start-Host.ps1   (optional: -StationConfig 'C:\path\to\config.ini')
  .\Start-Shell.ps1 -WebPort 8090
  .\Start-Emulator.ps1

Open the desktop shortcut or icem-shell-dev.exe. Shell starts an absent Host
once and waits up to 30 seconds. Existing Host is reused. Missing config.ini is
created with standard defaults; legacy station.ini is copied without deletion.
Invalid existing configuration is preserved and reported; correct it before
restarting. Repair restores program files and preserves your settings.
Shell reads the configured web_port unless explicitly overridden. The original AddIn owns Data.dat in the iCem process.
The emulator remains independent and fresh COM/LAN streams default OFF.
No live config, Data.dat or proprietary SDK DLL is shipped.

The optional desktop shortcut targets Shell. The optional autostart entry targets
Host --autostart, never the emulator. Host creates missing config after acquiring its existing singleton.
Close iCem and the monitor before maintenance. Rerun Setup to repair or change
the interface. Saved paths and options are reused on upgrade. Earlier versions
are blocked. Removal via Installed apps keeps station configuration, data and logs.

Rust/.NET SDK is not needed to run Rust EXEs. The AddIn uses the .NET Framework
runtime of the original iCem application. Npcap/COM drivers remain external.
No .NET10/WinAppSDK/WebView2 runtime is bundled. Manifest hashes establish file
integrity and source traceability, not Authenticode signing or functional parity.
Hardware, MMF/ACL, Explorer/GPU/DPI/IME, visual and production cutover acceptance
remain separate gates.


OPC DA synchronous read profile: icem-opc-da-sidecar.exe is included beside Host.
Normal --autostart tries it when the existing station opcda_on=1; explicit 0
suppresses startup. --opc-da-config FILE selects an explicit profile. Development
launches without --autostart still require that option. An unavailable bundled sidecar is reported in
the log and panel. An explicit DA profile still fails Host startup on error. Installation does not register COM
classes, OPC Foundation proxy/stubs, OPCEnum or DCOM permissions. Runtime class
registration is not persistent discoverability; Windows COM/client acceptance
remains open and this is a development profile.
