@echo off
cd /d "%~dp0"
echo Crate debug mode (close this window to stop)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0app\server.ps1"
pause
