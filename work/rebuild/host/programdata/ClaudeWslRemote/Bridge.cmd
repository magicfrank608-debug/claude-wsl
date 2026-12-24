@echo off
setlocal
set WSL_UTF8=1
set WSLENV=
set "BRIDGE_TAG=%SSH_CONNECTION: =_%"
set "BRIDGE_LOG=%ProgramData%\ClaudeWslRemote\logs\prepare-%BRIDGE_TAG%-%RANDOM%.log"
"%SystemRoot%\System32\cmd.exe" /d /c exit 1
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "%ProgramData%\ClaudeWslRemote\Prepare-Bridge.ps1" <NUL 1>"%BRIDGE_LOG%" 2>&1
if errorlevel 1 (
  echo Claude-WSL initialization failed. Ask the host owner to check logs. 1>&2
  exit /b 1
)
"%SystemRoot%\System32\wsl.exe" -d Claude-WSL -u root --exec /usr/local/sbin/cursor-isolated-bridge
exit /b %errorlevel%
