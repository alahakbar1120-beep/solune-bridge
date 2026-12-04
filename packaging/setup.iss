#ifndef Bundle
  #error Bundle directory is required
#endif
#ifndef ReleaseDir
  #error Release directory is required
#endif
#ifndef AppVersion
  #define AppVersion "1.0.0"
#endif

[Setup]
AppId={{677D7657-A9DF-4C5E-96CA-2E347499CE9D}
AppName=Solune Bridge
AppVersion={#AppVersion}
AppPublisher=Solune
DefaultDirName={localappdata}\Programs\Solune Bridge
DefaultGroupName=Solune Bridge
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
MinVersion=10.0.22000
CloseApplications=yes
OutputDir={#ReleaseDir}
OutputBaseFilename=SoluneBridge-Setup
UninstallDisplayIcon={app}\SoluneBridge.exe
SetupIconFile=..\windows\runner\resources\app_icon.ico
Compression=lzma2
SolidCompression=yes
WizardStyle=modern

[Languages]
Name: "russian"; MessagesFile: "compiler:Languages\Russian.isl"
Name: "english"; MessagesFile: "compiler:Default.isl"

[Files]
Source: "{#Bundle}\*"; DestDir: "{app}"; Flags: ignoreversion recursesubdirs createallsubdirs

[Icons]
Name: "{group}\Solune Bridge"; Filename: "{app}\SoluneBridge.exe"

[Run]
Filename: "{app}\SoluneBridge.exe"; Description: "{cm:LaunchProgram,Solune Bridge}"; Flags: nowait postinstall skipifsilent
