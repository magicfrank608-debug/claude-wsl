$ErrorActionPreference='Stop'
$env:WSL_UTF8='1'
. (Join-Path $PSScriptRoot 'Common-Desktop.ps1')
$launcher = Join-Path ((Get-Content -LiteralPath (Join-Path $PSScriptRoot 'deployment.json') -Raw | ConvertFrom-Json).workspace) 'outputs\Start-Claude-WSL.ps1'
$state=Join-Path $env:LOCALAPPDATA 'ClaudeWslDesktop'
New-Item -ItemType Directory -Force -Path $state | Out-Null
function Write-PrepareHeartbeat([string]$Phase){
    [ordered]@{checked_at=[DateTime]::UtcNow.ToString('o');phase=$Phase;pid=$PID} | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $state 'prepare-heartbeat.json') -Encoding UTF8
}
$mutex=New-Object Threading.Mutex($false,'Local\ClaudeWslDesktop-Prepare')
if(-not $mutex.WaitOne(0)){exit 0}
try {
    while(-not (Test-Path -LiteralPath (Join-Path $state 'disabled'))) {
        try {
            Write-PrepareHeartbeat 'checking-keepalive'
            if(-not $keepalive -or $keepalive.HasExited){
                $keepalive=Start-Process -FilePath "$env:SystemRoot\System32\wsl.exe" -WindowStyle Hidden -ArgumentList @('-d','Claude-WSL','-u','claude','--exec','/usr/bin/sleep','infinity') -PassThru
                $keepalive.Id | Set-Content -LiteralPath (Join-Path $state 'keepalive.pid')
            }
            Write-PrepareHeartbeat 'checking-desktop'
            $status=Invoke-DesktopControl -Action status | ConvertFrom-Json
            if($status.trial_active){Write-PrepareHeartbeat 'waiting-for-trial-close';throw 'Trial Desktop is running. Save work and close its window before using the independent remote desktop.'}
            if(-not $status.desktop_ready -and (-not $desktop -or $desktop.HasExited)) {
                Write-PrepareHeartbeat 'initializing-isolation'
                $initLog=Join-Path $state 'initialization.log'
                Invoke-DesktopProcess -File "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Arguments ('-NoProfile -ExecutionPolicy Bypass -File "' + $launcher + '" -Mode Init') -Timeout 45000 | Set-Content -LiteralPath $initLog -Encoding UTF8
                $route=Invoke-DesktopProcess -File "$env:SystemRoot\System32\wsl.exe" -Arguments '-d Claude-WSL --exec ip -j route' | ConvertFrom-Json
                $gateway=($route | Where-Object dst -eq 'default').gateway
                $parsed=$null
                if(-not [Net.IPAddress]::TryParse($gateway,[ref]$parsed)){throw 'Invalid WSL gateway'}
                Write-PrepareHeartbeat 'launching-desktop'
                $desktop=Start-Process -FilePath "$env:SystemRoot\System32\wsl.exe" -WindowStyle Hidden -ArgumentList @('-d','Claude-WSL','-u','root','--exec','/usr/local/sbin/claude-workspace','run',$gateway,'/usr/local/bin/claude-remote-session') -RedirectStandardOutput (Join-Path $state 'desktop-launch.log') -RedirectStandardError (Join-Path $state 'desktop-launch-error.log') -PassThru
                # This wsl.exe remains attached while the desktop is alive.
                $desktop.Id | Set-Content -LiteralPath (Join-Path $state 'wsl-client.pid')
                Start-Sleep -Seconds 3
            }
            [ordered]@{checked_at=[DateTime]::UtcNow.ToString('o');desktop_ready=[bool]$status.desktop_ready;error=$null} | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $state 'prepare-status.json') -Encoding UTF8
            Write-PrepareHeartbeat 'sleeping'
        } catch {
            [ordered]@{checked_at=[DateTime]::UtcNow.ToString('o');desktop_ready=$false;error=$_.Exception.Message} | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $state 'prepare-status.json') -Encoding UTF8
            Write-PrepareHeartbeat 'retry-after-error'
        }
        Start-Sleep -Seconds 30
    }
} finally {if($keepalive -and -not $keepalive.HasExited){Stop-Process -Id $keepalive.Id};$mutex.ReleaseMutex();$mutex.Dispose()}
