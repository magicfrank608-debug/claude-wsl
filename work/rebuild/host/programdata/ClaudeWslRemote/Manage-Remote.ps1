[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][ValidateSet('Status','ConfigureNetwork','AddClient','RevokeClient','ExportClient','Uninstall')][string]$Action,
    [ValidatePattern('^[a-zA-Z0-9][a-zA-Z0-9_-]{0,39}$')][string]$Name,
    [string]$TailIP,
    [string]$HostPublicKey,
    [string]$WslPublicKey,
    [string]$OutputDirectory
)
. (Join-Path $PSScriptRoot 'Common.ps1')
$owner = Read-Owner
Assert-Owner $owner
$env:WSL_UTF8 = '1'
$sshd = Join-Path $env:WINDIR 'System32\OpenSSH\sshd.exe'
$configPath = Join-Path $script:RemoteRoot 'sshd_config'
if ($Action -eq 'Status') {
    $service = Get-Service sshd -ErrorAction SilentlyContinue
    $tail = try { Get-TailStatus } catch { $null }
    [pscustomobject]@{Owner=$owner.Account;SshService=if($service){[string]$service.Status}else{'NotInstalled'};TailState=if($tail){$tail.BackendState}else{'Unavailable'};HostIP=$owner.HostIP;Clients=@(Get-Clients | ForEach-Object {$_.Name + ':' + $_.TailIP});LogDirectory=(Join-Path $script:RemoteRoot 'logs')}
    Get-NetTCPConnection -State Listen -LocalPort 22222 -ErrorAction SilentlyContinue | Select-Object LocalAddress,LocalPort,OwningProcess
    & wsl.exe -d Claude-WSL -u root --exec /usr/local/sbin/claude-egress-guard status
    exit 0
}
if ($Action -eq 'ExportClient') {
    if (-not $Name -or -not $OutputDirectory) { throw 'Name and OutputDirectory are required.' }
    if (-not $owner.HostIP) { throw 'Configure Tailscale networking first.' }
    $client = @(Get-Clients | Where-Object Name -eq $Name)
    if ($client.Count -ne 1) { throw 'Client is not enrolled.' }
    New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
    $hostPublic = (Get-Content -LiteralPath (Join-Path $script:RemoteRoot 'ssh_host_ed25519_key.pub') -Raw).Trim().Split(' ')
    $linuxPublic = (Invoke-LinuxPython "print(open('/home/claude/.local/share/cursor-ssh/host_ed25519.pub').read().strip())") -join ''
    $linuxParts = $linuxPublic.Trim().Split(' ')
    $known = "claude-host-pinned $($hostPublic[0]) $($hostPublic[1])`nclaude-wsl-pinned $($linuxParts[0]) $($linuxParts[1])`n"
    Write-Utf8 (Join-Path $OutputDirectory 'known_hosts_claude_remote') $known
    $clientConfig = @"
Host claude-host
    HostName $($owner.HostIP)
    Port 22222
    User $($owner.User)
    IdentityFile ~/.ssh/id_ed25519_claude_host
    IdentitiesOnly yes
    PreferredAuthentications publickey
    RequestTTY no
    UserKnownHostsFile ~/.ssh/known_hosts_claude_remote
    StrictHostKeyChecking yes
    HostKeyAlias claude-host-pinned
    ServerAliveInterval 15
    ServerAliveCountMax 3

Host claude-wsl
    HostName claude-wsl-isolated
    Port 2222
    User claude
    IdentityFile ~/.ssh/id_ed25519_claude_wsl
    IdentitiesOnly yes
    PreferredAuthentications publickey
    UserKnownHostsFile ~/.ssh/known_hosts_claude_remote
    StrictHostKeyChecking yes
    HostKeyAlias claude-wsl-pinned
    ProxyCommand ssh -T -o ClearAllForwardings=yes -o ForwardAgent=no -o ControlMaster=no claude-host
    ServerAliveInterval 15
    ServerAliveCountMax 3
"@
    Write-Utf8 (Join-Path $OutputDirectory 'ssh_config_claude_remote') ($clientConfig + "`n")
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'Setup-Client.ps1') -Destination $OutputDirectory -Force
    & "$env:WINDIR\System32\OpenSSH\ssh-keygen.exe" -lf (Join-Path $OutputDirectory 'known_hosts_claude_remote')
    Write-Output ('Client bundle exported to ' + $OutputDirectory + '. Contains public configuration only.')
    exit 0
}
Assert-Admin
# Serialize enroll/revoke/network changes across admin sessions.
$manageLock = [IO.File]::Open((Join-Path $script:RemoteRoot 'management.lock'),'OpenOrCreate','ReadWrite','None')
try {
    switch ($Action) {
        'ConfigureNetwork' {
            $tail = Get-TailStatus
            if ($tail.BackendState -ne 'Running') { throw 'Log into Tailscale first.' }
            $hostIP = @($tail.Self.TailscaleIPs | Where-Object {$_ -match '^100\.'})[0]
            Assert-TailIPv4 $hostIP
            $address = Get-NetIPAddress -AddressFamily IPv4 -IPAddress $hostIP -ErrorAction Stop
            $adapter = Get-NetAdapter -InterfaceIndex $address.InterfaceIndex -ErrorAction Stop
            if ($adapter.InterfaceDescription -notmatch 'Tailscale') { throw 'The address is not on a Tailscale adapter.' }
            $networkProfile=Get-NetConnectionProfile -InterfaceIndex $address.InterfaceIndex -ErrorAction Stop
            $category=[string]$networkProfile.NetworkCategory
            $firewallCategory=if($category -eq 'DomainAuthenticated'){'Domain'}else{$category}
            if (-not (Get-NetFirewallProfile -Name $firewallCategory).Enabled) {
                if (-not (Get-NetFirewallProfile -Name Public).Enabled) { throw 'Tailscale firewall is disabled and no enabled Public profile is available. Host owner must choose firewall settings.' }
                if ($owner.PSObject.Properties.Name -notcontains 'TailscaleOriginalCategory') {
                    $owner | Add-Member -NotePropertyName TailscaleOriginalCategory -NotePropertyValue $category
                    $owner.InterfaceAlias=$adapter.Name
                    Write-Utf8 $script:OwnerFile ($owner | ConvertTo-Json -Depth 5)
                }
                Set-NetConnectionProfile -InterfaceIndex $address.InterfaceIndex -NetworkCategory Public
            }
            $backup = Join-Path $script:RemoteRoot ('backups\sshd_config.' + [DateTime]::UtcNow.ToString('yyyyMMddHHmmssfff'))
            Copy-Item -LiteralPath $configPath -Destination $backup
            $config = Get-Content -LiteralPath $configPath -Raw
            $config = [regex]::Replace($config,'(?m)^ListenAddress .*\r?\n','').TrimEnd()
            $config += "`nListenAddress 127.0.0.1`nListenAddress $hostIP`n"
            try {
                Write-Utf8 $configPath $config
                & $sshd -t -f $configPath
                if ($LASTEXITCODE -ne 0) { throw 'Invalid sshd configuration.' }
                if ($config -cne (Get-Content -LiteralPath $backup -Raw)) { Restart-Service sshd }
            } catch {
                Copy-Item -LiteralPath $backup -Destination $configPath -Force
                Start-Service sshd -ErrorAction SilentlyContinue
                throw
            }
            $exe = Get-Tailscale
            & $exe set --unattended=true --accept-routes=false --exit-node= --advertise-exit-node=false
            if ($LASTEXITCODE -ne 0) { throw 'Cannot set Tailscale preferences.' }
            $owner.HostIP=$hostIP
            $owner.InterfaceAlias=$adapter.Name
            Write-Utf8 $script:OwnerFile ($owner | ConvertTo-Json)
            foreach ($client in @(Get-Clients)) { New-ClientFirewall $client $hostIP $adapter.Name }
            Write-Output ('Tailscale listener configured: ' + $hostIP + ':22222. Only enrolled clients receive firewall rules.')
        }
        'AddClient' {
            if (-not $Name -or -not $TailIP -or -not $HostPublicKey -or -not $WslPublicKey) { throw 'Name, TailIP, HostPublicKey and WslPublicKey are required.' }
            if (-not $owner.HostIP) { throw 'ConfigureNetwork must succeed first.' }
            Assert-TailIPv4 $TailIP
            $hostKey=Normalize-PublicKey $HostPublicKey
            $wslKey=Normalize-PublicKey $WslPublicKey
            if ($hostKey -eq $wslKey) { throw 'Use distinct host and WSL keys.' }
            $clients=@(Get-Clients)
            if (@($clients | Where-Object { $_.Name -eq $Name -or $_.TailIP -eq $TailIP -or $_.HostKey -eq $hostKey -or $_.WslKey -eq $wslKey }).Count) { throw 'Client name, address or key already enrolled. Revoke the old entry first.' }
            $tail=Get-TailStatus
            if ($tail.BackendState -ne 'Running') { throw 'Tailscale is not running.' }
            $peers=@($tail.Peer.PSObject.Properties | ForEach-Object {$_.Value} | Where-Object {$_.TailscaleIPs -contains $TailIP})
            if ($peers.Count -ne 1) { throw 'Client IP is not a known Tailscale peer.' }
            $entry=[pscustomobject]@{Name=$Name;TailIP=$TailIP;HostKey=$hostKey;WslKey=$wslKey;AddedAt=[DateTime]::UtcNow.ToString('o')}
            $newClients=@($clients)+@($entry)
            try {
                Set-LinuxClient $Name $wslKey
                Set-OuterKeys $newClients
                Save-Clients $newClients
                New-ClientFirewall $entry $owner.HostIP $owner.InterfaceAlias
            } catch {
                Get-NetFirewallRule -Name ('ClaudeWslRemote-'+$Name) -ErrorAction SilentlyContinue | Remove-NetFirewallRule
                Set-OuterKeys $clients
                Save-Clients $clients
                Set-LinuxClient $Name
                throw
            }
            Write-Output ('Enrolled ' + $Name + '. Export its client bundle next.')
        }
        'RevokeClient' {
            if (-not $Name) { throw 'Name is required.' }
            $clients=@(Get-Clients)
            if (@($clients | Where-Object Name -eq $Name).Count -ne 1) { throw 'Client not enrolled.' }
            Get-NetFirewallRule -Name ('ClaudeWslRemote-'+$Name) -ErrorAction SilentlyContinue | Remove-NetFirewallRule
            $remaining=@($clients | Where-Object Name -ne $Name)
            Set-OuterKeys $remaining
            Set-LinuxClient $Name
            Save-Clients $remaining
            Write-Output 'Client revoked for new connections. Existing sessions must be ended separately; restarting the host also ends them.'
        }
        'Uninstall' {
            # Disable access before touching any dependent components.
            Get-NetFirewallRule -Name 'ClaudeWslRemote-*' -ErrorAction SilentlyContinue | Remove-NetFirewallRule
            Stop-Service sshd -ErrorAction SilentlyContinue
            Set-Service sshd -StartupType Disabled
            Set-OuterKeys @()
            foreach ($client in @(Get-Clients)) { Set-LinuxClient $client.Name }
            Save-Clients @()
            Unregister-ScheduledTask -TaskName 'ClaudeWslRemote-Prepare' -Confirm:$false -ErrorAction SilentlyContinue
            Unregister-ScheduledTask -TaskName 'ClaudeWslRemote-Network' -Confirm:$false -ErrorAction SilentlyContinue
            if (($owner.PSObject.Properties.Name -contains 'TailscaleOriginalCategory') -and $owner.TailscaleOriginalCategory -in @('Private','Public')) {
                Get-NetConnectionProfile -InterfaceAlias $owner.InterfaceAlias -ErrorAction SilentlyContinue | Set-NetConnectionProfile -NetworkCategory $owner.TailscaleOriginalCategory
            }
            $sleepFile=Join-Path $script:RemoteRoot 'backups\sleep-ac-seconds.txt'
            if (Test-Path -LiteralPath $sleepFile) {
                $seconds=[int](Get-Content -LiteralPath $sleepFile -Raw)
                & powercfg.exe /setacvalueindex SCHEME_CURRENT SUB_SLEEP STANDBYIDLE $seconds
                & powercfg.exe /setactive SCHEME_CURRENT
            }
            $uninstalled=Join-Path $script:RemoteRoot 'uninstalled.txt'
            Write-Utf8 $uninstalled ([DateTime]::UtcNow.ToString('o'))
            Write-Output 'Remote entry disabled; enrolled keys/rules/task removed and AC sleep restored. Installation files, logs, shared dependencies and original local WSL launchers were retained. Tailscale remains installed.'
        }
    }
} finally { $manageLock.Dispose() }
