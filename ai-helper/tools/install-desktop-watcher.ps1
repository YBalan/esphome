#!/usr/bin/env pwsh
<#
Installs the Claude desktop window watcher for the current user (claude-desktop-watcher/README.md): the semaphore then
follows the Chat and Projects of the Claude desktop app, which run no hooks. Copies it to ~/.ai-helper/desktop-watcher,
starts it and makes it start at sign-in (Windows: Startup folder; macOS: LaunchAgent; Linux: ~/.config/autostart).
No admin rights.
  Windows:       powershell -NoProfile -ExecutionPolicy Bypass -File install-desktop-watcher.ps1 [-Uninstall]
  macOS / Linux: pwsh -NoProfile -File install-desktop-watcher.ps1 [-Uninstall]
It needs the hooks' status script, so install the hooks first (install-usb, install-webhook or install-mqtt).
Keep this file ASCII.
#>
param(
  [switch]$Uninstall,
  [switch]$Check,   # -Uninstall -Check: only list (exit 3 = something is installed, else 0)
  [ValidateSet('claude', 'devin')][string]$App = 'claude'   # devin: install-devin-watcher.ps1
)

$ErrorActionPreference = 'Stop'
$onWindows = ($PSVersionTable.PSVersion.Major -lt 6) -or [bool]$IsWindows
$userHome = if ($onWindows) { $env:USERPROFILE } else { $HOME }
$source = Join-Path $PSScriptRoot 'claude-desktop-watcher'
$folder = if ($App -eq 'devin') { 'devin-watcher' } else { 'desktop-watcher' }
$title = if ($App -eq 'devin') { 'Devin' } else { 'desktop' }
$dir = Join-Path $userHome ".ai-helper/$folder"
$name = 'ai-helper-desktop-watch.ps1'
$script = Join-Path $dir $name
$files = $name, 'ai-helper-buttons-mac.swift', 'ai-helper-buttons-linux.py', 'README.md'
$label = "com.ai-helper.$folder"
if ($onWindows) {
  $script = $script.Replace('/', '\')
  $startup = [Environment]::GetFolderPath('Startup')
  # '' when USERPROFILE points elsewhere (the sandbox tests): the folder below that profile then, not an error
  if (-not $startup) { $startup = Join-Path $userHome 'AppData\Roaming\Microsoft\Windows\Start Menu\Programs\Startup' }
  $autostart = Join-Path $startup "AI Helper $title watcher.lnk"
} elseif ($IsMacOS) {
  $autostart = Join-Path $userHome "Library/LaunchAgents/$label.plist"
} else {
  $autostart = Join-Path $userHome ".config/autostart/ai-helper-$folder.desktop"
  $appOverrides = Join-Path $userHome '.local/share/applications'
}

# stop a running copy (only the one installed here)
function Stop-Watcher {
  if ($onWindows) {
    Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
      Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -and $_.CommandLine.Contains($script) } |
      ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
  } else {
    if ($IsMacOS -and (Test-Path -LiteralPath $autostart)) { & launchctl bootout "gui/$(& id -u)/$label" 2>$null }
    & pkill -f ([regex]::Escape($script)) 2>$null
    & pkill -f ([regex]::Escape((Join-Path $dir 'ai-helper-buttons-'))) 2>$null
  }
}

# Linux: our copy of Claude's menu entry (it adds the accessibility switch), recognised by the marker line
$marker = if ($App -eq 'devin') { 'X-AiHelper-DevinWatcher=true' } else { 'X-AiHelper-DesktopWatcher=true' }
$execPattern = if ($App -eq 'devin') { '^Exec=.*(devin|windsurf)' } else { '^Exec=.*claude-desktop' }

if ($Uninstall) {
  $remove = @(@($files + 'ai-helper-buttons-mac' + 'watcher.log' + "record-$App.log" + "buttons-$App.json") | ForEach-Object { Join-Path $dir $_ })
  # the Startup folder is not moved by another USERPROFILE (tests): take the shortcut only when it starts this copy
  if (-not $onWindows -or ((Test-Path -LiteralPath $autostart) -and (New-Object -ComObject WScript.Shell).CreateShortcut($autostart).Arguments.Contains($script))) { $remove += $autostart }
  if (-not $onWindows -and -not $IsMacOS -and (Test-Path $appOverrides)) {
    $remove += @(Get-ChildItem $appOverrides -Filter '*.desktop' | Where-Object { Select-String -LiteralPath $_.FullName -SimpleMatch $marker -Quiet } | ForEach-Object { $_.FullName })
  }
  $remove = @($remove | Where-Object { Test-Path -LiteralPath $_ })
  if ($Check) { $remove | ForEach-Object { Write-Host "would:   remove $_" }; if ($remove.Count) { exit 3 }; Write-Host "The $title watcher is not installed."; exit 0 }
  if (-not $remove.Count) { Write-Host "The $title watcher is not installed."; exit 0 }
  Stop-Watcher
  foreach ($f in $remove) { Remove-Item -LiteralPath $f -Force; Write-Host "done: remove $f" }
  foreach ($d in $dir, (Split-Path $dir)) { if ((Test-Path -LiteralPath $d) -and -not @(Get-ChildItem -LiteralPath $d -Force).Count) { Remove-Item -LiteralPath $d -Force } }
  exit 0
}

