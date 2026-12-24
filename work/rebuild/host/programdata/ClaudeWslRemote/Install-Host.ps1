[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Workspace,
    [string]$TailscaleMsi,
    [string]$ExpectedSid,
    [string]$OwnerAccount = ([Security.Principal.WindowsIdentity]::GetCurrent().Name)
)
. (Join-Path $PSScriptRoot 'Common.ps1')
Assert-Admin
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
if ($ExpectedSid -and $identity.User.Value -ne $ExpectedSid) { throw 'Elevation must use the WSL owner account.' }
if ($identity.Name -ine $OwnerAccount) { throw 'Owner account does not match installer identity.' }
if (-not (Test-Path -LiteralPath (Join-Path $Workspace 'outputs\Start-Claude-WSL.ps1'))) { throw 'Workspace launcher not found.' }
$resuming = Test-Path -LiteralPath $script:OwnerFile
if ($resuming) { Assert-Owner (Read-Owner) }
$existingService = Get-Service sshd -ErrorAction SilentlyContinue
if ($existingService) {
    $existingServicePath = (Get-CimInstance Win32_Service -Filter "Name='sshd'").PathName
    if (-not $resuming -or ($existingServicePath -notlike '*ClaudeWslRemote*' -and (Read-Owner).Stage -ne 'Installing')) { throw 'An existing sshd service was found. Refusing to overwrite its configuration.' }
}
$defaultShell = if (Test-Path -LiteralPath 'HKLM:\SOFTWARE\OpenSSH') { (Get-Item -LiteralPath 'HKLM:\SOFTWARE\OpenSSH').GetValue('DefaultShell') } else { $null }
if ($defaultShell -and $defaultShell -ine "$env:WINDIR\System32\cmd.exe") { throw 'OpenSSH DefaultShell must be unset or cmd.exe. No global shell setting was changed.' }
$env:WSL_UTF8 = '1'
$distros = & wsl.exe --list --quiet
if (($distros -join '') -notmatch 'Claude-WSL') { throw 'Claude-WSL is not registered for this Windows account.' }

