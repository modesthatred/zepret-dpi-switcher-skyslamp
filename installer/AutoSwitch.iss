; AutoSwitch (DPI Switcher) — Inno Setup installer script
; Build via AutoSwitch-MakePackage.ps1 -Installer or installer\Build-Installer.ps1.

#ifndef AppVersion
  #define AppVersion "0.0.0"
#endif
#ifndef StageDir
  #define StageDir "..\dist\_stage"
#endif

#define AppName "AutoSwitch (DPI Switcher)"
#define AppPublisher "modesthatred"
#define AppURL "https://github.com/modesthatred/zepret-dpi-switcher-skyslamp"
#define AppExeName "AutoSwitch.exe"

[Setup]
AppId={{8F3E1B6A-2C4D-4E7B-9A11-5D6C3B2E9F40}
AppName={#AppName}
AppVersion={#AppVersion}
AppVerName={#AppName} {#AppVersion}
AppPublisher={#AppPublisher}
AppPublisherURL={#AppURL}
AppSupportURL={#AppURL}/issues
AppUpdatesURL={#AppURL}/releases
VersionInfoVersion={#AppVersion}
VersionInfoCompany={#AppPublisher}
VersionInfoDescription={#AppName} Setup
DefaultDirName={autopf}\AutoSwitch
DefaultGroupName=DPI Switcher (AutoSwitch)
DisableProgramGroupPage=yes
PrivilegesRequired=admin
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputDir=..\dist
OutputBaseFilename=AutoSwitch-Setup-v{#AppVersion}
SetupIconFile=..\launcher\AutoSwitch.ico
UninstallDisplayIcon={app}\AutoSwitch.exe
UninstallDisplayName={#AppName}
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
LicenseFile=..\LICENSE
CloseApplications=no
RestartApplications=no

[Languages]
Name: "russian"; MessagesFile: "compiler:Languages\Russian.isl"

[Tasks]
Name: "autostart"; Description: "Запускать AutoSwitch при входе в Windows (значок в трее, без UAC)"; GroupDescription: "Автозапуск:"
Name: "desktopicon"; Description: "Создать ярлык на рабочем столе"; GroupDescription: "Ярлыки:"; Flags: unchecked

[Files]
Source: "{#StageDir}\*"; DestDir: "{app}"; Excludes: "AutoSwitch-MakePackage.ps1"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\AutoSwitch (DPI Switcher)"; Filename: "{app}\AutoSwitch.exe"; IconFilename: "{app}\AutoSwitch.exe"; Comment: "Запустить AutoSwitch (значок в трее)"
Name: "{group}\Как установить расширение (инструкция)"; Filename: "{app}\EXTENSION-INSTALL.md"; Comment: "Пошаговая инструкция для расширения AutoSwitch Reporter"
Name: "{group}\Удалить AutoSwitch"; Filename: "{uninstallexe}"
Name: "{autodesktop}\AutoSwitch (DPI Switcher)"; Filename: "{app}\AutoSwitch.exe"; IconFilename: "{app}\AutoSwitch.exe"; Tasks: desktopicon

[Run]
Filename: "powershell.exe"; Parameters: "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File ""{app}\installer\install-zapret.ps1"" -InstallDir ""{app}"" {code:GetAutostartArg}"; WorkingDir: "{app}"; StatusMsg: "Скачивание и распаковка zapret (последний релиз с GitHub)..."; Flags: runhidden waituntilterminated
Filename: "{app}\AutoSwitch.exe"; Description: "Запустить DPI Switcher сейчас (значок появится в трее)"; WorkingDir: "{app}"; Flags: nowait postinstall skipifsilent

[UninstallRun]
Filename: "powershell.exe"; Parameters: "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File ""{app}\installer\cleanup.ps1"" -InstallDir ""{app}"""; WorkingDir: "{app}"; Flags: runhidden waituntilterminated; RunOnceId: "AutoSwitchCleanup"

[UninstallDelete]
Type: files; Name: "{app}\AutoSwitch.log"
Type: files; Name: "{app}\AutoSwitch.stats.json"
Type: files; Name: "{app}\zapret-install.log"
Type: files; Name: "{app}\zapret-install.ok"
Type: filesandordirs; Name: "{app}\logs"

[Code]
function GetAutostartArg(Param: String): String;
begin
  if WizardIsTaskSelected('autostart') then
    Result := '-Autostart'
  else
    Result := '-NoAutostart';
end;
