@echo off
rem Installs the AI Helper hooks for Claude Code and GitHub Copilot on a PC that talks only to the USB semaphore
rem (the ESP32-C3 on a COM port). No WiFi device, no VS Code, no git needed: copy the whole ai-helper folder to the
rem PC (this file with claude-hooks\ and copilot-hooks\ next to it) and double-click this file.
rem
rem   install-usb-only.bat            Claude Code and Copilot hooks
rem   install-usb-only.bat claude     only the Claude Code hooks
rem   install-usb-only.bat copilot    only the Copilot hooks
rem   install-usb-only.bat codex      only the OpenAI Codex hooks (not in the default, it creates ~\.codex)
rem
rem It also sets AI_HELPER_TRANSPORT=usb for your user, so the hooks use the COM port only and never the WiFi
rem webhook (if the COM port is busy or the board is unplugged nothing is sent). Needs Windows PowerShell 5.1,
rem which every Windows 10/11 has. Run it again any time: the installers only change what differs.
setlocal
set "HERE=%~dp0"
set "WHAT=%~1"
if "%WHAT%"=="" set "WHAT=all"
set "PS=powershell.exe -NoProfile -ExecutionPolicy Bypass"
set "FAILED=0"

if /i "%WHAT%"=="all" goto args_ok
if /i "%WHAT%"=="claude" goto args_ok
if /i "%WHAT%"=="copilot" goto args_ok
if /i "%WHAT%"=="codex" goto args_ok
echo Unknown argument "%WHAT%". Use: install-usb-only.bat [claude^|copilot^|codex]
set "FAILED=1"
goto done

:args_ok
if not exist "%HERE%claude-hooks\install.ps1" (
  echo claude-hooks\install.ps1 is not next to this file. Copy the whole ai-helper folder.
  set "FAILED=1"
  goto done
)

if /i "%WHAT%"=="codex" goto codex
if /i "%WHAT%"=="copilot" goto copilot
echo.
echo === Claude Code hooks
%PS% -File "%HERE%claude-hooks\install.ps1"
if errorlevel 1 set "FAILED=1"

:copilot
if /i "%WHAT%"=="claude" goto transport
echo.
echo === GitHub Copilot hooks
%PS% -File "%HERE%copilot-hooks\install.ps1"
if errorlevel 1 set "FAILED=1"

goto transport

:codex
if not exist "%HERE%codex-hooks\install.ps1" (
  echo codex-hooks\install.ps1 is not next to this file. Copy the whole ai-helper folder.
  set "FAILED=1"
  goto done
)
echo.
echo === OpenAI Codex hooks
%PS% -File "%HERE%codex-hooks\install.ps1"
if errorlevel 1 set "FAILED=1"

:transport
if "%FAILED%"=="1" goto done
echo.
echo === Transport: COM port only
setx AI_HELPER_TRANSPORT usb >nul
if errorlevel 1 (
  echo Could not set AI_HELPER_TRANSPORT. Run in a command prompt:  setx AI_HELPER_TRANSPORT usb
  set "FAILED=1"
  goto done
)
echo AI_HELPER_TRANSPORT=usb is set for your user.

echo.
echo === Looking for the USB semaphore
%PS% -Command ". '%HERE%claude-hooks\ai-helper-usb.ps1'; $r = Send-AiHelperUsb -Lines 'ping'; if ($r.ok) { 'The USB semaphore answered on ' + $r.detail } else { 'No answer from the USB semaphore: ' + $r.detail + '. Plug the ESP32-C3 in (and close any program that has its COM port open), then run this check again.' }"

:done
echo.
if "%FAILED%"=="1" (
  echo Something failed, see the messages above.
) else (
  echo Done. Restart Claude Code and Copilot, and VS Code if you start them from it: the hooks and the
  echo transport setting are read when a session starts.
)
if /i "%WHAT%"=="codex" if not "%FAILED%"=="1" echo For Codex also run /hooks in Codex and trust the AI Helper hooks.
pause
endlocal & exit /b %FAILED%
