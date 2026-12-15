@echo off
rem Run this on the machine that runs your coding agents but has NO semaphore attached (an AWS WorkSpace, a remote dev
rem box). It installs the Claude Code and Copilot hooks and points them at an MQTT broker; a semaphore flashed with
rem semaphore-remote-device.yaml listens to the same broker and shows the status. Nothing runs in the background and
rem no admin rights are needed. For a PC with the semaphore on a USB cable use install-usb-only.bat instead.
rem
rem   install-remote.bat                  Claude Code and Copilot hooks (asks for the broker settings)
rem   install-remote.bat claude           only Claude Code   (also: copilot, codex, or a list: claude,copilot)
rem   install-remote.bat uninstall        back to the default transport
rem
rem Needs Windows PowerShell 5.1 (every Windows 10/11 / WorkSpace). Guide: remote\README.md
setlocal
set "HERE=%~dp0"
set "PS=powershell.exe -NoProfile -ExecutionPolicy Bypass"
if /i "%~1"=="uninstall" (
  %PS% -File "%HERE%install-remote.ps1" -Uninstall
) else if "%~1"=="" (
  %PS% -File "%HERE%install-remote.ps1"
) else (
  %PS% -File "%HERE%install-remote.ps1" -Agents %*
)
set "RC=%errorlevel%"
echo.
pause
endlocal & exit /b %RC%
