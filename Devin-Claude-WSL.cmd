@echo off
setlocal
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0outputs\Start-Cursor-Claude-WSL.ps1" -NoOpen
if errorlevel 1 (
    echo Claude-WSL SSH startup or verification failed. 1>&2
    pause
    exit /b 1
)
echo SSH to Claude-WSL-Isolated is ready. Open Devin normally or click Retry.
exit /b 0
