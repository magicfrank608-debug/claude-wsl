param([ValidateSet('Shell','UpdateApps','Check')][string]$Mode='Shell')
$ErrorActionPreference='Stop'
$env:WSL_UTF8='1'
$launcher=Join-Path $PSScriptRoot 'Start-Claude-WSL.ps1'
# Keep the existing launcher's exit in a separate PowerShell process.
$engine=(Get-Process -Id $PID).Path
& $engine -NoProfile -ExecutionPolicy Bypass -File $launcher -Mode Init
if($LASTEXITCODE -ne 0){throw 'Fixed-exit initialization failed. Maintenance was not started.'}
$routes=& wsl.exe -d Claude-WSL -u root --exec ip -j route
if($LASTEXITCODE -ne 0){throw 'Could not read the WSL gateway.'}
$routeObjects=$routes | ConvertFrom-Json
$gateway=($routeObjects | Where-Object dst -eq 'default' | Select-Object -First 1).gateway
$parsedAddress=$null
if(-not [Net.IPAddress]::TryParse([string]$gateway,[ref]$parsedAddress) -or $parsedAddress.AddressFamily -ne [Net.Sockets.AddressFamily]::InterNetwork){throw 'Invalid WSL IPv4 gateway.'}
$command=switch($Mode){
    'Shell' { @('/bin/bash','--noprofile','--norc') }
    'Check' { @('/usr/bin/python3','-c',@'
import os,pathlib,socket,json
expected=pathlib.Path('/run/claude-workspace/netns-id').read_text().strip()
if os.readlink('/proc/self/ns/net') != expected: raise SystemExit('Wrong network namespace')
if os.geteuid() != 0: raise SystemExit('Expected maintenance root')
with socket.create_connection(('127.0.0.1',3128),timeout=5): pass
print(json.dumps({'root':True,'work_namespace':True,'proxy_listener':True}))
'@) }
    'UpdateApps' { @('/bin/bash','--noprofile','--norc','-c',@'
set -euo pipefail
if pgrep -x claude-desktop >/dev/null || pgrep -x ChatGPT >/dev/null; then
    printf 'Save your work and close Linux Claude Desktop and ChatGPT/Codex Desktop, then retry.\n' >&2
    exit 3
fi
apt-get -o APT::Update::Error-Mode=any update
holds=$(apt-mark showhold)
held=()
while IFS= read -r pkg; do
    case $pkg in chatgpt|claude-desktop) held+=($pkg);; esac
done <<< $holds
trap 'if ((${#held[@]})); then apt-mark hold ${held[@]} >/dev/null; fi' EXIT
printf 'Updating the two selected apps, including held versions. Existing holds will be restored.\n'
apt-get --only-upgrade --allow-change-held-packages install chatgpt claude-desktop
'@) }
}
# Keep multiline native arguments LF-only even after a Windows editor saves the file.
if ($Mode -ne 'Shell') { $command[-1] = $command[-1].Replace([string][char]13, '') }
else { Write-Host 'Maintenance runs as root inside the fixed-exit workspace. Type exit to close the shell.' }
& wsl.exe -d Claude-WSL -u root --exec /usr/local/sbin/claude-workspace admin $gateway /usr/bin/setpriv --no-new-privs --inh-caps=-all --ambient-caps=-all --bounding-set=-net_admin,-net_raw,-sys_admin,-sys_ptrace,-sys_module,-sys_boot,-sys_time @command
exit $LASTEXITCODE
