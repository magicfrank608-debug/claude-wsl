@echo off
setlocal
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0outputs\Start-Local-Desktop.ps1" -Action Status
set "result=%errorlevel%"
pause
exit /b %result%
