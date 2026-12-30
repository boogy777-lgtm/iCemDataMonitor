// The package inventory is generated once for both the external and integrated EXE.
function FileAttributes(Path: String): Integer;
  external 'GetFileAttributesW@kernel32.dll stdcall';

procedure RequireDirectory(const Path: String);
begin
  if not ForceDirectories(Path) then
    RaiseException(FmtMessage(CustomMessage('CannotSave'), [Path]));
end;

procedure UnsafePath(const Path: String);
begin
  Log('Unsafe data path: ' + Path);
  RaiseException(FmtMessage(CustomMessage('UnsafePath'), [Path]));
end;

// Check ancestors first. A link above the data directory redirects even a
// non-following recursive delete. Only a missing file/directory is harmless.
procedure CheckPath(const Path: String);
var
  Parent: String;
  Attr, Status: Integer;
begin
  Parent := ExtractFileDir(Path);
  if (Parent <> '') and (Parent <> Path) and (Length(Parent) > 3) then
    CheckPath(Parent);
  Attr := FileAttributes(Path);
  Status := DLLGetLastError;
  if Attr = -1 then begin
    if (Status <> 2) and (Status <> 3) then UnsafePath(Path);
  end else if (Attr and FILE_ATTRIBUTE_REPARSE_POINT) <> 0 then
    UnsafePath(Path);
end;

procedure RequireReleased(const Path: String);
var
  Handle: TFileStream;
  Mode: Word;
begin
  if DirExists(Path) then UnsafePath(Path);
  if not FileExists(Path) then exit;
  try
    Mode := fmOpenReadWrite;
    if (FileAttributes(Path) and FILE_ATTRIBUTE_READONLY) <> 0 then Mode := fmOpenRead;
    Handle := TFileStream.Create(Path, Mode or fmShareExclusive);
    Handle.Free;
  except
    Log('Close running applications: ' + Path);
    RaiseException(FmtMessage(CustomMessage('Busy'), [Path]));
  end;
end;

procedure CheckItem(const Base, Relative, Expected: String; Verify: Boolean);
var
  Path: String;
begin
  Path := AddBackslash(Base) + Relative;
  CheckPath(Path);
  if Verify then begin
    if not FileExists(Path) or (CompareText(GetSHA256OfFile(Path), Expected) <> 0) then
      RaiseException(FmtMessage(CustomMessage('BadInstall'), [Path]));
  end else
    RequireReleased(Path);
end;

procedure CheckInventory(const Dir, Modules: String; Verify: Boolean);
begin
  #include "Inventory.iss"
end;

// The cached C# MSI can itself delete this tree. Check nested links and
// active files before invoking it, as well as before an Inno uninstall.
procedure CheckStationTree(const Path: String);
var
  Entry: TFindRec;
  Child: String;
begin
  if not FindFirst(AddBackslash(Path) + '*', Entry) then UnsafePath(Path);
  try
    repeat
      if (Entry.Name <> '.') and (Entry.Name <> '..') then begin
        Child := AddBackslash(Path) + Entry.Name;
        if (Entry.Attributes and FILE_ATTRIBUTE_REPARSE_POINT) <> 0 then UnsafePath(Child);
        if (Entry.Attributes and FILE_ATTRIBUTE_DIRECTORY) <> 0 then
          CheckStationTree(Child)
        else
          RequireReleased(Child);
      end;
    until not FindNext(Entry);
  finally
    FindClose(Entry);
  end;
end;

procedure DataFile(const Path: String; Erase: Boolean);
begin
  CheckPath(Path);
  RequireReleased(Path);
  if Erase and FileExists(Path) then begin
    if not DelTree(Path, False, True, False) or FileExists(Path) then
      RaiseException(FmtMessage(CustomMessage('CannotRemove'), [Path]));
    RemoveDir(ExtractFileDir(Path)); // Only if empty.
  end;
end;

procedure StationData(Erase: Boolean);
var
  Station: String;
begin
  Station := ExpandConstant('{#StationDir}');
  CheckPath(Station);
  if FileExists(Station) then UnsafePath(Station);
  if DirExists(Station) then begin
    CheckStationTree(Station);
    if Erase then begin
      Log('Removing Data Monitor data: ' + Station);
      if not DelTree(Station, True, True, True) or DirExists(Station) then
        RaiseException(FmtMessage(CustomMessage('CannotRemove'), [Station]));
    end;
  end;
  DataFile(ExpandConstant('{#PanelFile}'), Erase);
  DataFile(ExpandConstant('{#EmulatorFile}'), Erase);
#ifndef FixtureId
  // The .NET AddIn uses a literal path even when Windows relocates ProgramData.
  if CompareText(Station, 'C:\ProgramData\Halliburton\iCem\DataMonitoring') <> 0 then begin
    DataFile('C:\ProgramData\Halliburton\iCem\DataMonitoring\Data.dat', Erase);
    DataFile('C:\ProgramData\Halliburton\iCem\DataMonitoring\Logs\Burservis.iCem.DataMonitor\TapOut.log', Erase);
  end;
#endif
end;

// Enumerate every ProductCode before removing anything. Removing during enumeration
// would change the index. Only the C# family can reach the /x command below.
function MsiEnumRelatedProducts(UpgradeCode: String; Reserved, Index: Cardinal;
  ProductCode: String): Cardinal;
  external 'MsiEnumRelatedProductsW@msi.dll stdcall setuponly';

procedure ReadProducts(const UpgradeCode: String; Products: TStringList);
var
  ProductCode: String;
  Status: Cardinal;
begin
  Products.Clear;
  repeat
    SetLength(ProductCode, 39);
    Status := MsiEnumRelatedProducts(Uppercase(UpgradeCode), 0, Products.Count, ProductCode);
    if Status = 259 then exit;
    if Status <> 0 then
      RaiseException(FmtMessage(CustomMessage('MsiError'), [IntToStr(Status)]));
    Products.Add(Copy(ProductCode, 1, 38));
  until False;
end;

procedure RemoveLegacy(Products: TStringList; var NeedsRestart: Boolean);
var
  I, Status: Integer;
  Product: String;
begin
  if Products.Count = 0 then exit;
  for I := 0 to Products.Count - 1 do begin
    Product := Products[I];
    Log('Removing C# MSI: ' + Product);
    if not Exec(ExpandConstant('{sys}\msiexec.exe'), '/x ' + Product + ' /qn /norestart',
                ExpandConstant('{sys}'), SW_HIDE, ewWaitUntilTerminated, Status) then
      RaiseException(FmtMessage(CustomMessage('MsiRemoveError'), [Product, IntToStr(Status)]));
    if (Status = 3010) or (Status = 1641) then begin
      // After a successful removal Windows may already have removed both
      // the last registration and DLL. A retry would then miss the cleanup.
      NeedsRestart := True;
      ReadProducts('{#LegacyUpgradeCode}', Products);
      if Products.Count = 0 then StationData(True);
    end;
    if Status <> 0 then
      RaiseException(FmtMessage(CustomMessage('MsiRemoveError'), [Product, IntToStr(Status)]));
  end;
  ReadProducts('{#LegacyUpgradeCode}', Products);
  if Products.Count <> 0 then
    RaiseException(FmtMessage(CustomMessage('MsiStillInstalled'), [Products[0]]));
end;
