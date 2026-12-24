$ErrorActionPreference = 'Stop'
$launcherPath = Join-Path $PSScriptRoot 'Start-Claude-WSL.ps1'
$sessionId = 'adae65e0-1bae-4d39-bf93-bfa3b49787a8'
if (-not (Test-Path -LiteralPath $launcherPath)) { throw "Claude-WSL launcher missing: $launcherPath" }
Write-Host '正在打开 Codex 与 Claude 的提示词协作会话。'
Write-Host '进入 Claude Code 后，按 Ctrl+O 查看对话记录。'
& $launcherPath -Mode Claude -Command @('--resume', $sessionId, '--model', 'claude-opus-5-5', '--effort', 'high')
exit $LASTEXITCODE
