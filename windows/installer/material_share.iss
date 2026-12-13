; Inno Setup 6 script for Material Share (Windows x64)
; Build with: ISCC.exe windows\installer\material_share.iss

#define MyAppName "Material Share"
#define MyAppVersion "1.0.2757.0"
#define MyAppPublisher "Material Share"
#define MyAppExeName "material_share.exe"

[Setup]
AppId={{7A1E6B24-8E6A-47F2-9D1C-4C129D3B82A4}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppVerName={#MyAppName} {#MyAppVersion}
AppPublisher={#MyAppPublisher}
DefaultDirName={autopf}\MaterialShare
DefaultGroupName={#MyAppName}
AllowNoIcons=yes
PrivilegesRequired=lowest
PrivilegesRequiredOverridesAllowed=dialog
OutputDir=..\..\dist
OutputBaseFilename=MaterialShare-Setup-Windows-x64
SetupIconFile=..\..\windows\runner\resources\app_icon.ico
UninstallDisplayIcon={app}\{#MyAppExeName}
UninstallDisplayName={#MyAppName}
WizardStyle=modern dynamic
WizardImageFile=wizard_sidebar.bmp
WizardImageFileDynamicDark=wizard_sidebar.bmp
WizardSmallImageFile=wizard_small.png
WizardSmallImageFileDynamicDark=wizard_small.png
WizardImageStretch=yes
Compression=lzma2/ultra64
SolidCompression=yes
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
CloseApplications=yes
CloseApplicationsFilter={#MyAppExeName}
RestartApplications=no
DisableWelcomePage=no
ShowLanguageDialog=auto

[Languages]
Name: "russian"; MessagesFile: "compiler:Languages\Russian.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"

[CustomMessages]
russian.ContextMenuTask=Добавить «Отправить через Material Share» в контекстное меню Проводника
english.ContextMenuTask=Add "Send with Material Share" to Explorer context menu
russian.AutostartTask=Запускать Material Share автоматически при входе в систему (в трее)
english.AutostartTask=Launch Material Share automatically at startup (minimized to tray)
russian.IntegrationGroup=Интеграция с Windows:
english.IntegrationGroup=Windows integration:
russian.LaunchAfterInstall=Запустить Material Share
english.LaunchAfterInstall=Launch Material Share

[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"
Name: "contextmenu"; Description: "{cm:ContextMenuTask}"; GroupDescription: "{cm:IntegrationGroup}"
Name: "autostart"; Description: "{cm:AutostartTask}"; GroupDescription: "{cm:IntegrationGroup}"

[Files]
Source: "..\..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{autoprograms}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; IconFilename: "{app}\{#MyAppExeName}"
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; IconFilename: "{app}\{#MyAppExeName}"; Tasks: desktopicon

[Registry]
Root: HKA; Subkey: "Software\Classes\*\shell\MaterialShare"; ValueType: string; ValueData: "Отправить через Material Share"; Flags: uninsdeletekey; Tasks: contextmenu
Root: HKA; Subkey: "Software\Classes\*\shell\MaterialShare"; ValueType: string; ValueName: "Icon"; ValueData: """{app}\{#MyAppExeName}"",0"; Tasks: contextmenu
Root: HKA; Subkey: "Software\Classes\*\shell\MaterialShare\command"; ValueType: string; ValueData: """{app}\{#MyAppExeName}"" ""%1"""; Tasks: contextmenu
Root: HKA; Subkey: "Software\Classes\Directory\shell\MaterialShare"; ValueType: string; ValueData: "Отправить через Material Share"; Flags: uninsdeletekey; Tasks: contextmenu
Root: HKA; Subkey: "Software\Classes\Directory\shell\MaterialShare"; ValueType: string; ValueName: "Icon"; ValueData: """{app}\{#MyAppExeName}"",0"; Tasks: contextmenu
Root: HKA; Subkey: "Software\Classes\Directory\shell\MaterialShare\command"; ValueType: string; ValueData: """{app}\{#MyAppExeName}"" ""%1"""; Tasks: contextmenu
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: string; ValueName: "MaterialShare"; ValueData: """{app}\{#MyAppExeName}"" --minimized"; Flags: uninsdeletevalue; Tasks: autostart

[Run]
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchAfterInstall}"; Flags: nowait postinstall skipifsilent
