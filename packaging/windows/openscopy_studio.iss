; OpenScopy Studio Windows x64 installer definition (Inno Setup 6).
; Invoked by scripts/package_installer_win64.ps1 with /DAppVersion, /DAppNumericVersion, /DStageDir, /DOutputDir, /DRepoRoot.

#ifndef AppVersion
  #define AppVersion "0.1.0"
#endif
#ifndef AppNumericVersion
  #define AppNumericVersion "0.1.0.0"
#endif
#ifndef StageDir
  #error "StageDir must be defined via /DStageDir=<path>"
#endif
#ifndef OutputDir
  #error "OutputDir must be defined via /DOutputDir=<path>"
#endif
#ifndef RepoRoot
  #error "RepoRoot must be defined via /DRepoRoot=<path>"
#endif

#define AppName "OpenScopy Studio"
#define AppPublisher "OpenScopy Contributors"
#define AppURL "https://github.com/griffin-zh/openscopy"
#define AppExeName "openscopy_studio.exe"

[Setup]
; Fixed GUID enables clean in-place upgrades across releases.
AppId={{9B4E7C12-4F58-4D1E-8C2A-7F1A2D6E3B90}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion}
AppPublisher={#AppPublisher}
AppPublisherURL={#AppURL}
AppSupportURL={#AppURL}/issues
AppUpdatesURL={#AppURL}/releases
VersionInfoVersion={#AppNumericVersion}
VersionInfoProductName={#AppName}
VersionInfoProductVersion={#AppNumericVersion}
DefaultDirName={autopf}\{#AppName}
DefaultGroupName={#AppName}
AllowNoIcons=yes
LicenseFile={#RepoRoot}\LICENSE
OutputDir={#OutputDir}
OutputBaseFilename=OpenScopy-Studio-v{#AppVersion}-win64-setup
SetupIconFile={#RepoRoot}\app\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#AppExeName}
UninstallDisplayName={#AppName}
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
; Default to per-user install (no admin required); allow switching to all-users via wizard or CLI.
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog commandline
WizardStyle=modern
DisableProgramGroupPage=yes
CloseApplications=yes
RestartApplications=no
Compression=lzma2/max
SolidCompression=yes
ShowLanguageDialog=auto

[Languages]
Name: "en"; MessagesFile: "compiler:Default.isl"
#ifdef HasChineseSimplified
Name: "zh"; MessagesFile: "{#ChineseSimplifiedIsl}"
#endif

[CustomMessages]
en.LaunchApp=Launch {#AppName}
#ifdef HasChineseSimplified
zh.LaunchApp=立即启动 {#AppName}
#endif

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"

[Files]
Source: "{#StageDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#AppName}"; Filename: "{app}\{#AppExeName}"; WorkingDir: "{app}"
Name: "{autodesktop}\{#AppName}"; Filename: "{app}\{#AppExeName}"; WorkingDir: "{app}"; Tasks: desktopicon

[Run]
Filename: "{app}\{#AppExeName}"; Description: "{cm:LaunchApp}"; WorkingDir: "{app}"; Flags: nowait postinstall skipifsilent
