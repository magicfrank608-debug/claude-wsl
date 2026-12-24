@echo off
setlocal
chcp 65001 >nul
"%LOCALAPPDATA%\Microsoft\WindowsApps\pwsh.exe" -NoProfile -STA -File "%~dp0outputs\Import-Folder-to-WSL.ps1"
set "result=%errorlevel%"
pause
exit /b %result%
