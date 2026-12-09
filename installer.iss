; Elio Windows installer (Inno Setup 6)
; Assumes this file lives in the "windows" folder of the project.
; If it lives elsewhere, change ReleaseDir and OutputDir below.

#define AppName "Elio"
#define AppVersion "1.0.0"
#define AppPublisher "auren0"
#define AppExeName "Elio.exe"
#define ReleaseDir "build\windows\x64\runner\Release"

[Setup]
; IMPORTANT: replace the GUID below with the AppId from your EXISTING installer.iss.
; The same AppId is what makes a new installer update the old install instead of
; installing next to it. Keep the double opening brace "{{".
AppId={{REPLACE-WITH-YOUR-EXISTING-APPID-GUID}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion}
AppPublisher={#AppPublisher}
DefaultDirName={autopf}\{#AppName}
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
; Per-user install, no administrator prompt.
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
OutputDir=build\installer
OutputBaseFilename=Elio-Setup
Compression=lzma2
SolidCompression=yes
SetupIconFile=windows\runner\resources\app_icon.ico
WizardStyle=modern
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
UninstallDisplayName={#AppName}
UninstallDisplayIcon={app}\{#AppExeName}
VersionInfoVersion={#AppVersion}
VersionInfoProductName={#AppName}
; Close a running Elio during an update; do not restart it automatically.
CloseApplications=yes
RestartApplications=no

[Languages]
; English first (default), then Russian.
Name: "english"; MessagesFile: "compiler:Default.isl"
Name: "russian"; MessagesFile: "compiler:Languages\Russian.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
; Whole Flutter Release folder: Elio.exe, elio_wpd.exe, DLLs and data\
Source: "{#ReleaseDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#AppName}"; Filename: "{app}\{#AppExeName}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#AppExeName}"; Description: "{cm:LaunchProgram,{#StringChange(AppName, '&', '&&')}}"; Flags: nowait postinstall skipifsilent

; Uninstall removes only program files. Received photos and the app settings in
; %APPDATA%\Elio are intentionally left in place.
