@echo off
setlocal
chcp 65001 >nul
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0outputs\Start-Claude-WSL.ps1" -Mode Run -Command /home/claude/.local/bin/codex
set "result=%errorlevel%"
if not "%result%"=="0" pause
exit /b %result%
