param([Parameter(Mandatory)][string]$SetupPath, [string]$ExpectedVersion)
$ErrorActionPreference = 'Stop'
$setup = (Resolve-Path -LiteralPath $SetupPath).Path
$dir = Join-Path $env:RUNNER_TEMP ('ai-coder-install-' + [Guid]::NewGuid().ToString('N'))
$desktop = [Environment]::GetFolderPath('Desktop')
$shortcut = Join-Path $desktop 'AIVEXUS AI Coder.lnk'
if ((Test-Path $dir) -or (Test-Path $shortcut)) { throw 'Existing installer smoke state' }
$installLog = Join-Path $env:RUNNER_TEMP 'native-ai-coder-install.log'
$uninstallLog = Join-Path $env:RUNNER_TEMP 'native-ai-coder-uninstall.log'
$exe = Join-Path $dir 'aivexus_ai_coder.exe'
$uninstaller = Join-Path $dir 'unins000.exe'
function Install-Client {
  $process = Start-Process $setup -ArgumentList @('/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART','/TASKS=desktopicon',('/DIR="' + $dir + '"'),('/LOG="' + $installLog + '"')) -PassThru -Wait
  if ($process.ExitCode -ne 0) { throw "Setup failed: $($process.ExitCode)" }
  foreach ($file in @('aivexus_ai_coder.exe','flutter_windows.dll','data/flutter_assets/AssetManifest.bin','data/flutter_assets/NOTICES.Z','unins000.exe')) {
    if (!(Test-Path (Join-Path $dir $file))) { throw "Missing installed file: $file" }
  }
  if ($ExpectedVersion) {
    $parts = $ExpectedVersion.Split('+')
    $base = $parts[0].Split('-')[0]
    $expected = "$base.$($parts[1])"
    $info = (Get-Item -LiteralPath $exe).VersionInfo
    $numeric = "$($info.FileMajorPart).$($info.FileMinorPart).$($info.FileBuildPart).$($info.FilePrivatePart)"
    if ($numeric -ne $expected) { throw 'Installed client numeric version mismatch' }
    # package_info_plus 10.2.2 reads ProductVersion and splits on '+';
    # the numeric resource alone cannot establish prerelease/build identity.
    if ($info.ProductVersion -cne $ExpectedVersion) { throw 'Installed client ProductVersion mismatch' }
    Write-Host "Installed version resource: $numeric; product version: $($info.ProductVersion)"
  }
  if (!(Test-Path $shortcut)) { throw 'Desktop shortcut missing' }
  $shell = New-Object -ComObject WScript.Shell
  $link = $shell.CreateShortcut($shortcut)
  if ($link.TargetPath -ine $exe) { throw 'Desktop shortcut has wrong target' }
}
function Start-Client {
  $process = Start-Process $exe -WorkingDirectory $dir -PassThru
  try {
    Start-Sleep -Seconds 5
    $process.Refresh()
    if ($process.HasExited) { throw "Client exited during startup: $($process.ExitCode)" }
    $deadline = (Get-Date).AddSeconds(15)
    while (!$process.MainWindowHandle -and (Get-Date) -lt $deadline) {
      Start-Sleep -Milliseconds 500
      $process.Refresh()
      if ($process.HasExited) { throw "Client exited during startup: $($process.ExitCode)" }
    }
    if (!$process.MainWindowHandle -or $process.MainWindowTitle -ne 'AIVEXUS AI Coder') { throw 'Expected native application window missing' }
    Write-Host "Verified native window: $($process.MainWindowTitle)"
  } finally {
    $process.Refresh()
    if (!$process.HasExited) {
      $null = $process.CloseMainWindow()
      if (!$process.WaitForExit(10000)) { $process.Kill(); $process.WaitForExit() }
    }
  }
}
try {
  Install-Client
  $initialHash = (Get-FileHash $exe -Algorithm SHA256).Hash
  Start-Client
  # Reinstall exact candidate and verify unchanged executable/shortcut.
  Install-Client
  if ((Get-FileHash $exe -Algorithm SHA256).Hash -ne $initialHash) { throw 'Reinstallation altered executable' }
  Start-Client
} finally {
  if (Test-Path $uninstaller) {
    $process = Start-Process $uninstaller -ArgumentList @('/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART',('/LOG="' + $uninstallLog + '"')) -PassThru -Wait
    if ($process.ExitCode -ne 0) { throw "Uninstall failed: $($process.ExitCode)" }
  }
}
if ((Test-Path $exe) -or (Test-Path $shortcut)) { throw 'Uninstall left application or shortcut behind' }
Write-Host 'PASS: fresh setup, native launch, reinstall, native launch, uninstall'
