@echo off
setlocal
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%ProgramData%\ClaudeWslDesktop\Manage-Desktop.ps1" -Action Status
set "result=%errorlevel%"
pause
exit /b %result%
