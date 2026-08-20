@echo off
setlocal
set "SCRIPT_DIR=%~dp0"
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%SCRIPT_DIR%InstallCodexManagerClient.ps1"
if errorlevel 1 pause
endlocal
