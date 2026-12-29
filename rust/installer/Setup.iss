; The same installer is exercised with a separate product identity on CI.
#ifdef FixtureId
  ; Keep the key short enough that Setup does not hash its suffix.
  #define ProductId "iCemTest." + FixtureId
  #define StationDir "{app}\StationData"
  #define DaProgId "iCem." + FixtureId
  #define DaClassId "{" + Copy(FixtureId, 1, 8) + "-" + Copy(FixtureId, 9, 4) + "-" + Copy(FixtureId, 13, 4) + "-" + Copy(FixtureId, 17, 4) + "-" + Copy(FixtureId, 21, 12) + "}"
  #define LegacyUpgradeCode "{10000001" + Copy(DaClassId, 10, 29)
  #define RustUpgradeCode "{10000002" + Copy(DaClassId, 10, 29)
#else
  #define ProductId "Burservis.iCemDataMonitor.Rust"
  #define LegacyUpgradeCode "{34A0FD7C-EBD5-4E28-BA96-AE6575896F32}"
  #define RustUpgradeCode "{7DDC9268-182F-432C-AD9A-E61BBC967F1A}"
  ; Test-WindowsInno checks these against icem-opc-da-codec.
  #define DaProgId "iCem.Rust.ReadOnlyDA.1"
  #define DaClassId "{C69B6B01-878C-4927-8CC0-C6BA26C4B71A}"
  #define StationDir "{commonappdata}\Halliburton\iCem\DataMonitoring"
#endif
#define AddIn "Burservis.iCem.DataMonitor.dll"
#ifdef ExternalAddin
  #define AddinManifest "addin-manifest.json"
