@echo off
setlocal
chcp 65001 >nul
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0outputs\Start-WSL-Maintenance.ps1" -Mode UpdateApps
set "result=%errorlevel%"
pause
exit /b %result%
