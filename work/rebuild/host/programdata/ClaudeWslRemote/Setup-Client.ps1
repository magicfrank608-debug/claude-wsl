[CmdletBinding()]
param(
    [ValidateSet('GenerateKeys','InstallConfig','Test')][string]$Action='GenerateKeys',
    [ValidatePattern('^[a-zA-Z0-9][a-zA-Z0-9_-]{0,39}$')][string]$Name='remote-pc',
    [string]$PublicBundleDirectory=(Join-Path $env:USERPROFILE 'Desktop\Claude-Remote-PublicKeys')
)
$ErrorActionPreference='Stop'
$sshDir=Join-Path $env:USERPROFILE '.ssh'
$ssh=Join-Path $env:WINDIR 'System32\OpenSSH\ssh.exe'
$keygen=Join-Path $env:WINDIR 'System32\OpenSSH\ssh-keygen.exe'
$utf8=New-Object System.Text.UTF8Encoding($false)
if (-not (Test-Path -LiteralPath $keygen)) { throw 'Install Windows OpenSSH Client first.' }
if ($Action -eq 'GenerateKeys') {
    New-Item -ItemType Directory -Path $sshDir,$PublicBundleDirectory -Force | Out-Null
    foreach ($suffix in @('host','wsl')) {
        $path=Join-Path $sshDir ('id_ed25519_claude_'+$suffix)
        if (-not (Test-Path -LiteralPath $path)) {
            # Interactive passphrase entry keeps private keys protected and local.
            & $keygen -t ed25519 -f $path -C ('claude-remote:'+$Name+':'+$suffix)
            if ($LASTEXITCODE -ne 0) { throw 'Key generation failed.' }
        }
        if (-not (Test-Path -LiteralPath ($path+'.pub'))) { throw 'Existing private key has no public key. No files were overwritten.' }
        Copy-Item -LiteralPath ($path+'.pub') -Destination (Join-Path $PublicBundleDirectory ($suffix+'.pub')) -Force
    }
    $tail=Join-Path $env:ProgramFiles 'Tailscale\tailscale.exe'
    if (Test-Path -LiteralPath $tail) {
        & $tail ip -4 | Set-Content -LiteralPath (Join-Path $PublicBundleDirectory 'tailscale-ip.txt') -Encoding ASCII
    }
    Write-Output ('Send only this PUBLIC folder to the host: '+$PublicBundleDirectory)
    exit 0
}
if ($Action -eq 'InstallConfig') {
    foreach ($name in @('ssh_config_claude_remote','known_hosts_claude_remote')) {
        if (-not (Test-Path -LiteralPath (Join-Path $PSScriptRoot $name))) { throw 'Use the client bundle exported by the host.' }
    }
    New-Item -ItemType Directory -Path $sshDir -Force | Out-Null
    foreach ($suffix in @('host','wsl')) {
        if (-not (Test-Path -LiteralPath (Join-Path $sshDir ('id_ed25519_claude_'+$suffix)))) { throw 'Generate this device''s keys first.' }
    }
    $stamp=Get-Date -Format yyyyMMddHHmmssfff
    foreach ($name in @('ssh_config_claude_remote','known_hosts_claude_remote')) {
        $destination=Join-Path $sshDir $name
        if (Test-Path -LiteralPath $destination) { Copy-Item -LiteralPath $destination -Destination ($destination+'.backup.'+$stamp) }
        Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination $destination -Force
    }
    $configPath=Join-Path $sshDir 'config'
    $old=if(Test-Path -LiteralPath $configPath){Get-Content -LiteralPath $configPath -Raw}else{''}
    $include='Include ~/.ssh/ssh_config_claude_remote'
    if ($old -notmatch '(?im)^Include\s+~/.ssh/ssh_config_claude_remote\s*$') {
        if ($old -match '(?im)^Host\s+.*\bclaude-(host|wsl)\b') { throw 'Existing claude-host/claude-wsl aliases found. Merge the supplied configuration manually.' }
        if (Test-Path -LiteralPath $configPath) { Copy-Item -LiteralPath $configPath -Destination ($configPath+'.backup.'+$stamp) }
        [IO.File]::WriteAllText($configPath,$include+"`r`n"+$old,$utf8)
    }
    & $keygen -lf (Join-Path $sshDir 'known_hosts_claude_remote')
    Write-Output 'Pinned configuration installed. Compare these fingerprints with the host owner before connecting.'
    exit 0
}
& $ssh -o ConnectTimeout=30 claude-wsl 'printf "REMOTE_OK\n"; id; pwd; command -v claude; command -v tmux'
exit $LASTEXITCODE
