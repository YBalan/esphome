@echo off
rem Puts the AI Helper semaphore back to Idle with one double-click: no Home Assistant, no web page.
rem It runs the status script that the hooks installer put in your user profile, so it goes the same way as the
rem hooks do (AI_HELPER_TRANSPORT: the COM port, the WiFi webhook or both) and it works from any folder: copy this
rem file to the Desktop or pin it to the taskbar. Install the hooks first (install-usb-only.bat).
rem Use it e.g. after you interrupted Claude Code with Ctrl+C: no hook runs then, so the light stays on Reasoning.
rem -PayloadJson '{}' matters: without a payload the status script waits for hook input on stdin, which in a
rem console window means forever (a blank window).
setlocal
set "S=%USERPROFILE%\.claude\hooks\ai-helper\ai-helper-status-sync.ps1"
if not exist "%S%" set "S=%USERPROFILE%\.copilot\hooks\ai-helper\ai-helper-status-sync.ps1"
if not exist "%S%" goto missing

powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "& '%S%' -Mode idle -Force -PayloadJson '{}'; $l = Get-Content (Join-Path $env:TEMP 'ai-helper-status-hooks\hook.log') -Tail 1; if ($l -match 'result=sent') { Write-Host 'Idle sent.'; exit 0 } else { Write-Host $l; exit 2 }"
if errorlevel 1 goto failed
timeout /t 2 /nobreak >nul
endlocal & exit /b 0

:missing
echo The hook scripts are not installed. Run install-usb-only.bat first.
goto fail_end

:failed
echo.
echo The semaphore did not get the command. Is the ESP32-C3 plugged in, and is no other program using its COM port?

:fail_end
echo.
pause
endlocal & exit /b 1
