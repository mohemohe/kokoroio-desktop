; Definitions supplied by package-windows.ps1; no release private keys enter Setup.
#ifndef AppVersion
  #error AppVersion is required
#endif
#ifndef SourceDirectory
  #error SourceDirectory is required
#endif
#ifndef OutputDirectory
  #error OutputDirectory is required
#endif

[Setup]
AppId={{4B6DA69A-5D5E-489E-B307-221FACCEADDC}
AppName=Kokoro Desktop
AppVersion={#AppVersion}
AppPublisher=mohemohe
AppPublisherURL=https://github.com/mohemohe/kokoroio-desktop
AppUpdatesURL=https://github.com/mohemohe/kokoroio-desktop/releases
DefaultDirName={localappdata}\Programs\KokoroDesktop
DefaultGroupName=Kokoro Desktop
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.17763
OutputDir={#OutputDirectory}
OutputBaseFilename=KokoroDesktop-{#AppVersion}-windows-x64-setup
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
DisableProgramGroupPage=yes
UsePreviousAppDir=no
CloseApplications=no
RestartApplications=no
SetupMutex=KokoroDesktopInstaller
UninstallDisplayIcon={app}\KokoroDesktop.exe

[Files]
Source: "{#SourceDirectory}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\Kokoro Desktop"; Filename: "{app}\KokoroDesktop.exe"; WorkingDir: "{app}"

[Run]
Filename: "{app}\KokoroDesktop.exe"; WorkingDir: "{app}"; Flags: nowait; Check: IsUpdate
Filename: "{app}\KokoroDesktop.exe"; WorkingDir: "{app}"; Description: "Kokoro Desktop を起動"; Flags: nowait postinstall skipifsilent; Check: IsFirstInstall

[Code]
function OpenProcess(Access: LongWord; InheritHandle: Boolean; ProcessID: LongWord): LongWord;
  external 'OpenProcess@kernel32.dll stdcall';
function WaitForSingleObject(Handle: LongWord; Milliseconds: LongWord): LongWord;
  external 'WaitForSingleObject@kernel32.dll stdcall';
function CloseHandle(Handle: LongWord): Boolean;
  external 'CloseHandle@kernel32.dll stdcall';
function LastProcessError: LongWord;
  external 'GetLastError@kernel32.dll stdcall';

function IsUpdate: Boolean;
begin
  Result := ExpandConstant('{param:UPDATEPID|}') <> '';
end;

function IsFirstInstall: Boolean;
begin
  Result := not IsUpdate;
end;

function InitializeSetup: Boolean;
var
  ParentPID: Integer;
  ParentHandle, WaitResult: LongWord;
begin
  Result := True;
  if not IsUpdate then Exit;
  ParentPID := StrToIntDef(ExpandConstant('{param:UPDATEPID|0}'), 0);
  if ParentPID <= 0 then begin
    Result := False;
    Exit;
  end;
  // WinSparkle launches us before requesting normal application shutdown.
  // Wait for that exact process, never terminate an app with unsent drafts.
  ParentHandle := OpenProcess($00100000, False, ParentPID);
  if ParentHandle = 0 then begin
    // ERROR_INVALID_PARAMETER means the application has already exited.
    Result := LastProcessError = 87;
    Exit;
  end;
  WaitResult := WaitForSingleObject(ParentHandle, 30000);
  CloseHandle(ParentHandle);
  if WaitResult <> 0 then begin
    MsgBox('Kokoro Desktop の終了を確認できませんでした。アプリを終了して、更新をやり直してください。', mbError, MB_OK);
    Result := False;
  end;
end;
