$ErrorActionPreference='Stop'
& "$PSScriptRoot\Start-Claude-WSL.ps1" -Mode Run -Command @('/usr/local/bin/codex-desktop-isolated') *> "$PSScriptRoot\codex-desktop-launch.log"
exit $LASTEXITCODE
