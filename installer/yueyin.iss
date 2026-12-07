; LukMusic 独立安装器，沿用已有应用身份以支持覆盖升级。
#include "ik_version.iss"
#ifdef GateAppName
  #undef MyAppName
  #define MyAppName GateAppName
#endif
#define MyAppExeName "lukmusic.exe"
#define PreviousAppExeName "ik_music.exe"
#define LegacyAppExeName "yueyin_music.exe"
#ifndef MyAppSourceDir
#define MyAppSourceDir "..\build\windows\x64\runner\Release"
#endif
#ifndef MyAppId
#define MyAppId "54A778C9-2261-4E1F-BA89-EE68844DA7AA"
#endif
#ifndef MyOutputDir
#define MyOutputDir "..\build\lukmusic-release"
#endif
[Setup]
AppId={{{#MyAppId}}
AppName={#MyAppName}
AppVersion={#MyAppVersion}
AppPublisher=LukMusic Contributors
AppPublisherURL=https://github.com/sun-dove/lukmusic
DefaultDirName={localappdata}\Programs\lukmusic
; 普通单EXE升级保留原目录；迁移脚本先正常卸载旧登记后用 /DIR 指定新位置。
UsePreviousAppDir=yes
DefaultGroupName={#MyAppName}
UsePreviousGroup=no
DisableDirPage=no
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir={#MyOutputDir}
OutputBaseFilename=LukMusic-Setup-{#MyAppVersion}-x64
SetupIconFile=..\windows\runner\resources\lukmusic.ico
UninstallDisplayIcon={app}\{#MyAppExeName}
UninstallDisplayName={#MyAppName}
CloseApplications=yes
RestartApplications=no
LicenseFile=..\LICENSE
Compression=lzma2
SolidCompression=yes
WizardStyle=modern
[Languages]
Name: "english"; MessagesFile: "compiler:Default.isl"
#if FileExists(AddBackslash(CompilerPath) + "Languages\ChineseSimplified.isl")
Name: "chinesesimplified"; MessagesFile: "compiler:Languages\ChineseSimplified.isl"
#endif
[Tasks]
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; GroupDescription: "{cm:AdditionalIcons}"
[Files]
Source: "{#MyAppSourceDir}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs
[InstallDelete]
Type: files; Name: "{app}\{#PreviousAppExeName}"
Type: files; Name: "{app}\{#LegacyAppExeName}"
Type: files; Name: "{app}\ik.ico"
Type: files; Name: "{app}\ik_kugou_worker.exe"
Type: files; Name: "{app}\ik_install_migration.ps1"
Type: files; Name: "{app}\data\lx-host\YueyinLxHost.exe"
[Icons]
Name: "{group}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; WorkingDir: "{app}"; IconFilename: "{app}\lukmusic.ico"; Check: CanCreateBrandShortcut('{group}\{#MyAppName}.lnk')
Name: "{autodesktop}\{#MyAppName}"; Filename: "{app}\{#MyAppExeName}"; WorkingDir: "{app}"; IconFilename: "{app}\lukmusic.ico"; Check: ShouldCreateDesktopShortcut
[Run]
Filename: "{app}\{#MyAppExeName}"; Description: "{cm:LaunchProgram,{#MyAppName}}"; Flags: nowait postinstall skipifsilent
[Code]
function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  PreviousDirectory: String;
begin
  Result := '';
  if RegQueryStringValue(HKCU,
    'Software\Microsoft\Windows\CurrentVersion\Uninstall\{{#MyAppId}}_is1',
    'InstallLocation', PreviousDirectory) then begin
    if (PreviousDirectory <> '') and
       (CompareText(RemoveBackslashUnlessRoot(PreviousDirectory),
        RemoveBackslashUnlessRoot(ExpandConstant('{app}'))) <> 0) then
      Result := '检测到 {#MyAppName} 的已有版本安装在 ' + PreviousDirectory + '。普通升级请使用这个目录。需要迁移到新目录时，请先使用随包 LukMusic-install-migration.ps1 进行快照、卸载和安装，避免旧卸载器破坏新登记。';
  end;
end;

function InitializeSetup(): Boolean;
begin
  Result := FileExists(ExpandConstant('{sys}\msvcp140.dll')) and FileExists(ExpandConstant('{sys}\vcruntime140.dll'));
  if not Result then
    MsgBox('请先安装微软 Visual C++ 2015-2022 x64 运行库，然后重新运行安装器。下载说明：https://learn.microsoft.com/cpp/windows/latest-supported-vc-redist', mbInformation, MB_OK);
end;

function IsCurrentInstallationShortcut(const ShortcutPath: String): Boolean;
var
  Shell, Shortcut: Variant;
begin
  Result := False;
  if not FileExists(ShortcutPath) then Exit;
  try
    Shell := CreateOleObject('WScript.Shell');
    Shortcut := Shell.CreateShortcut(ShortcutPath);
    Result := (CompareText(Shortcut.TargetPath, ExpandConstant('{app}\{#MyAppExeName}')) = 0) or
      (CompareText(Shortcut.TargetPath, ExpandConstant('{app}\{#PreviousAppExeName}')) = 0) or
      (CompareText(Shortcut.TargetPath, ExpandConstant('{app}\{#LegacyAppExeName}')) = 0);
  except
    Log('快捷方式目标无法核对，保留该文件。');
  end;
end;

function CanCreateBrandShortcut(const ShortcutPath: String): Boolean;
var
  ResolvedPath: String;
begin
  ResolvedPath := ExpandConstant(ShortcutPath);
  Result := not FileExists(ResolvedPath) or IsCurrentInstallationShortcut(ResolvedPath);
  if not Result then
    Log('同名快捷方式指向其他目标，保留该文件。');
end;

function ShouldCreateDesktopShortcut(): Boolean;
var
  ShortcutPath: String;
  HasDesktopShortcut: Boolean;
begin
  ShortcutPath := ExpandConstant('{autodesktop}\{#MyAppName}.lnk');
  HasDesktopShortcut := IsCurrentInstallationShortcut(ShortcutPath);
#ifndef GateAppName
  HasDesktopShortcut := HasDesktopShortcut or
    IsCurrentInstallationShortcut(ExpandConstant('{autodesktop}\IK Music.lnk')) or
    IsCurrentInstallationShortcut(ExpandConstant('{autodesktop}\ik.lnk')) or
    IsCurrentInstallationShortcut(ExpandConstant('{autodesktop}\DJ Music.lnk')) or
    IsCurrentInstallationShortcut(ExpandConstant('{autodesktop}\乐音音乐.lnk')) or
    IsCurrentInstallationShortcut(ExpandConstant('{autodesktop}\悦音音乐.lnk')) or
    IsCurrentInstallationShortcut(ExpandConstant('{autodesktop}\Meizuo Music.lnk')) or
    IsCurrentInstallationShortcut(ExpandConstant('{autodesktop}\MZ Music.lnk'));
#endif
  Result := CanCreateBrandShortcut(ShortcutPath) and
    (WizardIsTaskSelected('desktopicon') or HasDesktopShortcut);
end;

procedure RemovePreviousBrandShortcut(const ShortcutPath: String);
var
  Shell, Shortcut: Variant;
begin
  if not FileExists(ShortcutPath) then Exit;
  try
    Shell := CreateOleObject('WScript.Shell');
    Shortcut := Shell.CreateShortcut(ShortcutPath);
    if (CompareText(Shortcut.TargetPath, ExpandConstant('{app}\{#MyAppExeName}')) = 0) or
       (CompareText(Shortcut.TargetPath, ExpandConstant('{app}\{#PreviousAppExeName}')) = 0) or
       (CompareText(Shortcut.TargetPath, ExpandConstant('{app}\{#LegacyAppExeName}')) = 0) then
      DeleteFile(ShortcutPath);
  except
    Log('旧快捷方式目标无法核对，保留该文件。');
  end;
end;

procedure UpdateExistingDesktopShortcut();
var
  ShortcutPath: String;
  Shell, Shortcut: Variant;
begin
  ShortcutPath := ExpandConstant('{autodesktop}\{#MyAppName}.lnk');
  if not FileExists(ShortcutPath) then Exit;
  try
    Shell := CreateOleObject('WScript.Shell');
    Shortcut := Shell.CreateShortcut(ShortcutPath);
    if (CompareText(Shortcut.TargetPath, ExpandConstant('{app}\{#PreviousAppExeName}')) = 0) or
       (CompareText(Shortcut.TargetPath, ExpandConstant('{app}\{#LegacyAppExeName}')) = 0) then begin
      Shortcut.TargetPath := ExpandConstant('{app}\{#MyAppExeName}');
      Shortcut.WorkingDirectory := ExpandConstant('{app}');
      Shortcut.IconLocation := ExpandConstant('{app}\lukmusic.ico') + ',0';
      Shortcut.Save();
    end;
  except
    Log('已有桌面快捷方式无法更新。');
  end;
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep = ssPostInstall then
    UpdateExistingDesktopShortcut();
#ifndef GateAppName
  if CurStep = ssPostInstall then begin
    if IsCurrentInstallationShortcut(ExpandConstant('{autodesktop}\{#MyAppName}.lnk')) then begin
      RemovePreviousBrandShortcut(ExpandConstant('{autodesktop}\IK Music.lnk'));
      RemovePreviousBrandShortcut(ExpandConstant('{autodesktop}\ik.lnk'));
      RemovePreviousBrandShortcut(ExpandConstant('{autodesktop}\DJ Music.lnk'));
      RemovePreviousBrandShortcut(ExpandConstant('{autodesktop}\乐音音乐.lnk'));
      RemovePreviousBrandShortcut(ExpandConstant('{autodesktop}\悦音音乐.lnk'));
      RemovePreviousBrandShortcut(ExpandConstant('{autodesktop}\Meizuo Music.lnk'));
      RemovePreviousBrandShortcut(ExpandConstant('{autodesktop}\MZ Music.lnk'));
    end;
    if IsCurrentInstallationShortcut(ExpandConstant('{group}\{#MyAppName}.lnk')) then begin
      RemovePreviousBrandShortcut(ExpandConstant('{userprograms}\IK Music\IK Music.lnk'));
      RemovePreviousBrandShortcut(ExpandConstant('{userprograms}\ik\ik.lnk'));
      RemovePreviousBrandShortcut(ExpandConstant('{userprograms}\DJ Music\DJ Music.lnk'));
      RemovePreviousBrandShortcut(ExpandConstant('{userprograms}\乐音音乐\乐音音乐.lnk'));
      RemovePreviousBrandShortcut(ExpandConstant('{userprograms}\悦音音乐\悦音音乐.lnk'));
      RemovePreviousBrandShortcut(ExpandConstant('{userprograms}\Meizuo Music\Meizuo Music.lnk'));
      RemovePreviousBrandShortcut(ExpandConstant('{userprograms}\MZ Music\MZ Music.lnk'));
      RemoveDir(ExpandConstant('{userprograms}\IK Music'));
      RemoveDir(ExpandConstant('{userprograms}\乐音音乐'));
      RemoveDir(ExpandConstant('{userprograms}\悦音音乐'));
      RemoveDir(ExpandConstant('{userprograms}\Meizuo Music'));
      RemoveDir(ExpandConstant('{userprograms}\MZ Music'));
      RemoveDir(ExpandConstant('{userprograms}\DJ Music'));
      RemoveDir(ExpandConstant('{userprograms}\ik'));
    end;
  end;
#endif
end;
