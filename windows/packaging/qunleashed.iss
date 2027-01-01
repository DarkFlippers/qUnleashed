; qUnleashed for Windows, installed for the current user.
;
; Built by .github/scripts/build/windows.ps1, which passes every define below
; and ships the result inside the one Windows download as qunleashed_setup.exe.
; Started with any argument that begins with `/`, that download runs this
; setup with the same arguments and returns its exit code -
; windows/packaging/launcher.cs - so everything below about switches holds for
; the download too.
; docs/adr/0018-windows-installer-and-app-updates.md has the decisions; the
; short version of the ones a later edit could break:
;
; - AppId never changes. It names the uninstall entry Windows keeps
;   (`{AppId}_is1`), which is how an install over an older version finds it,
;   and how winget recognises the installed package. A new AppId is a second,
;   unrelated app.
; - Per-user (PrivilegesRequired=lowest), so the app can update itself
;   silently with no elevation prompt. {autopf} resolves to
;   %LOCALAPPDATA%\Programs for such an install.
; - The app updates itself by starting the newer download with --update,
;   which opens the app's window at "Updating qUnleashed..."; that window runs
;   this setup with /VERYSILENT /SUPPRESSMSGBOXES /NORESTART
;   /CLOSEAPPLICATIONS /WAITPID=<the app's pid> /RELAUNCH=1 /LOG=<file>, and
;   the app closes once the window is up.
;   lib/services/windows_setup/switches.dart is the other half of that
;   contract, and the app reads the log back when an update did not take.
; - An uninstall started from Windows is handed to the app (InitializeUninstall),
;   which asks whether to delete its data too and runs this uninstaller again
;   with /FROMAPP=1 /SILENT /WAITPID=<its pid> and, when asked to,
;   /DELETEDATA=<list>. lib/services/windows_setup/uninstall.dart is that half.
;   A copy whose window does not open in time is uninstalled here as before,
;   and a window that opens later closes itself.

#ifndef AppVersion
  #error Pass /DAppVersion=<the asset version, e.g. 0.18.2-dev.109780>
#endif
#ifndef NumericVersion
  #error Pass /DNumericVersion=<four numeric parts, e.g. 0.18.2.0>
#endif
#ifndef SourceDir
  #error Pass /DSourceDir=<the flutter build output, runner\Release>
#endif
#ifndef OutputDir
  #error Pass /DOutputDir=<where the setup is written>
#endif
#ifndef OutputBaseFilename
  #error Pass /DOutputBaseFilename=<the setup's file name without .exe>
#endif
#ifndef RepoRoot
  #error Pass /DRepoRoot=<the repository root>
#endif

; The marker the app looks for beside its executable to tell an installed copy
; from a portable one. Only an installed copy can update itself in place; a
; portable one is sent to the download page instead. Keep the name in step with
; `WindowsInstaller.markerName`.
#define MarkerName ".qunleashed-installation"

; `x64compatible` below is new in Inno Setup 6.3; an older compiler stops at
; it with an error that does not say why.
#if VER < EncodeVer(6, 3, 0)
  #error Inno Setup 6.3 or later is needed to build this setup
#endif

; The executable, and the AOT snapshot without which it exits with no window.
; DeinitializeSetup checks both before it starts the app after an update, so a
; Flutter release that moved the snapshot would have every update report a
; copy that cannot start - the build stops here instead.
#define AppExe "qunleashed.exe"
#define AotSnapshot "data\app.so"
#if !FileExists(AddBackslash(SourceDir) + AotSnapshot)
  #error SourceDir has no data\app.so, which windows/runner/main.cpp loads and DeinitializeSetup checks for; if Flutter moved it, change AotSnapshot
#endif

#define ReleasesUrl "https://github.com/DarkFlippers/qUnleashed/releases"

; What the app is started with to open its uninstall window, to name the file
; it deletes once that window is up, and to name this uninstaller - which is
; unins001.exe or later, not unins000.exe, in a folder another Inno setup used
; first. Keep them in step with `WindowsUninstallController.uninstallSwitch`,
; `.readySwitch` and `.uninstallerSwitch`.
#define UninstallSwitch "--uninstall"
#define ReadySwitch "--ready"
#define UninstallerSwitch "--uninstaller"

