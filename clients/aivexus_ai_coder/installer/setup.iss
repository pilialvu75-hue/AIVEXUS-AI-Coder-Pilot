[Setup]
AppId={{196F552C-AD0D-42C5-9D10-3464E08E9C0B}
AppName=AIVEXUS AI Coder
AppVersion=0.1.0
DefaultDirName={localappdata}\Programs\AIVEXUS AI Coder
DefaultGroupName=AIVEXUS AI Coder
PrivilegesRequired=lowest
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
OutputBaseFilename=AIVEXUS-AI-Coder-Setup
Compression=lzma2
SolidCompression=yes
CloseApplications=yes
RestartApplications=no
[Files]
Source: "..\build\windows\x64\runner\Release\*"; DestDir: "{app}"; Flags: recursesubdirs createallsubdirs ignoreversion
[Icons]
Name: "{group}\AIVEXUS AI Coder"; Filename: "{app}\aivexus_ai_coder.exe"
Name: "{autodesktop}\AIVEXUS AI Coder"; Filename: "{app}\aivexus_ai_coder.exe"; Tasks: desktopicon
[Tasks]
Name: desktopicon; Description: "Create a desktop shortcut"