if (-not (Test-Path -LiteralPath (Join-Path $userHome '.claude/hooks/ai-helper/ai-helper-status-sync.ps1'))) {
  throw 'Install the hooks first (install-usb, install-webhook or install-mqtt).'
}
if (-not $onWindows) {
  if ($IsMacOS) {
    & xcrun --find swiftc 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'The Swift compiler is needed once: run  xcode-select --install  and then this again.' }
  } else {
    & python3 -c "import gi; gi.require_version('Atspi', '2.0'); from gi.repository import Atspi" 2>$null
    if ($LASTEXITCODE -ne 0) { throw 'Run once:  sudo apt install python3-gi gir1.2-atspi-2.0  and then this again.' }
  }
}

Stop-Watcher
New-Item -ItemType Directory -Force -Path $dir, (Split-Path $autostart) | Out-Null
foreach ($f in $files) { Copy-Item (Join-Path $source $f) (Join-Path $dir $f) -Force }
$utf8 = New-Object System.Text.UTF8Encoding($false)

if ($onWindows) {
  $arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$script`" -App $App"
  $shortcut = (New-Object -ComObject WScript.Shell).CreateShortcut($autostart)
  $shortcut.TargetPath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
  $shortcut.Arguments = $arguments
  $shortcut.WindowStyle = 7   # minimized, so no console flashes at sign-in
  $shortcut.Save()
  Start-Process $shortcut.TargetPath -ArgumentList $arguments -WindowStyle Hidden
} else {
  $pwsh = (Get-Process -Id $PID).Path
  $cmd = Get-Command pwsh -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($cmd) { $pwsh = $cmd.Source }   # the stable link survives upgrades
  if ($IsMacOS) {
    & xcrun swiftc -O -o (Join-Path $dir 'ai-helper-buttons-mac') (Join-Path $dir 'ai-helper-buttons-mac.swift')
    if ($LASTEXITCODE -ne 0) { throw 'swiftc failed (see above); nothing was started.' }
    $xml = { param($s) [Security.SecurityElement]::Escape($s) }
    $plist = @"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$label</string>
  <key>ProgramArguments</key><array>
    <string>$(& $xml $pwsh)</string><string>-NoProfile</string><string>-File</string><string>$(& $xml $script)</string><string>-App</string><string>$App</string>
  </array>
  <key>RunAtLoad</key><true/>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
  <key>StandardOutPath</key><string>$(& $xml (Join-Path $dir 'watcher.log'))</string>
  <key>StandardErrorPath</key><string>$(& $xml (Join-Path $dir 'watcher.log'))</string>
</dict></plist>
"@
    [IO.File]::WriteAllText($autostart, $plist, $utf8)
    & launchctl bootstrap "gui/$(& id -u)" $autostart
    if ($LASTEXITCODE -ne 0) { Write-Host 'Could not start it now; it starts at the next sign-in.' }
    Write-Host 'Allow it in System Settings > Privacy & Security > Accessibility (pwsh or ai-helper-buttons-mac).'
  } else {
    [IO.File]::WriteAllText($autostart, "[Desktop Entry]`nType=Application`nName=AI Helper $title watcher`nExec=`"$pwsh`" -NoProfile -File `"$script`" -App $App`nTerminal=false`n", $utf8)
    # Chromium apps expose their window to AT-SPI only with this switch
    $entries = @(Get-ChildItem /usr/share/applications -Filter '*.desktop' -ErrorAction SilentlyContinue | Where-Object { Select-String -LiteralPath $_.FullName -Pattern $execPattern -Quiet })
    foreach ($e in $entries) {
      $to = Join-Path $appOverrides $e.Name
      if ((Test-Path $to) -and -not (Select-String -LiteralPath $to -SimpleMatch $marker -Quiet)) { Write-Host "kept your own $to; add --force-renderer-accessibility to its Exec line"; continue }
      $lines = Get-Content -LiteralPath $e.FullName | ForEach-Object {
        $_ -replace '^(Exec=\S+)', '$1 --force-renderer-accessibility' -replace '^\[Desktop Entry\]$', "[Desktop Entry]`n$marker"
      }
      New-Item -ItemType Directory -Force -Path $appOverrides | Out-Null
      [IO.File]::WriteAllText($to, (($lines -join "`n") + "`n"), $utf8)
    }
    if (-not $entries) { Write-Host "Menu entry of the app not found: start it with the switch --force-renderer-accessibility" }
    & sh -c 'nohup "$0" -NoProfile -File "$1" -App "$3" >"$2" 2>&1 &' $pwsh $script (Join-Path $dir 'watcher.log') $App
    Write-Host 'Quit the app completely and start it again.'
  }
}
Write-Host "installed $script"
Write-Host "starts at sign-in: $autostart"
