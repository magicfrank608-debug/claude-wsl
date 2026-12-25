@echo off
setlocal EnableExtensions
chcp 65001 >nul
set "command=%~1"
if not defined command set "command=shell"

if /I "%command%"=="help" goto help
if /I "%command%"=="shell" goto shell
if /I "%command%"=="login" goto login
if /I "%command%"=="browser" goto browser
if /I "%command%"=="desktop" goto desktop
if /I "%command%"=="trial" goto trial
if /I "%command%"=="files" goto files
if /I "%command%"=="import-files" goto import_files
if /I "%command%"=="import-folder" goto import_folder
if /I "%command%"=="code" goto code
if /I "%command%"=="maintenance" goto maintenance
if /I "%command%"=="stop" goto stop
if /I "%command%"=="update" goto update
if /I "%command%"=="update-desktop" goto update_desktop

if /I "%command%"=="panel" node.exe "%~dp0panel\server.cjs" & exit /b

echo Unknown command: %command%
echo Run Claude-WSL.cmd help for available commands.
exit /b 2

:shell
call :launch_start Shell
exit /b %errorlevel%
:login
call :launch_start Login
exit /b %errorlevel%
:browser
call :launch_start Browser
exit /b %errorlevel%
:desktop
call :launch_run /usr/local/bin/claude-desktop
exit /b %errorlevel%
:files
call :launch_run /usr/local/bin/claude-files
exit /b %errorlevel%
:stop
call :launch_start Stop
exit /b %errorlevel%
:update_desktop
call :launch_start UpdateDesktop
exit /b %errorlevel%
:update
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0outputs\Start-WSL-Maintenance.ps1" -Mode UpdateApps
goto finish
:maintenance
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0outputs\Start-WSL-Maintenance.ps1" -Mode Shell
goto finish
:trial
start "" "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -WindowStyle Hidden -File "%~dp0outputs\Start-Trial-Desktop.ps1"
exit /b 0
:import_files
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0outputs\Import-Files-to-WSL.ps1"
goto finish
:import_folder
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0outputs\Import-Folder-to-WSL.ps1"
goto finish
:code
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0outputs\Start-ClaudeCode.ps1"
goto finish
:launch_start
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0outputs\Start-Claude-WSL.ps1" -Mode %~1
goto :eof
:launch_run
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0outputs\Start-Claude-WSL.ps1" -Mode Run -Command %*
goto :eof
:help
echo Claude-WSL commands:
echo   shell          Open the WSL shell
echo   login          Start Claude login
echo   browser        Open the WSL browser
echo   desktop        Open Claude Desktop
echo   trial          Open the lightweight desktop
echo   files          Open the WSL file manager
echo   import-files   Import selected files
echo   import-folder  Import a folder
 echo   code           Check or start Claude Code
echo   panel          Open the proxy and fixed-egress control panel
echo   maintenance    Open the maintenance shell
echo   stop           Stop Claude-WSL
echo   update         Update installed applications
echo   update-desktop Update Claude Desktop
exit /b 0
:finish
set "result=%errorlevel%"
if not "%result%"=="0" pause
exit /b %result%
