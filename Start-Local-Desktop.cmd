@echo off
setlocal
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0outputs\Start-Local-Desktop.ps1" -Action Start
set "result=%errorlevel%"
if not "%result%"=="0" pause
exit /b %result%
