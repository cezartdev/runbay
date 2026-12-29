; Builds `build/Runbay-Setup.exe` from `build/Runbay.exe`, with Inno Setup 6.6 or later:
;
;     ISCC installer/runbay.iss
;
; - It installs for the current user, like everything Runbay does, so it needs no administrator. Only
;   installing WSL asks for one.
; - WSL counts as installed when its own package is there. `wsl.exe` comes with Windows even without it, and
;   running it to find out may leave it waiting for a key.
; - Windows restarts after installing WSL, and then it opens Runbay once, to go on with the engine.
; - Runbay itself quits and undoes what it changed in Windows (`--quit` and `--uninstall`): it knows what
;   that was. Files are only deleted here once it has finished.
; - Runbay updates itself by running this silently with `/UPDATE=1`, which opens it again at the end.
; - Uninstalling keeps the engine, with its containers, images and volumes, unless the user chooses to
;   delete it. A silent uninstall always keeps it, and installing Runbay again finds it.

#define Exe "..\build\Runbay.exe"
#define Major
#define Minor
#define Patch
#define Build
#expr GetVersionComponents(Exe, Major, Minor, Patch, Build)
#define Version Str(Major) + "." + Str(Minor) + "." + Str(Patch)
#define Repository "https://github.com/cezartdev/runbay"
#define RunOnce "Software\Microsoft\Windows\CurrentVersion\RunOnce"

