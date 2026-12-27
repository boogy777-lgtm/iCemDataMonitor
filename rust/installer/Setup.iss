; The same installer is exercised with a separate product identity on CI.
#ifdef FixtureId
  ; Keep the key short enough that Setup does not hash its suffix.
  #define ProductId "iCemTest." + FixtureId
  #define StationDir "{app}\StationData"
#else
  #define ProductId "Burservis.iCemDataMonitor.Rust"
  #define StationDir "{commonappdata}\Halliburton\iCem\DataMonitoring"
#endif
#define AddIn "Burservis.iCem.DataMonitor.dll"

[Setup]
AppId={#ProductId}
AppName=iCem Data Monitor Rust Development
AppVersion={#ProductVersion}
VersionInfoVersion={#ProductVersion}.0
VersionInfoTextVersion={#ProductVersion}.0
AppPublisher=Burservis
DefaultDirName={autopf}\Burservis\iCem Data Monitor
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
WizardStyle=modern
SetupIconFile=payload\assets\iCemDataMonitor.ico
UninstallDisplayIcon={app}\assets\iCemDataMonitor.ico
Compression=lzma2
SolidCompression=yes
CloseApplications=yes
RestartApplications=no
UsePreviousTasks=yes
DisableProgramGroupPage=yes

[Languages]
Name: "en"; MessagesFile: "compiler:Default.isl"
Name: "ru"; MessagesFile: "compiler:Languages\Russian.isl"

[CustomMessages]
en.VendorDir=Select the iCem installation folder.
ru.VendorDir=Укажите папку установленной программы iCem.
en.AddInHint=Setup installs the AddIn in Bin\Modules inside this folder.
ru.AddInHint=Установщик поместит модуль AddIn в подпапку Bin\Modules.
en.Network=Modbus TCP interface
ru.Network=Сетевой интерфейс Modbus TCP
en.NetworkHint=For external clients, enter the IPv4 address of this station's network adapter. Leave blank for local access. The port comes from config.ini. Setup does not change firewall rules.
ru.NetworkHint=Для внешних клиентов укажите IPv4 сетевой карты этой станции. Для локального доступа оставьте поле пустым. Порт задаётся в config.ini. Установщик сохраняет действующие правила брандмауэра.
en.Address=Station IPv4 address
ru.Address=IPv4-адрес станции
en.BadAddress=Enter a single valid IPv4 address of this station or leave the field blank.
ru.BadAddress=Укажите один IPv4-адрес этой станции или оставьте поле пустым.
en.StartHost=Start Host when the current user signs in
ru.StartHost=Запускать Host при входе текущего пользователя
en.PreviousMsi=Remove the previous Data Monitor MSI through Installed apps before installing this version.
ru.PreviousMsi=Сначала удалите предыдущий MSI-пакет Data Monitor в разделе «Установленные приложения».
en.Conflict=An existing AddIn or program file is not owned by this installation. Check the selected folders.
ru.Conflict=В выбранных папках уже есть файлы другой установки. Проверьте путь к программе и модулю AddIn.
en.Move=To move the application or AddIn, uninstall the current version first.
ru.Move=Для переноса приложения или AddIn в другую папку сначала удалите установленную версию.
en.Older=The installed version is newer or its version could not be verified.
ru.Older=Установлена более новая версия или не удалось проверить номер версии.

[Dirs]
Name: "{#StationDir}"; Permissions: users-modify; Flags: uninsneveruninstall

[Files]
#include "Payload.iss"

[INI]
Filename: "{app}\station-network.ini"; Section: "Modbus"; Key: "Address"; String: "{code:GetModbusIP}"

[UninstallDelete]
Type: files; Name: "{app}\station-network.ini"

#ifndef FixtureId
[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; Flags: unchecked
Name: "autostart"; Description: "{cm:StartHost}"; Flags: unchecked

[Icons]
Name: "{commonprograms}\iCem Data Monitor"; Filename: "{app}\icem-shell-dev.exe"; WorkingDir: "{app}"; IconFilename: "{app}\assets\iCemDataMonitor.ico"
Name: "{userdesktop}\iCem Data Monitor"; Filename: "{app}\icem-shell-dev.exe"; WorkingDir: "{app}"; IconFilename: "{app}\assets\iCemDataMonitor.ico"; Tasks: desktopicon

[InstallDelete]
Type: files; Name: "{userdesktop}\iCem Data Monitor.lnk"; Tasks: not desktopicon; Check: HadDesktopIcon

[Registry]
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "iCemDataMonitorHost"; ValueData: """{app}\icem-host-dev.exe"" --autostart"; Tasks: autostart; Flags: uninsdeletevalue
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueName: "iCemDataMonitorHost"; Tasks: not autostart; Check: OwnsRunValue; Flags: deletevalue
#endif

[Code]
const
  UninstallKey = 'Software\Microsoft\Windows\CurrentVersion\Uninstall\{#ProductId}_is1';
var
  VendorPage: TInputDirWizardPage;
  NetworkPage: TInputQueryWizardPage;

function GetIcemDir(Param: String): String;
begin
  Result := RemoveBackslashUnlessRoot(Trim(VendorPage.Values[0]));
end;

function GetModbusIP(Param: String): String;
begin
  Result := Trim(NetworkPage.Values[0]);
  if Result = '' then Result := '127.0.0.1';
end;

function ValidAddress: Boolean;
var
  Parts: TArrayOfString;
  N, I: Integer;
begin
  Result := False;
  Parts := StringSplit(GetModbusIP(''), ['.'], stAll);
  if GetArrayLength(Parts) <> 4 then Exit;
  for I := 0 to 3 do begin
    N := StrToIntDef(Parts[I], -1);
    if (N < 0) or (N > 255) or (IntToStr(N) <> Parts[I]) then Exit;
    if (I = 0) and ((N = 0) or (N > 223)) then Exit;
  end;
  Result := True;
end;

procedure InitializeWizard;
var
  Previous: String;
begin
  VendorPage := CreateInputDirPage(wpSelectDir, 'iCem', CustomMessage('VendorDir'),
    CustomMessage('AddInHint'), False, '');
  VendorPage.Add('iCem');
  Previous := GetPreviousData('ICEMDIR', ExpandConstant('{autopf}\Halliburton\iCem'));
  VendorPage.Values[0] := ExpandConstant('{param:ICEMDIR|' + Previous + '}');
  NetworkPage := CreateInputQueryPage(VendorPage.ID, 'Modbus TCP',
    CustomMessage('Network'), CustomMessage('NetworkHint'));
  NetworkPage.Add(CustomMessage('Address'), False);
  Previous := GetPreviousData('MODBUSIP', '');
  NetworkPage.Values[0] := ExpandConstant('{param:MODBUSIP|' + Previous + '}');
end;

procedure RegisterPreviousData(PreviousDataKey: Integer);
begin
  SetPreviousData(PreviousDataKey, 'AppDir', RemoveBackslashUnlessRoot(WizardDirValue));
  SetPreviousData(PreviousDataKey, 'ICEMDIR', GetIcemDir(''));
  SetPreviousData(PreviousDataKey, 'MODBUSIP', Trim(NetworkPage.Values[0]));
#ifndef FixtureId
  SetPreviousData(PreviousDataKey, 'Desktop', IntToStr(Ord(WizardIsTaskSelected('desktopicon'))));
#endif
end;

#ifndef FixtureId
function HadDesktopIcon: Boolean;
begin
  Result := GetPreviousData('Desktop', '0') = '1';
end;

function OwnsRunValue: Boolean;
var
  Command: String;
begin
  Result := RegQueryStringValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Run',
    'iCemDataMonitorHost', Command) and
    (CompareText(Command, ExpandConstant('"{app}\icem-host-dev.exe" --autostart')) = 0);
end;
#endif

function PreviousMsi: Boolean;
begin
  Result := IsMsiProductInstalled('{34A0FD7C-EBD5-4E28-BA96-AE6575896F32}', 0) or
            IsMsiProductInstalled('{7DDC9268-182F-432C-AD9A-E61BBC967F1A}', 0);
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Current, SavedApp, SavedVendor, App: String;
  InstalledVersion, IncomingVersion: Int64;
begin
  Result := '';
  App := RemoveBackslashUnlessRoot(WizardDirValue);
  if not ValidAddress then begin
    Log('Invalid Modbus address');
    Result := CustomMessage('BadAddress');
  end else if PreviousMsi then begin
    Result := CustomMessage('PreviousMsi');
  end else if RegKeyExists(HKLM64, UninstallKey) then begin
    SavedApp := GetPreviousData('AppDir', '');
    SavedVendor := GetPreviousData('ICEMDIR', '');
    if not RegQueryStringValue(HKLM64, UninstallKey, 'DisplayVersion', Current) or
       not StrToVersion(Current, InstalledVersion) or
       not StrToVersion('{#ProductVersion}', IncomingVersion) or
       (ComparePackedVersion(InstalledVersion, IncomingVersion) > 0) then begin
      Log('Downgrade blocked');
      Result := CustomMessage('Older');
    end else if (CompareText(SavedVendor, GetIcemDir('')) <> 0) or
                (CompareText(SavedApp, App) <> 0) then
      Result := CustomMessage('Move');
  end else if FileExists(AddBackslash(GetIcemDir('')) + 'Bin\Modules\{#AddIn}') or
              FileExists(AddBackslash(App) + 'station-network.ini') or
              FileExists(AddBackslash(App) + 'icem-host-dev.exe') then begin
    Log('Existing AddIn or runtime file');
    Result := CustomMessage('Conflict');
  end;
end;
