@echo off
setlocal
chcp 65001 >nul
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0outputs\Start-WSL-Maintenance.ps1" -Mode Shell
set "result=%errorlevel%"
if not "%result%"=="0" pause
exit /b %result%
