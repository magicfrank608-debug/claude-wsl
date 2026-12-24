@echo off
setlocal
chcp 65001 >nul
title Codex-Claude Conversation
"%LOCALAPPDATA%\Microsoft\WindowsApps\pwsh.exe" -NoProfile -File "%~dp0outputs\Resume-Codex-Claude-Conversation.ps1"
set "result=%errorlevel%"
if not "%result%"=="0" pause
exit /b %result%
