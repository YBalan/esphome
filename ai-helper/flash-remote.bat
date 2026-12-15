@echo off
rem Double-click to build and flash the remote semaphore (semaphore-remote-device.yaml) onto the ESP32-C3 plugged into
rem this PC. It installs ESPHome for you if needed, asks for the broker details, writes secrets.yaml and flashes.
rem See remote\README.md. Needs Python 3.12+ (python.org or: winget install Python.Python.3.13).
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0flash-remote.ps1" %*
set "RC=%errorlevel%"
echo.
pause
endlocal & exit /b %RC%
