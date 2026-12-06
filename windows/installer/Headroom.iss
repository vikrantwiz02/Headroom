; Per-user installer for Headroom. No administrator rights needed.
; Build: iscc /DAppVersion=1.3.0 /DSourceX64=..\dist\win-x64 /DSourceArm64=..\dist\win-arm64 Headroom.iss

#ifndef AppVersion
  #define AppVersion "1.3.0"
#endif
#ifndef SourceX64
  #define SourceX64 "..\dist\win-x64"
#endif
#ifndef SourceArm64
  #define SourceArm64 "..\dist\win-arm64"
#endif

[Setup]
AppId={{6A3C1E52-4B7D-4E0F-9C2B-8D1E5F3A7B90}
AppName=Headroom
AppVersion={#AppVersion}
AppVerName=Headroom {#AppVersion}
AppPublisher=Vikrant Kumar
AppPublisherURL=https://github.com/vikrantwiz02/Headroom
AppSupportURL=https://github.com/vikrantwiz02/Headroom/issues
DefaultDirName={localappdata}\Programs\Headroom
DisableProgramGroupPage=yes
DisableDirPage=yes
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible arm64
ArchitecturesInstallIn64BitMode=x64compatible arm64
OutputDir=..\dist
OutputBaseFilename=Headroom-{#AppVersion}-Setup
SetupIconFile=..\src\Headroom\Assets\Headroom.ico
UninstallDisplayIcon={app}\Headroom.exe
UninstallDisplayName=Headroom
LicenseFile=..\..\LICENSE
Compression=lzma2/max
SolidCompression=yes
WizardStyle=modern
CloseApplications=force
RestartApplications=no

[Files]
Source: "{#SourceX64}\Headroom.exe"; DestDir: "{app}"; Check: not IsArm64; Flags: ignoreversion
Source: "{#SourceArm64}\Headroom.exe"; DestDir: "{app}"; Check: IsArm64; Flags: ignoreversion

[Icons]
Name: "{userprograms}\Headroom"; Filename: "{app}\Headroom.exe"

[Registry]
; Headroom adds itself to sign-in on first launch. Remove that entry on uninstall.
Root: HKCU; Subkey: "Software\Microsoft\Windows\CurrentVersion\Run"; ValueType: none; ValueName: "Headroom"; Flags: uninsdeletevalue dontcreatekey

[Run]
Filename: "{app}\Headroom.exe"; Description: "Open Headroom"; Flags: nowait postinstall skipifsilent

[UninstallRun]
Filename: "{sys}\taskkill.exe"; Parameters: "/im Headroom.exe /f"; Flags: runhidden; RunOnceId: "StopHeadroom"
