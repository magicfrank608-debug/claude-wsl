@echo off
setlocal
chcp 65001 >nul
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0outputs\Start-Claude-WSL.ps1" -Mode Run -Command /usr/local/bin/claude-input-method-settings
set "result=%errorlevel%"
if not "%result%"=="0" pause
exit /b %result%
