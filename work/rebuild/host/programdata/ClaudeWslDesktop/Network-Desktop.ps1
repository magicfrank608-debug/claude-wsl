$ErrorActionPreference='Stop'
$env:WSL_UTF8='1'
. (Join-Path $PSScriptRoot 'Common-Desktop.ps1')
$state=$PSScriptRoot
$rule='ClaudeWslDesktop-Tailscale-RDP'
$mutex=New-Object Threading.Mutex($false,'Global\ClaudeWslDesktop-Network')
if(-not $mutex.WaitOne(0)){exit 0}
function Remove-OwnForward {
    $p=Join-Path $state 'network-state.json'
    if(Test-Path -LiteralPath $p){
        $old=Get-Content -LiteralPath $p -Raw | ConvertFrom-Json
        $parsed=$null
        if([Net.IPAddress]::TryParse([string]$old.tail_ip,[ref]$parsed)){
            & netsh.exe interface portproxy delete v4tov4 "listenaddress=$($old.tail_ip)" listenport=3390 | Out-Null
        }
    }
}
function Repair-StalePrepare {
    $userState=Join-Path $env:LOCALAPPDATA 'ClaudeWslDesktop'
    if(Test-Path -LiteralPath (Join-Path $userState 'disabled')){return}
    $heartbeat=Join-Path $userState 'prepare-heartbeat.json'
    $last=$null
    if(Test-Path -LiteralPath $heartbeat){$last=(Get-Item -LiteralPath $heartbeat).LastWriteTimeUtc}
    else{$last=(Get-ScheduledTaskInfo -TaskName 'ClaudeWslDesktop-Prepare').LastRunTime.ToUniversalTime()}
    if(([DateTime]::UtcNow-$last).TotalSeconds -gt 120){
        # Called only while Linux confirms that no remote desktop is alive.
        Stop-ScheduledTask -TaskName 'ClaudeWslDesktop-Prepare' -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 1
        Start-ScheduledTask -TaskName 'ClaudeWslDesktop-Prepare'
        [DateTime]::UtcNow.ToString('o') | Set-Content -LiteralPath (Join-Path $state 'watchdog-recovery.txt')
    }
}
try {
    while(-not (Test-Path -LiteralPath (Join-Path $state 'disabled'))) {
        try {
            $tail=Invoke-DesktopProcess -File (Join-Path $env:ProgramFiles 'Tailscale\tailscale.exe') -Arguments 'status --json' | ConvertFrom-Json
            $tailIp=@($tail.Self.TailscaleIPs | Where-Object {$_ -match '^100\.'})[0]
            $ip=$null
            if($tail.BackendState -ne 'Running' -or -not $tail.Self.Online -or -not [Net.IPAddress]::TryParse([string]$tailIp,[ref]$ip)){
                Remove-OwnForward
                throw 'Tailscale is not online; entry closed.'
            }
            $status=Invoke-DesktopControl -Action status | ConvertFrom-Json
            if(-not $status.desktop_ready){
                Remove-OwnForward
                if(-not $status.trial_active){Repair-StalePrepare}
                throw 'Waiting for restricted desktop; entry closed.'
            }
            $ready=Invoke-DesktopControl -Action ensure | ConvertFrom-Json
            $parsed=$null
            if(-not [Net.IPAddress]::TryParse([string]$ready.wsl_ip,[ref]$parsed)){throw 'Invalid WSL IPv4'}
            $previous=$null
            $path=Join-Path $state 'network-state.json'
            if(Test-Path -LiteralPath $path){$previous=Get-Content -LiteralPath $path -Raw | ConvertFrom-Json}
            $existing=(& netsh.exe interface portproxy show v4tov4) -join "`n"
            $expected='(?m)^\s*'+[regex]::Escape($tailIp)+'\s+3390\s+'+[regex]::Escape([string]$ready.wsl_ip)+'\s+3390\s*$'
            if($existing -notmatch $expected){
                Remove-OwnForward
                & netsh.exe interface portproxy add v4tov4 "listenaddress=$tailIp" listenport=3390 "connectaddress=$($ready.wsl_ip)" connectport=3390 | Out-Null
                if($LASTEXITCODE -ne 0){throw 'Could not configure dedicated port forward'}
            }
            $firewall=Get-NetFirewallRule -Name $rule -ErrorAction SilentlyContinue
            if(-not $firewall){
                New-NetFirewallRule -Name $rule -DisplayName 'WSL desktop via Tailscale only (3390)' -Direction Inbound -Action Allow -Protocol TCP -LocalAddress $tailIp -LocalPort 3390 -RemoteAddress '100.64.0.0/10' -Profile Any | Out-Null
            } elseif(@(($firewall | Get-NetFirewallAddressFilter).LocalAddress) -notcontains $tailIp) {
                $firewall | Get-NetFirewallAddressFilter | Set-NetFirewallAddressFilter -LocalAddress $tailIp -RemoteAddress '100.64.0.0/10' | Out-Null
            }
            [ordered]@{tail_ip=$tailIp;wsl_ip=$ready.wsl_ip;checked_at=[DateTime]::UtcNow.ToString('o');ready=$true;error=$null} | ConvertTo-Json | Set-Content -LiteralPath $path -Encoding UTF8
            Remove-Item -LiteralPath (Join-Path $state 'network-error.json') -Force -ErrorAction SilentlyContinue
        } catch {
            Remove-OwnForward
            $check=$null
            if($tailIp -and [Net.IPAddress]::TryParse([string]$tailIp,[ref]$check)){
                & netsh.exe interface portproxy delete v4tov4 "listenaddress=$tailIp" listenport=3390 | Out-Null
            }
            [ordered]@{checked_at=[DateTime]::UtcNow.ToString('o');error=$_.Exception.Message} | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $state 'network-error.json') -Encoding UTF8
            [ordered]@{tail_ip=$tailIp;wsl_ip=$ready.wsl_ip;checked_at=[DateTime]::UtcNow.ToString('o');ready=$false;error=$_.Exception.Message} | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $state 'network-state.json') -Encoding UTF8
        }
        Start-Sleep -Seconds 30
    }
} finally {Remove-OwnForward;$mutex.ReleaseMutex();$mutex.Dispose()}
