; Inno Setup 6 script for Material Share (Windows x64)
; Build with: ISCC.exe windows\installer\material_share.iss

#define MyAppName "Material Share"
#define MyAppVersion "1.0.2757.0"
#define MyAppPublisher "Gitveu"
#define MyAppURL "https://github.com/Gitveu/MaterialShare"
#define MyAppExeName "material_share.exe"

[Setup]
AppId={{7A1E6B24-8E6A-47F2-9D1C-4C129D3B82A4}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppVerName={#MyAppName} {#MyAppVersion}
AppPublisher={#MyAppPublisher}
AppPublisherURL={#MyAppURL}
AppSupportURL={#MyAppURL}/issues
AppUpdatesURL={#MyAppURL}/releases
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
russian.AppRunningUninstall=Material Share сейчас запущен (возможно, свёрнут в системный трей).%n%nНажмите «ОК», чтобы закрыть приложение и полностью удалить его, или «Отмена» для выхода.
english.AppRunningUninstall=Material Share is currently running (it may be minimized to the system tray).%n%nClick OK to close it and remove the application completely, or Cancel to abort.
russian.AppRunningInstall=Material Share сейчас запущен (возможно, свёрнут в системный трей).%n%nНажмите «ОК», чтобы закрыть приложение и продолжить установку, или «Отмена» для выхода.
english.AppRunningInstall=Material Share is currently running (it may be minimized to the system tray).%n%nClick OK to close it and continue installation, or Cancel to abort.
russian.AppCloseFailed=Не удалось закрыть запущенный процесс Material Share. Закройте его вручную (через трей или Диспетчер задач) и повторите попытку.
english.AppCloseFailed=Failed to close the running Material Share process. Please close it manually (from the system tray or Task Manager) and try again.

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

[UninstallDelete]
Type: filesandordirs; Name: "{app}"

[Code]
const
  AppMutexName = 'Local\MaterialShareAppMutex';

function IsAppRunning(): Boolean;
var
  ResultCode: Integer;
begin
  if CheckForMutexes(AppMutexName) then
  begin
    Result := True;
    Exit;
  end;

  Result := False;
  if Exec(
    ExpandConstant('{cmd}'),
    '/C tasklist /FI "IMAGENAME eq {#MyAppExeName}" /NH | find /I "{#MyAppExeName}" > nul',
    '',
    SW_HIDE,
    ewWaitUntilTerminated,
    ResultCode
  ) then
    Result := (ResultCode = 0);
end;

function CloseRunningApp(): Boolean;
var
  ResultCode, Attempts: Integer;
begin
  Exec(
    ExpandConstant('{sys}\taskkill.exe'),
    '/F /T /IM {#MyAppExeName}',
    '',
    SW_HIDE,
    ewWaitUntilTerminated,
    ResultCode
  );
  Attempts := 0;
  while IsAppRunning() and (Attempts < 30) do
  begin
    Sleep(200);
    Attempts := Attempts + 1;
  end;
  // Let Windows release file handles on DLLs after process termination.
  Sleep(500);
  Result := not IsAppRunning();
end;

function InitializeUninstall(): Boolean;
begin
  Result := True;
  if IsAppRunning() then
  begin
    if not UninstallSilent() then
    begin
      if MsgBox(CustomMessage('AppRunningUninstall'), mbConfirmation, MB_OKCANCEL) <> IDOK then
      begin
        Result := False;
        Exit;
      end;
    end;
    if not CloseRunningApp() then
    begin
      if not UninstallSilent() then
        MsgBox(CustomMessage('AppCloseFailed'), mbError, MB_OK);
      Result := False;
      Exit;
    end;
  end;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  AppDir: String;
begin
  if CurUninstallStep = usUninstall then
  begin
    // Safety net if the user relaunched the app during the confirmation prompt.
    if IsAppRunning() then
      CloseRunningApp();
  end
  else if CurUninstallStep = usPostUninstall then
  begin
    AppDir := ExpandConstant('{app}');
    if DirExists(AppDir) then
      DelTree(AppDir, True, True, True);
  end;
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  Result := '';
  if IsAppRunning() then
  begin
    if not WizardSilent() then
    begin
      if MsgBox(CustomMessage('AppRunningInstall'), mbConfirmation, MB_OKCANCEL) <> IDOK then
      begin
        Result := CustomMessage('AppRunningInstall');
        Exit;
      end;
    end;
    if not CloseRunningApp() then
    begin
      Result := CustomMessage('AppCloseFailed');
      Exit;
    end;
  end;
end;