New-Item -ItemType Directory -Path $script:RemoteRoot,(Join-Path $script:RemoteRoot 'logs'),(Join-Path $script:RemoteRoot 'backups') -Force | Out-Null
$ownerSid = $identity.User.Value
# Protect executable/configuration files. The non-elevated owner can read them.
& icacls.exe $script:RemoteRoot /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' "*$($ownerSid):(OI)(CI)RX" | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Cannot protect installation directory.' }
& icacls.exe (Join-Path $script:RemoteRoot 'logs') /grant:r "*$($ownerSid):(OI)(CI)M" | Out-Null
foreach ($file in @('Common.ps1','Prepare-Bridge.ps1','Initialize-Workspace.ps1','Bridge.cmd','Manage-Remote.ps1','Activate-Network.ps1','Install-Host.ps1','Setup-Client.ps1')) {
    if ($PSScriptRoot -ine $script:RemoteRoot) { Copy-Item -LiteralPath (Join-Path $PSScriptRoot $file) -Destination (Join-Path $script:RemoteRoot $file) -Force }
}
$pinnedFiles = @('outputs\Start-Claude-WSL.ps1','runtime\prepare-proxy.cjs','runtime\proxy\mihomo.exe') | ForEach-Object {
    $path = Join-Path $Workspace $_
    [ordered]@{Path=$path;Sha256=(Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash}
}
$owner = if ($resuming) { Read-Owner } else { [pscustomobject][ordered]@{Account=$OwnerAccount;Sid=$ownerSid;User=$env:USERNAME.ToLowerInvariant();Workspace=$Workspace;InstalledAt=[DateTime]::UtcNow.ToString('o');HostIP='';InterfaceAlias='';PinnedFiles=@($pinnedFiles);Stage='Installing'} }
Write-Utf8 $script:OwnerFile ($owner | ConvertTo-Json)
if (-not $resuming) { Save-Clients @(); Set-OuterKeys @() }

if (-not (Test-Path -LiteralPath (Join-Path $env:ProgramFiles 'Tailscale\tailscale.exe'))) {
    if (-not $TailscaleMsi -or -not (Test-Path -LiteralPath $TailscaleMsi)) { throw 'Provide the official Tailscale MSI path.' }
    $signature = Get-AuthenticodeSignature -LiteralPath $TailscaleMsi
    if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch 'Tailscale') { throw 'Untrusted Tailscale installer.' }
    $process = Start-Process -FilePath msiexec.exe -ArgumentList @('/i', ('"' + $TailscaleMsi + '"'), '/qn','/norestart','TS_NOLAUNCH=1','TS_UNATTENDEDMODE=always','/L*v',('"' + (Join-Path $script:RemoteRoot 'logs\tailscale-install.log') + '"')) -WindowStyle Hidden -Wait -PassThru
    if ($process.ExitCode -notin @(0,3010)) { throw ('Tailscale installation failed: ' + $process.ExitCode) }
}
$capability = Get-WindowsCapability -Online -Name 'OpenSSH.Server~~~~0.0.1.0'
if ($capability.State -ne 'Installed') {
    Add-WindowsCapability -Online -Name 'OpenSSH.Server~~~~0.0.1.0' | Out-Null
}
$sshd = Join-Path $env:WINDIR 'System32\OpenSSH\sshd.exe'
if (-not (Test-Path -LiteralPath $sshd)) { throw 'OpenSSH Server installation did not produce sshd.exe.' }
# The inbox service is dedicated to this entry point; never enable the default port 22 rule.
Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue | Disable-NetFirewallRule
$existingConfig = Join-Path $env:ProgramData 'ssh\sshd_config'
if (Test-Path -LiteralPath $existingConfig) { Copy-Item -LiteralPath $existingConfig -Destination (Join-Path $script:RemoteRoot 'backups\system-sshd_config.original') }
$hostKey = Join-Path $script:RemoteRoot 'ssh_host_ed25519_key'
if (-not (Test-Path -LiteralPath $hostKey)) {
    & "$env:WINDIR\System32\OpenSSH\ssh-keygen.exe" -q -t ed25519 -f $hostKey -N '""'
    if ($LASTEXITCODE -ne 0) { throw 'Host key generation failed.' }
}
& icacls.exe $hostKey /inheritance:r /remove:g "*$ownerSid" | Out-Null
& icacls.exe $hostKey /setowner '*S-1-5-32-544' | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Cannot set host key owner.' }
& icacls.exe $hostKey /grant:r '*S-1-5-18:F' '*S-1-5-32-544:F' | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'Cannot protect host private key.' }
$serviceRoot = $script:RemoteRoot.Replace([char]92, [char]47)
$bridgeCommand = 'ForceCommand "'+$serviceRoot+'/Bridge.cmd"'
$config = @"
Port 22222
AddressFamily inet
ListenAddress 127.0.0.1
HostKey "$serviceRoot/ssh_host_ed25519_key"
AuthorizedKeysFile "$serviceRoot/authorized_keys"
PubkeyAuthentication yes
AuthenticationMethods publickey
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitEmptyPasswords no
AllowUsers $($owner.User)
PermitTTY no
AllowTcpForwarding no
AllowAgentForwarding no
DisableForwarding yes
X11Forwarding no
PermitTunnel no
PermitUserEnvironment no
GatewayPorts no
StrictModes yes
LoginGraceTime 30
MaxAuthTries 3
MaxSessions 1
ClientAliveInterval 30
ClientAliveCountMax 3
LogLevel VERBOSE
$bridgeCommand
"@
$configPath = Join-Path $script:RemoteRoot 'sshd_config'
if (-not (Test-Path -LiteralPath $configPath)) { Write-Utf8 $configPath ($config + "`n") }
else {
    $existing=Get-Content -LiteralPath $configPath -Raw
    $existing=[regex]::Replace($existing,'(?m)^ForceCommand .*',$bridgeCommand)
    Write-Utf8 $configPath $existing
}
& $sshd -t -f $configPath
if ($LASTEXITCODE -ne 0) { throw 'Restricted SSH configuration validation failed.' }
$service = Get-Service sshd -ErrorAction SilentlyContinue
if ($service) { Stop-Service sshd -ErrorAction SilentlyContinue }
$binaryPath = '"' + $sshd + '" -f "' + $configPath + '" -E "' + (Join-Path $script:RemoteRoot 'logs\sshd.log') + '"'
if ($service) {
    & sc.exe config sshd binPath= $binaryPath start= auto | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Cannot configure sshd service.' }
} else { New-Service -Name sshd -DisplayName 'Claude WSL restricted SSH' -BinaryPathName $binaryPath -StartupType Automatic | Out-Null }
Start-Service sshd
$taskAction = New-ScheduledTaskAction -Execute "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe" -Argument ('-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "'+(Join-Path $script:RemoteRoot 'Initialize-Workspace.ps1')+'"') -WorkingDirectory $script:RemoteRoot
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $OwnerAccount
$principal = New-ScheduledTaskPrincipal -UserId $OwnerAccount -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 4) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) -MultipleInstances IgnoreNew
Register-ScheduledTask -TaskName 'ClaudeWslRemote-Prepare' -Action $taskAction -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
$networkAction = New-ScheduledTaskAction -Execute "$env:WINDIR\System32\WindowsPowerShell\v1.0\powershell.exe" -Argument ('-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "'+(Join-Path $script:RemoteRoot 'Activate-Network.ps1')+'"')
$networkPrincipal = New-ScheduledTaskPrincipal -UserId $OwnerAccount -LogonType Interactive -RunLevel Highest
Register-ScheduledTask -TaskName 'ClaudeWslRemote-Network' -Action $networkAction -Trigger $trigger -Principal $networkPrincipal -Settings $settings -Force | Out-Null
$sleepText = (& powercfg.exe /query SCHEME_CURRENT SUB_SLEEP STANDBYIDLE) -join "`n"
if (-not (Test-Path -LiteralPath (Join-Path $script:RemoteRoot 'backups\sleep-before.txt'))) { Write-Utf8 (Join-Path $script:RemoteRoot 'backups\sleep-before.txt') $sleepText }
$sleepIndexes = [regex]::Matches($sleepText, '0x([0-9a-fA-F]{8})')
$previousSleep = if ($sleepIndexes.Count -ge 2) { [Convert]::ToInt32($sleepIndexes[$sleepIndexes.Count-2].Groups[1].Value,16) } else { throw 'Cannot determine AC sleep setting.' }
if (-not (Test-Path -LiteralPath (Join-Path $script:RemoteRoot 'backups\sleep-ac-seconds.txt'))) { Write-Utf8 (Join-Path $script:RemoteRoot 'backups\sleep-ac-seconds.txt') ([string]$previousSleep) }
& powercfg.exe /change standby-timeout-ac 0
if ($LASTEXITCODE -ne 0) { throw 'Cannot configure AC sleep.' }
$owner.Stage='Installed'
Write-Utf8 $script:OwnerFile ($owner | ConvertTo-Json -Depth 5)
Write-Output 'Host installation complete. SSH is loopback-only with zero authorized clients. Next: Tailscale login, ConfigureNetwork, AddClient.'
