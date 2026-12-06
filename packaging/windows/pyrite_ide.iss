; PyriteIDE Windows installer (Inno Setup 6).
;
; CI compiles this with ISCC after `flutter build windows --release`:
;   ISCC.exe /DAppVersion=1.3.0 ^
;            /DSourceDir=<repo>\build\windows\x64\runner\Release ^
;            /DOutputDir=<repo>\build\installers ^
;            packaging\windows\pyrite_ide.iss
;
; All three defines have local defaults so the script also compiles straight
; from a developer checkout. Keep the exe name in sync with BINARY_NAME in
; windows/CMakeLists.txt.

#ifndef AppVersion
  #define AppVersion "0.0.0"
#endif

#ifndef RepoRoot
  #define RepoRoot AddBackslash(SourcePath) + "..\.."
#endif

#ifndef SourceDir
  #define SourceDir RepoRoot + "\build\windows\x64\runner\Release"
#endif

#ifndef OutputDir
  #define OutputDir RepoRoot + "\build\installers"
#endif

#define AppName "PyriteIDE"
#define AppExeName "pyrite_ide.exe"
#define AppPublisher "Pyrite Project"
#define AppUrl "https://pyrite.flowecho.org"

[Setup]
; A stable AppId is what lets a newer setup upgrade an existing install
; instead of landing beside it. Never regenerate it.
AppId={{A5DDB3C6-03B6-4312-84A8-62DB6A48554D}
AppName={#AppName}
AppVersion={#AppVersion}
; AppVersion is a three-part x.y.z, which Inno leaves out of the setup's file
; properties; pad it so Explorer can show a version for the installer itself.
VersionInfoVersion={#AppVersion}.0
AppVerName={#AppName} {#AppVersion}
AppPublisher={#AppPublisher}
AppPublisherURL={#AppUrl}
AppSupportURL={#AppUrl}
AppUpdatesURL={#AppUrl}
DefaultDirName={autopf}\{#AppName}
DefaultGroupName={#AppName}
DisableProgramGroupPage=yes
AllowNoIcons=yes
; Per-user install by default (no UAC prompt, matches the app's LOCALAPPDATA
; logging), while still offering an all-users install through the dialog.
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
OutputDir={#OutputDir}
OutputBaseFilename={#AppName}-{#AppVersion}-windows-x64-setup
SetupIconFile={#RepoRoot}\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#AppExeName}
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
; The Flutter Windows runner and the bundled Python runtime are x64 only.
; Use `x64compatible` (Inno Setup 6.3+): plain `x64` is deprecated and warns,
; and this spelling also covers ARM64 Windows, where x64 runs emulated.
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
; README promises Windows 10 1607 (build 14393) and newer.
MinVersion=10.0.14393

[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"; Flags: unchecked

[Files]
; The whole Release folder: pyrite_ide.exe, the Flutter DLLs, the Rust plugin
; DLLs and the unpacked Python runtime under data\.
Source: "{#SourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#AppName}"; Filename: "{app}\{#AppExeName}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExeName}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#AppExeName}"; Description: "{cm:LaunchProgram,{#AppName}}"; Flags: nowait postinstall skipifsilent
