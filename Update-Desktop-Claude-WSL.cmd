@echo off
setlocal
chcp 65001 >nul
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0outputs\Start-Claude-WSL.ps1" -Mode UpdateDesktop
set "result=%errorlevel%"
pause
exit /b %result%
