param([ValidateSet('Start','Stop','Status','Rollback')][string]$Action='Status')
$ErrorActionPreference='Stop'
$env:WSL_UTF8='1'
$root=Join-Path $env:ProgramData 'ClaudeWslDesktop'
$userState=Join-Path $env:LOCALAPPDATA 'ClaudeWslDesktop'
if($Action -eq 'Status'){
    Get-ScheduledTask -TaskName 'ClaudeWslDesktop-*' -ErrorAction SilentlyContinue | Select-Object TaskName,State
    foreach($f in @('network-state.json','network-error.json')){if(Test-Path -LiteralPath (Join-Path $root $f)){Get-Content -LiteralPath (Join-Path $root $f) -Raw}}
    & wsl.exe -d Claude-WSL -u root --exec /usr/local/sbin/claude-remote-control status
    exit $LASTEXITCODE
}
$admin=([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if(-not $admin){
    Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Verb RunAs -WindowStyle Hidden -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-File',('"'+$PSCommandPath+'"'),'-Action',$Action) -Wait
    exit
}
if($Action -eq 'Start'){
    Remove-Item -LiteralPath (Join-Path $root 'disabled'),(Join-Path $userState 'disabled') -Force -ErrorAction SilentlyContinue
    Start-ScheduledTask -TaskName 'ClaudeWslDesktop-Prepare'
    Start-ScheduledTask -TaskName 'ClaudeWslDesktop-Network'
    exit
}
if($Action -in @('Stop','Rollback')){
    New-Item -ItemType Directory -Force -Path $userState | Out-Null
    'disabled' | Set-Content -LiteralPath (Join-Path $userState 'disabled')
    'disabled' | Set-Content -LiteralPath (Join-Path $root 'disabled')
    Stop-ScheduledTask -TaskName 'ClaudeWslDesktop-Prepare' -ErrorAction SilentlyContinue
    Stop-ScheduledTask -TaskName 'ClaudeWslDesktop-Network' -ErrorAction SilentlyContinue
    $keepaliveFile=Join-Path $userState 'keepalive.pid'
    if(Test-Path -LiteralPath $keepaliveFile){
        $keepaliveId=[int](Get-Content -LiteralPath $keepaliveFile -Raw)
        $proc=Get-CimInstance Win32_Process -Filter "ProcessId=$keepaliveId" -ErrorAction SilentlyContinue
        if($proc.Name -eq 'wsl.exe' -and $proc.CommandLine -like '*Claude-WSL*sleep*infinity*'){Stop-Process -Id $keepaliveId -ErrorAction SilentlyContinue}
    }
    $p=Join-Path $root 'network-state.json'
    if(Test-Path -LiteralPath $p){
        $state=Get-Content -LiteralPath $p -Raw | ConvertFrom-Json
        $ip=$null
        if([Net.IPAddress]::TryParse([string]$state.tail_ip,[ref]$ip)){& netsh.exe interface portproxy delete v4tov4 "listenaddress=$($state.tail_ip)" listenport=3390 | Out-Null}
    }
    Remove-NetFirewallRule -Name 'ClaudeWslDesktop-Tailscale-RDP' -ErrorAction SilentlyContinue
    & wsl.exe -d Claude-WSL -u root --exec /usr/local/sbin/claude-remote-control stop
    if($LASTEXITCODE -ne 0){throw 'Linux stop failed'}
}
if($Action -eq 'Rollback'){
    & wsl.exe -d Claude-WSL -u root --exec /usr/local/sbin/claude-remote-rollback
    if($LASTEXITCODE -ne 0){throw 'Linux rollback failed'}
    foreach($name in @('ClaudeWslDesktop-Prepare','ClaudeWslDesktop-Network')){Unregister-ScheduledTask -TaskName $name -Confirm:$false}
    'Rolled back; files and backups retained for inspection.' | Set-Content -LiteralPath (Join-Path $root 'rollback-status.txt')
}
