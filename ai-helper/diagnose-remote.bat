@echo off
rem Double-click on the machine that runs your coding agents (the WorkSpace) when the semaphore does not react. It checks
rem the settings, the hooks, the broker and the semaphore, runs a Reasoning / Idle test and tells you where the chain breaks.
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0diagnose-remote.ps1" %*
echo.
pause
endlocal
