; Compile with build-installer.ps1. Keep this AppId and directory across releases:
; voiceprint authorization is bound to the identity of the installation directory.
[Setup]
AppId=top.rayleighlin.MeetingSummary
AppName=MeetingSummary
AppPublisher=MeetingSummary contributors
AppVersion={#AppSemVer}+{#AppBuild}
VersionInfoVersion={#AppSemVer}.{#AppBuild}
VersionInfoProductVersion={#AppSemVer}.{#AppBuild}
DefaultDirName={localappdata}\Programs\MeetingSummary
DisableDirPage=yes
DisableProgramGroupPage=yes
UsePreviousAppDir=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0
SetupIconFile=..\..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\meeting_summary.exe
OutputBaseFilename=MeetingSummary-Setup-x64
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
SetupMutex=MeetingSummary.Setup.Running
CloseApplications=no
RestartApplications=no

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
Source: "{#Bootstrap}"; Flags: dontcopy
Source: "{#ReleaseDir}\*"; DestDir: "{app}"; Excludes: "*.pdb,*.exp,*.lib"; Flags: ignoreversion recursesubdirs createallsubdirs
Source: "{#CrtDir}\*.dll"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\..\..\LICENSE"; DestDir: "{app}"; Flags: ignoreversion

[Icons]
Name: "{userprograms}\MeetingSummary"; Filename: "{app}\meeting_summary.exe"; WorkingDir: "{app}"
Name: "{userdesktop}\MeetingSummary"; Filename: "{app}\meeting_summary.exe"; WorkingDir: "{app}"; Tasks: desktopicon

[Run]
Filename: "{app}\meeting_summary.exe"; WorkingDir: "{app}"; Flags: nowait; Check: IsUpdate
Filename: "{app}\meeting_summary.exe"; WorkingDir: "{app}"; Description: "{cm:LaunchProgram,MeetingSummary}"; Flags: postinstall nowait skipifsilent; Check: not IsUpdate

[Code]
const
  RunningMutex = 'MeetingSummary.App.Running';
  CloseMessage = 'Please close all MeetingSummary windows and try again.';
  WebViewKey = 'Software\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}';

function IsUpdate: Boolean;
begin
  Result := ExpandConstant('{param:UPDATE|0}') = '1';
end;

function HasWebView(Root: Integer): Boolean;
var
  Version: String;
begin
  Result := RegQueryStringValue(Root, WebViewKey, 'pv', Version) and
            (Version <> '') and (Version <> '0.0.0.0');
end;

function EnsureWebView: Boolean;
var
  Bootstrap: String;
  Code: Integer;
begin
  Result := HasWebView(HKLM32) or HasWebView(HKCU);
  if Result then Exit;
  ExtractTemporaryFile('MicrosoftEdgeWebview2Setup.exe');
  Bootstrap := ExpandConstant('{tmp}\MicrosoftEdgeWebview2Setup.exe');
  if CompareText(GetSHA256OfFile(Bootstrap), '{#BootstrapHash}') <> 0 then Exit;
  if not Exec(Bootstrap, '/silent /install', ExpandConstant('{tmp}'), SW_HIDE,
              ewWaitUntilTerminated, Code) then Exit;
  Result := HasWebView(HKLM32) or HasWebView(HKCU);
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Remaining: Integer;
  Major, Minor, Revision, Build: Word;
  TargetVersion: Int64;
begin
  Result := '';
  if not StrToVersion('{#AppSemVer}.{#AppBuild}', TargetVersion) then begin
    Result := 'Invalid installer version.';
    Exit;
  end;
  if GetVersionComponents(ExpandConstant('{app}\meeting_summary.exe'), Major, Minor, Revision, Build) then begin
    if (Build > {#AppBuild}) or
       (ComparePackedVersion(PackVersionComponents(Major, Minor, Revision, Build), TargetVersion) > 0) then begin
      Result := 'A newer build of MeetingSummary is already installed.';
      Exit;
    end;
  end;
  if IsUpdate then begin
    { Dart closes the app normally after the native launcher reports success. }
    Remaining := 300;
    while (Remaining > 0) and CheckForMutexes(RunningMutex) do begin
      Sleep(100);
      Remaining := Remaining - 1;
    end;
  end;
  if CheckForMutexes(RunningMutex) then
    Result := CloseMessage
  else if not EnsureWebView then
    Result := 'Could not install Microsoft Edge WebView2 Runtime. Connect to the internet or install the Evergreen Runtime from Microsoft, then try again.'
  else if CheckForMutexes(RunningMutex) then
    Result := CloseMessage;
end;

function InitializeUninstall: Boolean;
begin
  Result := not CheckForMutexes(RunningMutex);
  if not Result then
    SuppressibleMsgBox(CloseMessage, mbError, MB_OK, IDOK);
end;
