; The same installer is exercised with a separate product identity on CI.
#ifdef FixtureId
  ; Keep the key short enough that Setup does not hash its suffix.
  #define ProductId "iCemTest." + FixtureId
  #define StationDir "{app}\StationData"
  #define PanelFile "{app}\UserData\native-dashboard-selection.json"
  #define EmulatorFile "{app}\EmulatorData\settings.xml"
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
  #define PanelFile "{localappdata}\iCemDataMonitor\native-dashboard-selection.json"
  #define EmulatorFile "{localappdata}\Halliburton\iCem\iCemEmule\settings.xml"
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
SetupMutex=Global\{#ProductId}.Setup
#ifndef FixtureId
AppMutex=Global\iCemDataMonitorHost_v1,Global\iCemDataMonitorTray_v1,Global\iCemEmulator_v1
#endif
DisableProgramGroupPage=yes

[Languages]
Name: "en"; MessagesFile: "compiler:Default.isl"
Name: "ru"; MessagesFile: "compiler:Languages\Russian.isl"

[CustomMessages]
en.VendorDir=Choose the current or future iCem installation folder.
ru.VendorDir=Укажите существующую или будущую папку iCem.
en.AddInHint=Setup creates Bin\Modules if needed. Removing C# Data Monitor or replacing an unregistered AddIn permanently deletes Data Monitor settings, data and logs.
ru.AddInHint=Установщик создаст Bin\Modules при необходимости. При удалении версии C# или замене незарегистрированного AddIn настройки, данные и журналы Data Monitor удаляются безвозвратно.
en.StartHost=Start Host when the current user signs in
ru.StartHost=Запускать Host при входе текущего пользователя
en.PreviousMsi=An earlier Rust MSI is registered. Remove the following Rust package before running Setup again.
ru.PreviousMsi=Установлен прежний MSI Rust. Перед повторным запуском удалите следующий пакет Rust.
en.MsiError=Cannot check previous installations. Windows Installer error %1.
ru.MsiError=Не удалось проверить предыдущие установки. Код Windows Installer %1.
en.MsiRemoveError=Could not complete C# MSI removal %1 (code %2). Restart Windows for code 3010 or 1641 and rerun Setup.
ru.MsiRemoveError=Удаление MSI C# %1 не завершено. Код %2. Для кодов 3010 и 1641 перезагрузите Windows и повторите установку.
en.MsiStillInstalled=C# MSI %1 is still registered.
ru.MsiStillInstalled=MSI C# %1 остался зарегистрирован.
en.CannotSave=Cannot read or save %1. Check permissions, available space and directory links.
ru.CannotSave=Не удаётся прочитать или сохранить %1. Проверьте права, свободное место и ссылки в каталогах.
en.UnsafePath=Cannot clean up %1. Check for directory links or invalid paths.
ru.UnsafePath=Не удалось очистить %1. Проверьте путь и ссылки на другие каталоги.
en.CannotRemove=Failed to delete %1. Close applications using the files and retry.
ru.CannotRemove=Не удалось удалить %1. Закройте программы, использующие файлы, и повторите операцию.
en.Busy=Close iCem and Data Monitor, then retry. Cannot open %1 exclusively.
ru.Busy=Закройте iCem и Data Monitor и повторите операцию. Файл занят или недоступен для записи. %1
en.BadIcemDir=Enter a full path for iCem.
ru.BadIcemDir=Укажите полный путь к каталогу iCem.
en.BadInstall=Installed file is missing or invalid. Run Setup again to repair %1.
ru.BadInstall=Файл отсутствует или повреждён. Повторите установку для восстановления %1.
en.Move=To move the application or AddIn, uninstall the current version first.
ru.Move=Для переноса приложения или AddIn в другую папку сначала удалите установленную версию.
en.Older=The installed version is newer or its version could not be verified.
ru.Older=Установлена более новая версия или не удалось проверить номер версии.
#ifdef ExternalAddin
en.BadBundle=Place the original {#AddIn} and {#AddinManifest} in the addin folder beside Setup. A file is missing, unreadable or has the wrong checksum.
ru.BadBundle=Поместите исходные файлы {#AddIn} и {#AddinManifest} в папку addin рядом с установщиком. Файл отсутствует, недоступен или имеет неверную контрольную сумму.
#endif

[Dirs]
Name: "{#StationDir}"; Permissions: users-modify

[Files]
#ifdef ExternalAddin
; Hash verifies the bytes as Setup copies each file. ExternalSize only gives progress information.
Source: "{src}\addin\{#AddIn}"; DestDir: "{code:GetIcemDir}\Bin\Modules"; ExternalSize: {#AddinBytes}; Hash: "{#AddinHash}"; Flags: external ignoreversion overwritereadonly uninsremovereadonly
Source: "{src}\addin\{#AddinManifest}"; DestDir: "{app}\addin"; Hash: "{#AddinManifestHash}"; Flags: external ignoreversion overwritereadonly uninsremovereadonly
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
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "iCemDataMonitorHost"; ValueData: """{app}\icem-host-dev.exe"" --autostart"; Tasks: autostart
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

function GetIcemDir(Param: String): String;
begin
  Result := RemoveBackslashUnlessRoot(Trim(VendorPage.Values[0]));
end;

procedure InitializeWizard;
var
  Previous, DefaultIcem: String;
begin
  VendorPage := CreateInputDirPage(wpSelectDir, 'iCem', CustomMessage('VendorDir'),
    CustomMessage('AddInHint'), False, '');
  VendorPage.Add('iCem');
  DefaultIcem := ExpandConstant('{autopf}\Halliburton\iCem');
#ifndef FixtureId
  if RegQueryStringValue(HKLM64, 'Software\Burservis\iCemDataMonitor\Installer',
                         'IcemDirectory', Previous) and (Previous <> '') then
    DefaultIcem := Previous;
#endif
  Previous := GetPreviousData('ICEMDIR', DefaultIcem);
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

#include "LegacyMigration.iss"

#ifdef ExternalAddin
function ValidAddinPair(const Source: String): Boolean;
var
  DllPath, ManifestPath: String;
  Size: Int64;
begin
  Result := False;
  DllPath := AddBackslash(Source) + '{#AddIn}';
  ManifestPath := AddBackslash(Source) + '{#AddinManifest}';
  try
    if not FileSize64(DllPath, Size) or (Size <> {#AddinBytes}) then exit;
    if not FileSize64(ManifestPath, Size) or (Size <= 0) or (Size > 1048576) then exit;
    Result := (CompareText(GetSHA256OfFile(DllPath), '{#AddinHash}') = 0) and
              (CompareText(GetSHA256OfFile(ManifestPath), '{#AddinManifestHash}') = 0);
  except
    Log('Cannot check external AddIn files: ' + GetExceptionMessage);
  end;
end;
#endif

// InitializeUninstall only inspects files. Delete data after the user confirms.
procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep = usUninstall then begin
    StationData(True);
#ifndef FixtureId
    if OwnsRunValue then
      RegDeleteValue(HKCU, 'Software\Microsoft\Windows\CurrentVersion\Run', 'iCemDataMonitorHost');
#endif
    RemoveDaMapping(DaProgKey, '\CLSID', '{#DaClassId}');
    RemoveDaMapping(DaClassKey, '\ProgID', '{#DaProgId}');
  end;
end;

function ModuleDir(const Icem: String): String;
begin
  Result := AddBackslash(Icem) + 'Bin\Modules';
end;

// The same inventory covers external and integrated packages, including skipped copies.
function GetCustomSetupExitCode: Integer;
begin
  Result := 0;
  try
    CheckInventory(ExpandConstant('{app}'), ModuleDir(GetIcemDir('')), True);
  except
    Result := 10;
    Log('Installed payload verification failed: ' + GetExceptionMessage);
    SuppressibleMsgBox(GetExceptionMessage, mbError, MB_OK, IDOK);
  end;
end;

procedure OutsideStation(const Path: String);
var
  Station: String;
begin
  Station := Lowercase(AddBackslash(ExpandConstant('{#StationDir}')));
  if Pos(Station, Lowercase(AddBackslash(ExpandFileName(Path)))) = 1 then
    UnsafePath(Path);
end;

function InitializeUninstall: Boolean;
var
  Icem: String;
begin
  Result := False;
  try
    Icem := GetPreviousData('ICEMDIR', '');
    if Icem = '' then RaiseException(CustomMessage('BadIcemDir'));
    OutsideStation(ExpandConstant('{app}'));
    OutsideStation(Icem);
    CheckInventory(ExpandConstant('{app}'), ModuleDir(Icem), False);
    StationData(False);
    Result := True;
  except
    Log('Uninstall preflight failed: ' + GetExceptionMessage);
    SuppressibleMsgBox(GetExceptionMessage, mbError, MB_OK, IDOK);
  end;
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Current, SavedApp, SavedVendor, App, Icem, Commands: String;
  InstalledVersion, IncomingVersion: Int64;
  Products: TStringList;
  CleanInstall: Boolean;
  I: Integer;
begin
  Result := '';
  App := RemoveBackslashUnlessRoot(WizardDirValue);
  Icem := GetIcemDir('');
  if (ExtractFileDrive(Icem) = '') or (Length(Icem) <= 3) or
     (Copy(Icem, Length(ExtractFileDrive(Icem)) + 1, 1) <> '\') or
     FileExists(Icem) or FileExists(AddBackslash(Icem) + 'Bin') or
     FileExists(ModuleDir(Icem)) then begin
    Result := CustomMessage('BadIcemDir');
    exit;
  end;
  if RegKeyExists(HKLM64, UninstallKey) then begin
    SavedApp := GetPreviousData('AppDir', '');
    SavedVendor := GetPreviousData('ICEMDIR', '');
    if not RegQueryStringValue(HKLM64, UninstallKey, 'DisplayVersion', Current) or
       not StrToVersion(Current, InstalledVersion) or
       not StrToVersion('{#ProductVersion}', IncomingVersion) or
       (ComparePackedVersion(InstalledVersion, IncomingVersion) > 0) then begin
      Log('Downgrade blocked');
      Result := CustomMessage('Older');
    end else if (CompareText(SavedVendor, Icem) <> 0) or
                (CompareText(SavedApp, App) <> 0) then
      Result := CustomMessage('Move');
    if Result <> '' then exit;
  end;
  Products := TStringList.Create;
  try
    try
      ReadProducts('{#RustUpgradeCode}', Products);
      if Products.Count <> 0 then begin
        Commands := '';
        for I := 0 to Products.Count - 1 do
          Commands := Commands + #13#10 + 'msiexec.exe /x ' + Products[I];
        RaiseException(CustomMessage('PreviousMsi') + Commands);
      end;
      ReadProducts('{#LegacyUpgradeCode}', Products);
#ifdef ExternalAddin
      if not ValidAddinPair(ExpandConstant('{src}\addin')) then begin
        Log('External AddIn verification failed');
        RaiseException(CustomMessage('BadBundle'));
      end;
#endif
      OutsideStation(App);
      OutsideStation(Icem);
      // [Dirs] applies permissions on every install, even a repair.
      CheckPath(ExpandConstant('{#StationDir}'));
      if FileExists(ExpandConstant('{#StationDir}')) then UnsafePath(ExpandConstant('{#StationDir}'));
      CheckInventory(App, ModuleDir(Icem), False);
      CleanInstall := (Products.Count > 0) or
        (not RegKeyExists(HKLM64, UninstallKey) and
         FileExists(AddBackslash(ModuleDir(Icem)) + '{#AddIn}'));
      if CleanInstall then begin
        OutsideStation(ExpandConstant('{src}'));
        StationData(False);
        RequireDirectory(App);
        RequireDirectory(ModuleDir(Icem));
        RemoveLegacy(Products, NeedsRestart);
        StationData(True);
      end;
      if not FileExists(AddBackslash(Icem) + 'Bin\iCem.exe') or
         not FileExists(AddBackslash(Icem) + 'Bin\Halliburton.iCem.dll') then
        Log('Staging AddIn before iCem is installed: ' + Icem);
      DaAvailable := CanMapDa(DaProgKey, '\CLSID', '{#DaClassId}') and
                     CanMapDa(DaClassKey, '\ProgID', '{#DaProgId}');
      if not DaAvailable then
        Log('OPC DA identity conflict. Keeping existing registry entries.');
    except
      Result := GetExceptionMessage;
      Log(Result);
    end;
  finally
    Products.Free;
  end;
end;
