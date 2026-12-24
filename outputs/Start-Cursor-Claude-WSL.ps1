param([switch]$NoOpen)
$ErrorActionPreference='Stop'
$env:WSL_UTF8='1'
$taskBase=Split-Path -Parent $PSScriptRoot
& (Join-Path $PSScriptRoot 'Start-Claude-WSL.ps1') -Mode Run -Command @('/usr/local/bin/cursor-isolated-sshd')
if ($LASTEXITCODE -ne 0) { throw 'Isolated SSH startup failed. Existing isolation remains active.' }
& "$env:WINDIR\System32\OpenSSH\ssh.exe" -o BatchMode=yes -o ConnectTimeout=15 Claude-WSL-Isolated true
if ($LASTEXITCODE -ne 0) { throw 'SSH preflight failed. Cursor was not opened.' }
if (-not $NoOpen) {
    $taskCursor = if ($env:CLAUDE_WSL_CURSOR_PATH) { $env:CLAUDE_WSL_CURSOR_PATH } else { (Get-Command Cursor.exe -ErrorAction Stop).Source }
    if (-not (Test-Path -LiteralPath $taskCursor)) { throw 'Cursor.exe was not found.' }
    Start-Process -FilePath $taskCursor -ArgumentList @('--new-window','--remote','ssh-remote+Claude-WSL-Isolated','/home/claude/projects') -WindowStyle Hidden
}