[Setup]
AppId={{6D0B7C52-3E0B-4C1B-9E55-0C6B7E1D2A94}
AppName=Runbay
AppVersion={#Version}
UninstallDisplayName=Runbay
AppPublisher=Runbay
AppPublisherURL={#Repository}
AppSupportURL={#Repository}/issues
AppUpdatesURL={#Repository}/releases
VersionInfoVersion={#Version}
DefaultDirName={autopf}\Runbay
DisableProgramGroupPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64os
ArchitecturesInstallIn64BitMode=x64os
MinVersion=10.0.19041
OutputDir=..\build
OutputBaseFilename=Runbay-Setup
SetupIconFile=..\assets\runbay.ico
UninstallDisplayIcon={app}\Runbay.exe
WizardStyle=modern dynamic
WizardSmallImageFile=..\assets\runbay.png
WizardSmallImageFileDynamicDark=..\assets\runbay.png
ShowLanguageDialog=no
CloseApplications=force
RestartApplications=no
Compression=lzma2/max
SolidCompression=yes

[Languages]
Name: "en"; MessagesFile: "compiler:Default.isl"
Name: "es"; MessagesFile: "compiler:Languages\Spanish.isl"

[CustomMessages]
en.InstallWsl=Install WSL 2, the part of Windows that runs Linux. Docker needs it. Windows will ask for permission
es.InstallWsl=Instalar WSL 2, la parte de Windows que ejecuta Linux. Docker la necesita. Windows pedirá permiso
en.InstallingWsl=Installing WSL 2. It may take a few minutes...
es.InstallingWsl=Instalando WSL 2. Puede tardar unos minutos...
en.WslFailed=WSL 2 could not be installed. Runbay is installed, and you can try again from "Settings › Docker".
es.WslFailed=No se pudo instalar WSL 2. Runbay sí está instalado, y puedes volver a intentarlo en «Configuración › Docker».
en.NoVirtualization=Virtualization is turned off on this computer, and Docker does not work without it.%n%nTurn it on in the BIOS or UEFI, where it is usually called Intel VT-x, AMD-V or SVM. You can go on and install Runbay meanwhile.
es.NoVirtualization=La virtualización está desactivada en este equipo, y Docker no funciona sin ella.%n%nActívala en la BIOS o UEFI, donde suele llamarse Intel VT-x, AMD-V o SVM. Mientras tanto puedes seguir e instalar Runbay.
en.DeleteEngine=Do you also want to delete Runbay's Docker engine?%n%nYes: ALL its containers, images and volumes are deleted. This cannot be undone.%n%nNo: they are kept, and you will find them if you install Runbay again.
es.DeleteEngine=¿Quieres borrar también el motor de Docker de Runbay?%n%nSí: se borran TODOS sus contenedores, imágenes y volúmenes. No se puede deshacer.%n%nNo: se conservan, y los encontrarás si vuelves a instalar Runbay.
en.UninstallIncomplete=Runbay could not stop or remove its Docker engine, so its data has been left in:%n%n%1
es.UninstallIncomplete=Runbay no pudo detener o quitar su motor de Docker, así que sus datos se han dejado en:%n%n%1

[Tasks]
Name: "wsl"; Description: "{cm:InstallWsl}"; Check: not IsWslInstalled
Name: "desktopicon"; Description: "{cm:CreateDesktopIcon}"; Flags: unchecked

[Files]
Source: "{#Exe}"; DestDir: "{app}"; Flags: ignoreversion
Source: "..\LICENSE"; DestDir: "{app}"; DestName: "LICENSE.txt"; Flags: ignoreversion

[Icons]
Name: "{autoprograms}\Runbay"; Filename: "{app}\Runbay.exe"
Name: "{autodesktop}\Runbay"; Filename: "{app}\Runbay.exe"; Tasks: desktopicon

[Run]
Filename: "{app}\Runbay.exe"; Description: "{cm:LaunchProgram,Runbay}"; Flags: nowait postinstall skipifsilent
Filename: "{app}\Runbay.exe"; Flags: nowait; Check: IsUpdate

[Code]
var
  WslJustInstalled: Boolean;

function IsWslInstalled: Boolean;
begin
  Result := FileExists(ExpandConstant('{commonpf64}\WSL\wsl.exe'));
end;

function IsUpdate: Boolean;
begin
  Result := ExpandConstant('{param:UPDATE|0}') = '1';
end;

function IsVirtualizationOff: Boolean;
var
  Locator, Wmi, Found: Variant;
begin
  Result := False;
  try
    Locator := CreateOleObject('WbemScripting.SWbemLocator');
    Wmi := Locator.ConnectServer('.', 'root\CIMV2');
    Found := Wmi.ExecQuery('SELECT HypervisorPresent FROM Win32_ComputerSystem WHERE HypervisorPresent = TRUE');
    if Found.Count > 0 then
      Exit;
    Found := Wmi.ExecQuery('SELECT DeviceID FROM Win32_Processor WHERE VirtualizationFirmwareEnabled = TRUE');
    Result := Found.Count = 0;
  except
    Log('Virtualization is unknown: ' + GetExceptionMessage);
  end;
end;

function RunRunbay(const Parameters: String): Boolean;
var
  ExitCode: Integer;
begin
  Result := Exec(ExpandConstant('{app}\Runbay.exe'), Parameters, '', SW_HIDE, ewWaitUntilTerminated, ExitCode) and (ExitCode = 0);
  Log(Format('Runbay.exe %s: %d', [Parameters, ExitCode]));
end;

procedure InstallWsl;
var
  ExitCode: Integer;
begin
  WizardForm.StatusLabel.Caption := CustomMessage('InstallingWsl');
  WslJustInstalled := ShellExec('runas', ExpandConstant('{sys}\wsl.exe'), '--install --no-distribution', '', SW_SHOWNORMAL, ewWaitUntilTerminated, ExitCode) and (ExitCode = 0);
  if WslJustInstalled then
    RegWriteStringValue(HKCU, '{#RunOnce}', 'Runbay', '"' + ExpandConstant('{app}\Runbay.exe') + '"')
  else
    SuppressibleMsgBox(CustomMessage('WslFailed'), mbError, MB_OK, IDOK);
end;

function InitializeSetup: Boolean;
begin
  Result := True;
  if IsVirtualizationOff then
    SuppressibleMsgBox(CustomMessage('NoVirtualization'), mbInformation, MB_OK, IDOK);
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
begin
  Result := '';
  if FileExists(ExpandConstant('{app}\Runbay.exe')) then
    RunRunbay('--quit');
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if (CurStep = ssPostInstall) and WizardIsTaskSelected('wsl') then
    InstallWsl;
end;

function NeedRestart: Boolean;
begin
  Result := WslJustInstalled;
end;

procedure RemoveRunbay;
var
  Data: String;
  DeleteEngine: Boolean;
begin
  RegDeleteValue(HKCU, '{#RunOnce}', 'Runbay');
  Data := ExpandConstant('{localappdata}\Runbay');
  DeleteEngine := FileExists(Data + '\engine.txt') and
    (SuppressibleMsgBox(CustomMessage('DeleteEngine'), mbConfirmation, MB_YESNO or MB_DEFBUTTON2, IDNO) = IDYES);
  if DeleteEngine then begin
    if RunRunbay('--uninstall --delete-engine') then begin
      DelTree(Data, True, True, True);
      DelTree(ExpandConstant('{userappdata}\Runbay'), True, True, True);
      Exit;
    end;
  end else if RunRunbay('--uninstall') then begin
    DelTree(Data + '\bin', True, True, True);
    RemoveDir(Data);
    Exit;
  end;
  SuppressibleMsgBox(FmtMessage(CustomMessage('UninstallIncomplete'), [Data]), mbError, MB_OK, IDOK);
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
begin
  if CurUninstallStep = usUninstall then
    RemoveRunbay;
end;
