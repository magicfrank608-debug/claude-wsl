@echo off
setlocal EnableExtensions
chcp 65001 >nul
rem A private Node.js downloaded on first use.
set "PATH=%PATH%;%~dp0runtime\node"
set "command=%~1"
if not defined command set "command=panel"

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

if /I "%command%"=="setup" goto setup
if /I "%command%"=="reinstall" goto reinstall
if /I "%command%"=="check" goto check
if /I "%command%"=="install-apps" goto install_apps
if /I "%command%"=="panel" goto panel

echo Unknown command: %command%
echo Run .\Claude-WSL help for available commands.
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
:setup
:panel
where /q node.exe || "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0outputs\Assist.ps1" node
where /q node.exe || goto node_failed
node.exe "%~dp0panel\server.cjs"
goto finish
:node_failed
echo.
pause
exit /b 1
:reinstall
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0outputs\Setup.ps1" -Reinstall
goto finish
:check
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0outputs\Setup.ps1" -CheckOnly
goto finish
:install_apps
call :launch_start InstallApps
goto finish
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
start "" "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0outputs\Start-Trial-Desktop.ps1"
exit /b 0
:import_files
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0outputs\Import-to-WSL.ps1"
goto finish
:import_folder
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0outputs\Import-to-WSL.ps1" -Folder
goto finish
:code
call :launch_start Claude
goto finish
:launch_start
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0outputs\Start-Claude-WSL.ps1" -Mode %~1
goto :eof
:launch_run
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0outputs\Start-Claude-WSL.ps1" -Mode Run -Command %*
goto :eof
:help
echo Usage: .\Claude-WSL [command]
echo.
echo Set up
echo   setup, panel    Open the control panel: install, update, proxy and fixed IP (default)
echo   reinstall       The same without the panel: back up, delete, install and restore
echo   check           Check this computer without changing anything
echo   install-apps    Install Claude Code and the selected applications
echo.
echo Use
echo   shell           Open the isolated shell
echo   code            Start Claude Code
echo   login           Sign in to Claude
echo   desktop         Open Claude Desktop
echo   browser         Open Firefox
echo   files           Open the file manager
echo   trial           Open the Xfce desktop
echo   import-files    Copy files into the workspace
echo   import-folder   Copy a folder into the workspace
echo.
echo Maintain
echo   maintenance     Open a root shell behind the fixed exit
echo   update          Update installed applications
echo   update-desktop  Update Claude Desktop
echo   stop            Stop Claude-WSL and its proxy
exit /b 0
:finish
set "result=%errorlevel%"
if not "%result%"=="0" pause
exit /b %result%