[Setup]
AppId={{99F01904-4626-4F6C-8C8B-59D47FD05AF7}
AppName=qUnleashed
AppVersion={#AppVersion}
AppVerName=qUnleashed {#AppVersion}
AppPublisher=DarkFlippers
AppPublisherURL=https://q.unleashedflip.com/
AppSupportURL=https://github.com/DarkFlippers/qUnleashed/issues
AppUpdatesURL={#ReleasesUrl}
VersionInfoVersion={#NumericVersion}
VersionInfoProductName=qUnleashed
VersionInfoDescription=qUnleashed Setup
DefaultDirName={autopf}\qUnleashed
DefaultGroupName=qUnleashed
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir={#OutputDir}
OutputBaseFilename={#OutputBaseFilename}
SetupIconFile={#RepoRoot}\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#AppExe}
UninstallDisplayName=qUnleashed
LicenseFile={#RepoRoot}\LICENSE
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
; A copy still running when files are replaced is closed through the Restart
; Manager: asked for in an interactive install, done without asking in a silent
; one unless /NOCLOSEAPPLICATIONS says otherwise. The app's own update closes
; itself first and passes /WAITPID, so this is the fallback - for a copy that
; did not close in time, for the copy a failed update started again when its
; window retries, and for a silent install by winget or a script.
CloseApplications=yes
RestartApplications=no
; Explorer reads the file types again after an install and an uninstall.
ChangesAssociations=yes
; An uninstall started from Windows logs to %TEMP%, as one given /LOG does:
; whether it handed over to the app's window, or went on here and why, is
; otherwise written nowhere.
UninstallLogging=yes

; Only the languages the app itself ships and Inno Setup has an official
; translation for. Guarded per file, so a runner whose Inno Setup predates one
; of them builds with English for it rather than failing the release.
[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"
#if FileExists(CompilerPath + "Languages\German.isl")
Name: "german"; MessagesFile: "compiler:Languages\German.isl"
#endif
#if FileExists(CompilerPath + "Languages\Spanish.isl")
Name: "spanish"; MessagesFile: "compiler:Languages\Spanish.isl"
#endif
#if FileExists(CompilerPath + "Languages\French.isl")
Name: "french"; MessagesFile: "compiler:Languages\French.isl"
#endif
#if FileExists(CompilerPath + "Languages\Korean.isl")
Name: "korean"; MessagesFile: "compiler:Languages\Korean.isl"
#endif
#if FileExists(CompilerPath + "Languages\Russian.isl")
Name: "russian"; MessagesFile: "compiler:Languages\Russian.isl"
#endif
#if FileExists(CompilerPath + "Languages\Ukrainian.isl")
Name: "ukrainian"; MessagesFile: "compiler:Languages\Ukrainian.isl"
#endif

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

; No [InstallDelete] for `data\`, though every build rebuilds it whole. Inno
; Setup does not undo one, so an update that failed after clearing it left a
; copy that could not start. A file a newer version no longer ships stays until
; uninstall, which removes every file any version installed.
;
; The PDBs are for Sentry; the libraries and export files are for the linker.
; None of them is loaded at run time.

[Files]
; The whole bundle, never the executable alone: flutter_windows.dll, the plugin
; and FFI libraries, the MSVC runtime and data\ all have to sit beside it.
Source: "{#SourceDir}\*"; Excludes: "*.pdb,*.lib,*.exp"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#RepoRoot}\windows\packaging\installation-marker.txt"; DestDir: "{app}"; DestName: "{#MarkerName}"; Flags: ignoreversion

[Icons]
Name: "{autoprograms}\qUnleashed"; Filename: "{app}\{#AppExe}"
Name: "{autodesktop}\qUnleashed"; Filename: "{app}\{#AppExe}"; Tasks: desktopicon

[Registry]
; Written by the notification plugin on every start of the app, and listed only
; so that the uninstaller deletes them. test/windows_uninstall_test.dart holds
; the names to the app's.
Root: HKCU; Subkey: "Software\Classes\AppUserModelId\com.darkflippers.qunleashed"; Flags: dontcreatekey uninsdeletekey
Root: HKCU; Subkey: "Software\Classes\CLSID\{{d3b5f2a1-7c4e-4b9a-9f1e-2a6c8d0e4f71}"; Flags: dontcreatekey uninsdeletekey
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\PushNotifications\Backup\com.darkflippers.qunleashed"; Flags: dontcreatekey uninsdeletekey

; The files the app opens, offered under "Open with" in Explorer. The uninstaller
; removes what is ours and leaves the extension's own default, which by then can
; be another program's. .sub is a subtitle and .js a script Windows runs, so for
; those the app is only ever one of the choices.
; test/windows_file_types_test.dart holds the list to what the app opens.
#define FileType(str Ext, str Name) \
  'Root: HKCU; Subkey: "Software\Classes\qUnleashed.' + Ext + '"; ValueType: string; ValueData: "' + Name + '"; Flags: uninsdeletekey' + NewLine + \
  'Root: HKCU; Subkey: "Software\Classes\qUnleashed.' + Ext + '\DefaultIcon"; ValueType: string; ValueData: "{app}\' + AppExe + ',0"' + NewLine + \
  'Root: HKCU; Subkey: "Software\Classes\qUnleashed.' + Ext + '\shell\open\command"; ValueType: string; ValueData: """{app}\' + AppExe + '"" ""%1"""' + NewLine + \
  'Root: HKCU; Subkey: "Software\Classes\.' + Ext + '\OpenWithProgids"; ValueType: string; ValueName: "qUnleashed.' + Ext + '"; Flags: uninsdeletevalue uninsdeletekeyifempty'
#emit FileType("nfc", "Flipper NFC card")
#emit FileType("rfid", "Flipper RFID key")
#emit FileType("t5577", "Flipper T5577 dump")
#emit FileType("ibtn", "Flipper iButton key")
#emit FileType("ir", "Flipper infrared signals")
#emit FileType("fap", "Flipper app")
#emit FileType("sub", "Flipper Sub-GHz signal")
#emit FileType("js", "Flipper script")

; Only where nothing else has the extension.
Root: HKCU; Subkey: "Software\Classes\.nfc"; ValueType: string; ValueData: "qUnleashed.nfc"; Check: HasNoDefault('.nfc')
Root: HKCU; Subkey: "Software\Classes\.rfid"; ValueType: string; ValueData: "qUnleashed.rfid"; Check: HasNoDefault('.rfid')
Root: HKCU; Subkey: "Software\Classes\.t5577"; ValueType: string; ValueData: "qUnleashed.t5577"; Check: HasNoDefault('.t5577')
Root: HKCU; Subkey: "Software\Classes\.ibtn"; ValueType: string; ValueData: "qUnleashed.ibtn"; Check: HasNoDefault('.ibtn')
Root: HKCU; Subkey: "Software\Classes\.ir"; ValueType: string; ValueData: "qUnleashed.ir"; Check: HasNoDefault('.ir')
Root: HKCU; Subkey: "Software\Classes\.fap"; ValueType: string; ValueData: "qUnleashed.fap"; Check: HasNoDefault('.fap')

[Run]
; The checkbox at the end of an interactive install. The app's own update
; starts the app from DeinitializeSetup instead, which says why.
Filename: "{app}\{#AppExe}"; Description: "{cm:LaunchProgram,qUnleashed}"; Flags: nowait postinstall skipifsilent

[CustomMessages]
UpdateDidNotFinish=The qUnleashed update did not finish, and qUnleashed could not be started again.%n%nWhat the setup did is in:%n%1%n%nThe latest version can be downloaded from {#ReleasesUrl}
UpdateDidNotStart=qUnleashed was updated, but could not be started.%n%nWhat the setup did is in:%n%1%n%nTry the Start menu entry. If it does not start either, the latest version can be downloaded from {#ReleasesUrl}

[Code]
const
  SYNCHRONIZE = $00100000;
  WAIT_OBJECT_0 = 0;
  WAIT_TIMEOUT = $102;
  // How long an update waits for the copy that started it to close. The app
  // releases the Flipper link and flushes its reports first, which is bounded
  // at about ten seconds; past this the Restart Manager takes over.
  WaitForAppMs = 60000;
  // How long an uninstall started from Windows waits for the app's uninstall
  // window to say it is open. A copy that crashes or hangs before then is
  // uninstalled here instead, once the wait is over - this watches the file,
  // not the process: a broken app must not be one that cannot go.
  WaitForWindowMs = 20000;

function OpenProcess(dwDesiredAccess: Cardinal; bInheritHandle: Boolean; dwProcessId: Cardinal): THandle;
  external 'OpenProcess@kernel32.dll stdcall';
function WaitForSingleObject(hHandle: THandle; dwMilliseconds: Cardinal): Cardinal;
  external 'WaitForSingleObject@kernel32.dll stdcall';
function CloseHandle(hObject: THandle): Boolean;
  external 'CloseHandle@kernel32.dll stdcall';
function GetCurrentProcessId(): Cardinal;
  external 'GetCurrentProcessId@kernel32.dll stdcall';

var
  // Set once the install has gone through, for DeinitializeSetup.
  InstallDone: Boolean;

// /WAITPID=<pid>: the app that asked for this update or uninstall, which
// closes itself right after - for an update, once the window that runs this
// setup is up. Waiting here rather than relying on /CLOSEAPPLICATIONS
// alone lets it release the Flipper connection and flush its reports on its
// own terms instead of being shut down mid-way; an uninstall has no
// /CLOSEAPPLICATIONS at all, and cannot remove a file the app still holds. A
// process that is already gone, or one that cannot be opened, is not waited
// on; a pid reused by another process in the meantime is, for at most
// WaitForAppMs. Each outcome goes to the log, which is where the app looks
// when an update did not take.
procedure WaitForCaller();
var
  Pid: Integer;
  Process: THandle;
begin
  Pid := StrToIntDef(ExpandConstant('{param:WAITPID|0}'), 0);
  if Pid <= 0 then Exit;
  Process := OpenProcess(SYNCHRONIZE, False, Pid);
  if Process = 0 then
  begin
    Log(Format('WAITPID %d: not open (error %d), not waiting', [Pid, DLLGetLastError]));
    Exit;
  end;
  try
    case WaitForSingleObject(Process, WaitForAppMs) of
      WAIT_OBJECT_0: Log(Format('WAITPID %d: exited', [Pid]));
      WAIT_TIMEOUT: Log(Format('WAITPID %d: still running after %d ms, going on', [Pid, WaitForAppMs]));
    else
      Log(Format('WAITPID %d: the wait failed (error %d), going on', [Pid, DLLGetLastError]));
    end;
  finally
    CloseHandle(Process);
  end;
end;

// Whether no program is the default for [Extension], for this user or for all.
function HasNoDefault(Extension: String): Boolean;
var
  User, Everyone: String;
begin
  RegQueryStringValue(HKEY_CURRENT_USER, 'Software\Classes\' + Extension, '', User);
  RegQueryStringValue(HKEY_LOCAL_MACHINE, 'Software\Classes\' + Extension, '', Everyone);
  Result := (User = '') and (Everyone = '');
end;

function InitializeSetup(): Boolean;
begin
  WaitForCaller;
  Result := True;
end;

function RelaunchRequested(): Boolean;
begin
  Result := WizardSilent and (ExpandConstant('{param:RELAUNCH|0}') = '1');
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep = ssDone then InstallDone := True;
end;

// The app's own update (/RELAUNCH=1) brings the app back here, whether the
// install went through or not: the new version when it did, and when it did
// not, the copy already installed, which finds the note the app left and says
// the update did not take. Not a [Run] entry: one runs only on success, and
// reports a failed start in a box /SUPPRESSMSGBOXES hides. When there is no
// whole copy to start, or Windows will not start it, a message box says so -
// MsgBox, which /SUPPRESSMSGBOXES does not silence. After an install that
// went through, the update window only closes, and a dev build from before
// that window has none; after one that failed, the window shows it too. A copy that starts and then dies, a file of it
// replaced and another not, is past what this can see.
procedure DeinitializeSetup();
var
  App, Box: String;
  ResultCode: Integer;
begin
  if not RelaunchRequested then Exit;
  try
    App := ExpandConstant('{app}');
  except
    App := '';
  end;
  if (App = '') or not FileExists(App + '\{#AppExe}') or not FileExists(App + '\{#AotSnapshot}') then
    Log(Format('No whole copy to start in "%s"', [App]))
  else if Exec(App + '\{#AppExe}', '', '', SW_SHOWNORMAL, ewNoWait, ResultCode) then
  begin
    if InstallDone then
      Log('Started the new version')
    else
      Log('Update did not finish; started the copy already installed');
    Exit;
  end
  else
    Log(Format('Starting the app failed: %s', [SysErrorMessage(ResultCode)]));
  if InstallDone then
    Box := 'UpdateDidNotStart'
  else
    Box := 'UpdateDidNotFinish';
  MsgBox(FmtMessage(CustomMessage(Box), [ExpandConstant('{log}')]), mbError, MB_OK);
end;

// The uninstall the app's own window started: it asked whether to delete the
// app's data, and passed the answer.
function FromApp(): Boolean;
begin
  Result := ExpandConstant('{param:FROMAPP|0}') = '1';
end;

// An uninstall started from Windows - Settings, the Control Panel, this
// uninstaller run by hand - is handed to the app, whose window asks whether to
// delete its data too and then runs this uninstaller again with /FROMAPP=1.
//
// This one waits only until that window is up, and ends before anyone can
// answer it: the app's uninstaller must not run while this one is still
// waiting, as two at once over the same .dat is nothing Inno Setup provides
// for. It creates the file named by {#ReadySwitch}, and the app deletes it
// after its window's first frame. Past WaitForWindowMs this deletes it
// instead, retrying briefly when something holds it, and goes on with the
// stock uninstall; whichever delete comes first wins, so a window that opens
// later finds the file gone and closes rather than stand beside this one. So
// it goes too for a copy that crashes or hangs on the way, and at once for
// one that is not whole or will not start. The exception is a file still held
// after the retries: the uninstall goes on, and a window that deletes it once
// it is let go could stay beside it. A silent uninstall - winget, a script -
// is asked nothing and keeps the data, as it always did.
function InitializeUninstall(): Boolean;
var
  App, Ready: String;
  ResultCode, Waited, Tries: Integer;
  Deleted: Boolean;
begin
  Result := True;
  if FromApp then
  begin
    WaitForCaller;
    Exit;
  end;
  if UninstallSilent then Exit;
  App := ExpandConstant('{app}');
  if not FileExists(App + '\{#AppExe}') or not FileExists(App + '\{#AotSnapshot}') then
  begin
    Log(Format('No whole copy in "%s" to ask; uninstalling here', [App]));
    Exit;
  end;
  Ready := AddBackslash(GetTempDir) + Format('qunleashed-uninstall-window-%d', [GetCurrentProcessId]);
  if not SaveStringToFile(Ready, '', False) then
  begin
    Log(Format('Could not create "%s" for the app''s uninstall window; uninstalling here', [Ready]));
    Exit;
  end;
  if not Exec(App + '\{#AppExe}', '{#UninstallSwitch} ' + AddQuotes('{#ReadySwitch}=' + Ready) + ' ' + AddQuotes('{#UninstallerSwitch}=' + ExpandConstant('{uninstallexe}')), App, SW_SHOWNORMAL, ewNoWait, ResultCode) then
  begin
    DeleteFile(Ready);
    Log(Format('Starting the app''s uninstall window failed: %s; uninstalling here', [SysErrorMessage(ResultCode)]));
    Exit;
  end;
  Waited := 0;
  while FileExists(Ready) and (Waited < WaitForWindowMs) do
  begin
    Sleep(100);
    Waited := Waited + 100;
  end;
  // Deleted here: the window has not said it is open. Gone already: it has,
  // if only just now. Still there because it could not be deleted - a scanner
  // holding it for a moment - it is tried again for a while, since a window
  // that opened later would delete it and stand beside this uninstall.
  Deleted := DeleteFile(Ready);
  Tries := 0;
  while not Deleted and FileExists(Ready) and (Tries < 20) do
  begin
    Sleep(100);
    Deleted := DeleteFile(Ready);
    Tries := Tries + 1;
  end;
  if Deleted then
    Log(Format('The app''s uninstall window did not open within %d ms; uninstalling here', [WaitForWindowMs]))
  else if FileExists(Ready) then
    Log(Format('The app''s uninstall window did not open within %d ms, and "%s" could not be deleted; uninstalling here', [WaitForWindowMs, Ready]))
  else
  begin
    Log(Format('The app''s uninstall window opened after %d ms; it uninstalls from there', [Waited]));
    Result := False;
  end;
end;

// /DELETEDATA=<file>: the app's "also delete settings and cache". The file
// names one folder or file per line, in UTF-8, and the app decides what goes in
// it; this only deletes, once the app's own files are gone and nothing of it
// can hold one open. What will not go is logged and left: the app is already
// uninstalled, and a leftover cache file is not worth failing that over.
procedure DeleteAppData();
var
  ListFile: String;
  Paths: TArrayOfString;
  I: Integer;
begin
  ListFile := ExpandConstant('{param:DELETEDATA|}');
  if ListFile = '' then Exit;
  if not LoadStringsFromFile(ListFile, Paths) then
  begin
    Log(Format('DELETEDATA: could not read "%s"; deleting nothing', [ListFile]));
    Exit;
  end;
  for I := 0 to GetArrayLength(Paths) - 1 do
  begin
    if Trim(Paths[I]) <> '' then
    begin
      if DirExists(Paths[I]) then
      begin
        DelTree(Paths[I], True, True, True);
        if DirExists(Paths[I]) then
          Log(Format('DELETEDATA: "%s" is not all gone', [Paths[I]]))
        else
          Log(Format('DELETEDATA: deleted "%s"', [Paths[I]]));
      end
      else if FileExists(Paths[I]) then
      begin
        if DeleteFile(Paths[I]) then
          Log(Format('DELETEDATA: deleted "%s"', [Paths[I]]))
        else
          Log(Format('DELETEDATA: "%s" could not be deleted', [Paths[I]]));
      end
      else
        // Everything listed was there when the app wrote the list, so this is
        // most likely a path that did not survive the trip: an encoding read
        // wrong.
        Log(Format('DELETEDATA: "%s" is not there', [Paths[I]]));
    end;
  end;
  // And the window's size and place, which the runner keeps in the registry
  // rather than anywhere the list could name (windows/runner/window_placement.h).
  // test/window_placement_guard_test.dart holds this key to the runner's.
  if RegKeyExists(HKEY_CURRENT_USER, 'Software\com.darkflippers\qUnleashed\Window') then
  begin
    if RegDeleteKeyIncludingSubkeys(HKEY_CURRENT_USER, 'Software\com.darkflippers\qUnleashed\Window') then
      Log('DELETEDATA: deleted the window placement')
    else
      Log('DELETEDATA: the window placement could not be deleted');
    RegDeleteKeyIfEmpty(HKEY_CURRENT_USER, 'Software\com.darkflippers\qUnleashed');
    RegDeleteKeyIfEmpty(HKEY_CURRENT_USER, 'Software\com.darkflippers');
  end
  else
    Log('DELETEDATA: no window placement kept');
  DeleteFile(ListFile);
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep = usPostUninstall then DeleteAppData;
end;
