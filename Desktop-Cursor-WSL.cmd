@echo off
chcp 65001 >nul
start "" "%LOCALAPPDATA%\Microsoft\WindowsApps\pwsh.exe" -NoProfile -WindowStyle Hidden -File "%~dp0outputs\Start-Cursor-Linux-WSL.ps1"