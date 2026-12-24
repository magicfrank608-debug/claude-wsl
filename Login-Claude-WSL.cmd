@echo off
setlocal
chcp 65001 >nul
"%LOCALAPPDATA%\Microsoft\WindowsApps\pwsh.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0outputs\Start-Claude-WSL.ps1" -Mode Login
set "result=%errorlevel%"
if not "%result%"=="0" pause
exit /b %result%
