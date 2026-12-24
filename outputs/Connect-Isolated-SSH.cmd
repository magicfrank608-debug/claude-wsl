@echo off
setlocal
set "WSL_UTF8=1"
rem Keep initialization output and stdin separate from OpenSSH's binary stream.
"%LOCALAPPDATA%\Microsoft\WindowsApps\pwsh.exe" -NoLogo -NoProfile -NonInteractive -File "%~dp0Prepare-Isolated-SSH.ps1" <nul 1>&2
if errorlevel 1 exit /b 1
"%SystemRoot%\System32\wsl.exe" -d Claude-WSL -u root --exec /usr/local/sbin/cursor-isolated-bridge
exit /b %errorlevel%