#endif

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
en.StartHost=Start Host when the current user signs in
ru.StartHost=Запускать Host при входе текущего пользователя
en.PreviousMsi=An earlier Data Monitor MSI is registered. Back up station data and close iCem and Data Monitor. To remove the previous version, run each command below as administrator and restart Setup.
ru.PreviousMsi=Обнаружена прежняя версия Data Monitor (MSI). Сохраните копию данных станции и закройте iCem и Data Monitor. Для удаления прежней версии выполните каждую команду от имени администратора и снова запустите установщик.
en.MsiError=Cannot check previous Data Monitor installations. Windows Installer error %1.
ru.MsiError=Не удалось проверить предыдущие установки Data Monitor. Код ошибки Windows Installer %1.
en.BadIcemDir=Select the iCem installation folder containing Bin\iCem.exe and Bin\Halliburton.iCem.dll.
ru.BadIcemDir=Укажите папку установленной программы iCem, в которой есть файлы Bin\iCem.exe и Bin\Halliburton.iCem.dll.
en.Conflict=An existing AddIn or program file is not owned by this installation. Check the selected folders.
ru.Conflict=В выбранных папках уже есть файлы другой установки. Проверьте путь к программе и модулю AddIn.
en.Move=To move the application or AddIn, uninstall the current version first.
ru.Move=Для переноса приложения или AddIn в другую папку сначала удалите установленную версию.
en.Older=The installed version is newer or its version could not be verified.
ru.Older=Установлена более новая версия или не удалось проверить номер версии.
#ifdef ExternalAddin
en.BadBundle=Place the original {#AddIn} and {#AddinManifest} in the addin folder beside Setup. A file is missing, unreadable or has the wrong checksum.
ru.BadBundle=Поместите исходные файлы {#AddIn} и {#AddinManifest} в папку addin рядом с установщиком. Файл отсутствует, недоступен или имеет неверную контрольную сумму.
en.BadInstall=AddIn installation is incomplete. Close iCem, check both source files and run Setup again to repair it.
ru.BadInstall=Установка AddIn не завершена. Закройте iCem, проверьте оба исходных файла и повторно запустите установщик для восстановления.
#endif

[Dirs]
Name: "{#StationDir}"; Permissions: users-modify; Flags: uninsneveruninstall

[Files]
#ifdef ExternalAddin
; Hash verifies the bytes as Setup copies each file. ExternalSize only gives progress information.
Source: "{src}\addin\{#AddIn}"; DestDir: "{code:GetIcemDir}\Bin\Modules"; ExternalSize: {#AddinBytes}; Hash: "{#AddinHash}"; Flags: external ignoreversion
Source: "{src}\addin\{#AddinManifest}"; DestDir: "{app}\addin"; Hash: "{#AddinManifestHash}"; Flags: external ignoreversion
#endif
#include "Payload.iss"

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

; Identity only. Class activation remains under the running Host's control.
; Uninstall checks the owner and each current value before cleanup.
[Registry]
Root: HKLM64; Subkey: "Software\Classes\{#DaProgId}"; ValueType: string; ValueName: "iCemInstaller"; ValueData: "{#ProductId}"; Check: InstallDaIdentity; Flags: createvalueifdoesntexist
Root: HKLM64; Subkey: "Software\Classes\CLSID\{code:DaGuid}"; ValueType: string; ValueName: "iCemInstaller"; ValueData: "{#ProductId}"; Check: InstallDaIdentity; Flags: createvalueifdoesntexist
Root: HKLM64; Subkey: "Software\Classes\{#DaProgId}\CLSID"; ValueType: string; ValueName: ""; ValueData: "{code:DaGuid}"; Check: InstallDaIdentity; Flags: createvalueifdoesntexist
Root: HKLM64; Subkey: "Software\Classes\CLSID\{code:DaGuid}\ProgID"; ValueType: string; ValueName: ""; ValueData: "{#DaProgId}"; Check: InstallDaIdentity; Flags: createvalueifdoesntexist

[Code]
const
  DaProgKey = 'Software\Classes\{#DaProgId}';
  DaClassKey = 'Software\Classes\CLSID\{#DaClassId}';
  UninstallKey = 'Software\Microsoft\Windows\CurrentVersion\Uninstall\{#ProductId}_is1';
var
  VendorPage: TInputDirWizardPage;
  DaAvailable: Boolean;

function DaGuid(Param: String): String;
begin
  Result := '{#DaClassId}';
end;

function OwnsDaKey(const Key: String): Boolean;
var
  Owner: String;
begin
  Result := RegQueryStringValue(HKLM64, Key, 'iCemInstaller', Owner) and
            (Owner = '{#ProductId}');
end;

function CanMapDa(const Key, Child, Expected: String): Boolean;
var
  Value: String;
begin
  Result := not RegKeyExists(HKLM64, Key) or
    (OwnsDaKey(Key) and
      (not RegValueExists(HKLM64, Key + Child, '') or
        (RegQueryStringValue(HKLM64, Key + Child, '', Value) and
          (CompareText(Value, Expected) = 0))));
end;

function InstallDaIdentity: Boolean;
begin
  Result := DaAvailable;
end;

procedure RemoveDaMapping(const Key, Child, Expected: String);
var
  Value: String;
begin
  if not OwnsDaKey(Key) then exit;
  if RegQueryStringValue(HKLM64, Key + Child, '', Value) and
     (CompareText(Value, Expected) = 0) then
    RegDeleteValue(HKLM64, Key + Child, '');
  RegDeleteKeyIfEmpty(HKLM64, Key + Child);
  RegDeleteValue(HKLM64, Key, 'iCemInstaller');
  RegDeleteKeyIfEmpty(HKLM64, Key);
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep = usUninstall then begin
    RemoveDaMapping(DaProgKey, '\CLSID', '{#DaClassId}');
    RemoveDaMapping(DaClassKey, '\ProgID', '{#DaProgId}');
  end;
end;

function GetIcemDir(Param: String): String;
begin
  Result := RemoveBackslashUnlessRoot(Trim(VendorPage.Values[0]));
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
end;

procedure RegisterPreviousData(PreviousDataKey: Integer);
begin
  SetPreviousData(PreviousDataKey, 'AppDir', RemoveBackslashUnlessRoot(WizardDirValue));
  SetPreviousData(PreviousDataKey, 'ICEMDIR', GetIcemDir(''));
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

// Query by UpgradeCode even when the previous MSI is hidden from Installed apps.
function MsiEnumRelatedProducts(UpgradeCode: String; Reserved, Index: Cardinal;
  ProductCode: String): Cardinal;
  external 'MsiEnumRelatedProductsW@msi.dll stdcall setuponly';

function ListMsiProducts(const UpgradeCode: String; var Commands: String): Cardinal;
var
  Index: Cardinal;
  ProductCode: String;
begin
  Index := 0;
  repeat
    // Windows Installer returns 38 UTF-16 characters followed by a terminator.
    SetLength(ProductCode, 39);
    Result := MsiEnumRelatedProducts(Uppercase(UpgradeCode), 0, Index, ProductCode);
    if Result = 259 then begin  // ERROR_NO_MORE_ITEMS
      Result := 0;
      exit;
    end;
    if Result <> 0 then exit;
    Commands := Commands + #13#10 + 'msiexec.exe /x ' + Copy(ProductCode, 1, 38);
    Index := Index + 1;
  until False;
end;

function CheckPreviousMsi: String;
var
  Commands: String;
  Status: Cardinal;
begin
  Commands := '';
  Status := ListMsiProducts('{#LegacyUpgradeCode}', Commands);
  if Status = 0 then Status := ListMsiProducts('{#RustUpgradeCode}', Commands);
  if Status <> 0 then
    Result := FmtMessage(CustomMessage('MsiError'), [IntToStr(Status)])
  else if Commands <> '' then
    Result := CustomMessage('PreviousMsi') + Commands
  else
    Result := '';
  if Result <> '' then Log(Result);
end;

function ValidIcemDir: Boolean;
var
  Bin: String;
  Size: Int64;
begin
  Bin := AddBackslash(GetIcemDir('')) + 'Bin\';
  Result := FileSize64(Bin + 'iCem.exe', Size) and (Size > 0) and
            FileSize64(Bin + 'Halliburton.iCem.dll', Size) and (Size > 0);
end;

#ifdef ExternalAddin
function ValidAddinPair(const DllDir, ManifestDir: String): Boolean;
var
  DllPath, ManifestPath: String;
  Size: Int64;
begin
  Result := False;
  DllPath := AddBackslash(DllDir) + '{#AddIn}';
  ManifestPath := AddBackslash(ManifestDir) + '{#AddinManifest}';
  try
    if not FileSize64(DllPath, Size) or (Size <> {#AddinBytes}) then exit;
    if not FileSize64(ManifestPath, Size) or (Size <= 0) or (Size > 1048576) then exit;
    Result := (CompareText(GetSHA256OfFile(DllPath), '{#AddinHash}') = 0) and
              (CompareText(GetSHA256OfFile(ManifestPath), '{#AddinManifestHash}') = 0);
  except
    Log('Cannot check external AddIn files: ' + GetExceptionMessage);
  end;
end;

// Inno allows interactive users to skip a failed copy. Never report that as success.
function GetCustomSetupExitCode: Integer;
begin
  Result := 0;
  if not ValidAddinPair(AddBackslash(GetIcemDir('')) + 'Bin\Modules', ExpandConstant('{app}\addin')) then begin
    Result := 10;
    Log('Installed AddIn verification failed');
    SuppressibleMsgBox(CustomMessage('BadInstall'), mbError, MB_OK, IDOK);
  end;
end;
#endif

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Current, SavedApp, SavedVendor, App: String;
  InstalledVersion, IncomingVersion: Int64;
begin
  Result := CheckPreviousMsi;
  if Result <> '' then exit;
  if not ValidIcemDir then begin
    Result := CustomMessage('BadIcemDir');
    Log('Invalid iCem directory: ' + GetIcemDir('') + '. ' + Result);
    exit;
  end;
  App := RemoveBackslashUnlessRoot(WizardDirValue);
  DaAvailable := CanMapDa(DaProgKey, '\CLSID', '{#DaClassId}') and
                 CanMapDa(DaClassKey, '\ProgID', '{#DaProgId}');
  if not DaAvailable then
    Log('OPC DA identity conflict. Keeping existing registry entries.');
  if RegKeyExists(HKLM64, UninstallKey) then begin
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
              FileExists(AddBackslash(App) + 'icem-host-dev.exe') then begin
    Log('Existing AddIn or runtime file');
    Result := CustomMessage('Conflict');
  end;
#ifdef ExternalAddin
  if Result = '' then begin
    if not ValidAddinPair(ExpandConstant('{src}\addin'), ExpandConstant('{src}\addin')) then begin
      Log('External AddIn verification failed');
      Result := CustomMessage('BadBundle');
    end;
  end;
#endif
end;
