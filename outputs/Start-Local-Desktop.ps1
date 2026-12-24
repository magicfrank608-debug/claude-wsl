param(
    [ValidateSet('Start','Stop','Status')][string]$Action = 'Start',
    [ValidateSet('1920x1080','2560x1440')][string]$Resolution = '1920x1080',
    [switch]$NoConnect
)
$ErrorActionPreference = 'Stop'
# Prefer this engine's built-in modules when pwsh launched Windows PowerShell.
if ($PSVersionTable.PSEdition -eq 'Desktop') {
    $native = Join-Path $PSHOME 'Modules'
    $env:PSModulePath = (@($native) + @($env:PSModulePath -split ';' | Where-Object { $_ -and $_ -ne $native })) -join ';'
}
$env:WSL_UTF8 = '1'
$taskUtf8 = New-Object System.Text.UTF8Encoding($false)
$OutputEncoding = $taskUtf8
[Console]::OutputEncoding = $taskUtf8
$taskRoot = $PSScriptRoot
$taskState = Join-Path $env:LOCALAPPDATA 'ClaudeWslLocalDesktop'
$taskControl = '/usr/local/sbin/claude-remote-control'
if(Test-Path -LiteralPath (Join-Path $taskRoot 'local-desktop.disabled')){
    if($Action -in @('Status','Stop')){@{disabled=$true;default_entry='Trial-Claude-WSL.cmd desktop'} | ConvertTo-Json;exit 0}
    throw 'The local desktop candidate was rolled back. Use Trial-Claude-WSL.cmd desktop.'
}

function Invoke-LinuxControl([string]$Operation) {
    $lines = @(& wsl.exe -d Claude-WSL -u root --exec $taskControl $Operation)
    if ($LASTEXITCODE -ne 0) { throw "Linux desktop operation failed: $Operation" }
    $json = @($lines | Where-Object { $_.Trim().StartsWith('{') })
    if ($json.Count -ne 1) { throw "Unexpected desktop response: $Operation" }
    return ($json[0] | ConvertFrom-Json)
}
function Stop-OwnedBridge {
    $recordPath = Join-Path $taskState 'bridge.json'
    if (-not (Test-Path -LiteralPath $recordPath)) { return }
    $record = Get-Content -LiteralPath $recordPath -Raw | ConvertFrom-Json
    $process = Get-Process -Id $record.pid -ErrorAction SilentlyContinue
    if ($process -and $process.StartTime.ToUniversalTime().Ticks -eq [long]$record.start_ticks) {
        $command = Get-CimInstance Win32_Process -Filter "ProcessId=$($record.pid)"
        if ($command.CommandLine -like '*Clipboard-Bridge.ps1*' -and $command.CommandLine -like '*Remote*') {
            Stop-Process -Id $record.pid
        }
    }
    Remove-Item -LiteralPath $recordPath -Force
}
function Test-BridgeAlive {
    $path = Join-Path $taskState 'bridge.json'
    if (-not (Test-Path -LiteralPath $path)) { return $false }
    $record = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
    $process = Get-Process -Id $record.pid -ErrorAction SilentlyContinue
    return [bool]($process -and $process.StartTime.ToUniversalTime().Ticks -eq [long]$record.start_ticks)
}
function Set-PrivateLocalAcl([string]$Path, [bool]$Directory) {
    # Change only the access rules. Reapplying a full descriptor can require
    # audit privileges that a standard desktop user does not have.
    $item = Get-Item -LiteralPath $Path -Force
    if ($item.PSIsContainer -ne $Directory -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Expected a local desktop state file or directory, not a link.'
    }
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent().User
    $acl = if ($Directory) { New-Object Security.AccessControl.DirectorySecurity }
           else { New-Object Security.AccessControl.FileSecurity }
    $acl.SetAccessRuleProtection($true, $false)
    $inheritance = [Security.AccessControl.InheritanceFlags]::None
    if ($Directory) { $inheritance = [Security.AccessControl.InheritanceFlags]'ContainerInherit,ObjectInherit' }
    $rule = New-Object Security.AccessControl.FileSystemAccessRule($identity, [Security.AccessControl.FileSystemRights]::FullControl, $inheritance, [Security.AccessControl.PropagationFlags]::None, [Security.AccessControl.AccessControlType]::Allow)
    $acl.AddAccessRule($rule)
    if ($PSVersionTable.PSEdition -eq 'Desktop') { $item.SetAccessControl($acl) }
    else { [IO.FileSystemAclExtensions]::SetAccessControl($item, $acl) }
}

if ($Action -eq 'Status') {
    Invoke-LinuxControl 'local-status' | ConvertTo-Json -Depth 8
    exit 0
}
if ($Action -eq 'Stop') {
    try { Invoke-LinuxControl 'local-stop' | ConvertTo-Json -Depth 8 }
    finally {
        Stop-OwnedBridge
        $localRdp = Join-Path $taskState 'Local-Desktop.rdp'
        if (Test-Path -LiteralPath $localRdp) { Remove-Item -LiteralPath $localRdp -Force }
    }
    exit 0
}

$legacyTasks = @(Get-ScheduledTask -TaskName 'ClaudeWslDesktop-*' -ErrorAction SilentlyContinue | Where-Object State -eq 'Running')
if ($legacyTasks.Count) { throw 'The existing remote desktop task is active. It was not changed.' }
$portProxy = & netsh.exe interface portproxy show all
if ($portProxy -match '\b3390\b') { throw 'Port 3390 has an existing portproxy rule. Nothing was changed.' }
if (Get-NetTCPConnection -State Listen -LocalPort 3390 -ErrorAction SilentlyContinue) {
    throw 'A Windows service already listens on port 3390. Nothing was changed.'
}

$preflight = Invoke-LinuxControl 'local-preflight'
if (-not $preflight.ok) { throw 'Desktop preflight did not pass.' }
if($preflight.desktop_ready -and $preflight.geometry -ne $Resolution){
    throw 'The running desktop has a different resolution. Save work and use Stop before starting a new size.'
}
New-Item -ItemType Directory -Force -Path $taskState | Out-Null
Set-PrivateLocalAcl $taskState $true
$existingRdp = Join-Path $taskState 'Local-Desktop.rdp'
if (Test-Path -LiteralPath $existingRdp) { Set-PrivateLocalAcl $existingRdp $false }
$startedBridge = $false
$startedSession = $false
try {
    if (-not $preflight.desktop_ready) {
        # The supported launcher performs the fixed-egress and isolation checks.
        $initInfo = New-Object Diagnostics.ProcessStartInfo
        $initInfo.FileName = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
        $initInfo.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + (Join-Path $taskRoot 'Start-Claude-WSL.ps1') + '" -Mode Init'
        $initInfo.UseShellExecute = $false
        $initInfo.CreateNoWindow = $true
        $initInfo.RedirectStandardOutput = $true
        $initInfo.RedirectStandardError = $true
        $initializer = [Diagnostics.Process]::Start($initInfo)
        $outTask = $initializer.StandardOutput.ReadToEndAsync()
        $errTask = $initializer.StandardError.ReadToEndAsync()
        if (-not $initializer.WaitForExit(60000)) { throw 'Workspace initialization is still running; desktop was not started.' }
        if ($initializer.ExitCode -ne 0) { throw ('Workspace initialization failed. ' + $errTask.Result) }
        $preflight = Invoke-LinuxControl 'local-preflight'
        if (-not $preflight.ok) { throw 'Desktop preflight changed during initialization.' }
        Stop-OwnedBridge
        $dimensions = $Resolution.Split('x')
        $arguments = @('-NoProfile','-STA','-ExecutionPolicy','Bypass','-File',('"' + (Join-Path $taskRoot 'Clipboard-Bridge.ps1') + '"'),'-Gateway',$preflight.gateway,'-Backend','Remote','-Resolution',$Resolution)
        $bridge = Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -ArgumentList $arguments -WindowStyle Hidden -PassThru -RedirectStandardOutput (Join-Path $taskState 'bridge.stdout.log') -RedirectStandardError (Join-Path $taskState 'bridge.stderr.log')
        @{pid=$bridge.Id;start_ticks=$bridge.StartTime.ToUniversalTime().Ticks} | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $taskState 'bridge.json') -Encoding utf8
        $startedBridge = $true
        $deadline = [DateTime]::UtcNow.AddSeconds(30)
        do {
            if ($bridge.HasExited) { throw 'Desktop session exited. See the local desktop bridge logs.' }
            Start-Sleep -Milliseconds 300
            $current = Invoke-LinuxControl 'local-status'
        } until ($current.desktop_ready -or [DateTime]::UtcNow -ge $deadline)
        if (-not $current.desktop_ready) { throw 'Desktop did not become ready within 30 seconds.' }
        $startedSession = $true
    } elseif (-not (Test-BridgeAlive)) {
        Stop-OwnedBridge
        $arguments = @('-NoProfile','-STA','-ExecutionPolicy','Bypass','-File',('"' + (Join-Path $taskRoot 'Clipboard-Bridge.ps1') + '"'),'-Gateway',$preflight.gateway,'-Backend','Remote','-Resolution',$Resolution)
        $bridge = Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -ArgumentList $arguments -WindowStyle Hidden -PassThru -RedirectStandardOutput (Join-Path $taskState 'bridge.stdout.log') -RedirectStandardError (Join-Path $taskState 'bridge.stderr.log')
        @{pid=$bridge.Id;start_ticks=$bridge.StartTime.ToUniversalTime().Ticks} | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $taskState 'bridge.json') -Encoding utf8
        Start-Sleep -Milliseconds 800
        if($bridge.HasExited){throw 'The clipboard peer could not reattach; desktop session retained.'}
    }

    $current = Invoke-LinuxControl 'local-start'
    if (-not $current.desktop_ready -or -not $current.rdp) { throw 'The RDP transport did not become ready.' }
    $rdpPath = Join-Path $taskState 'Local-Desktop.rdp'
    # Windows RDP receives a current-user DPAPI blob, never a plaintext password.
    $credential = Invoke-LinuxControl 'local-credential'
    Add-Type -AssemblyName System.Security
    $passwordBytes = [Text.Encoding]::Unicode.GetBytes($credential.password)
    try {
        $protectedBytes = [Security.Cryptography.ProtectedData]::Protect($passwordBytes, $null, [Security.Cryptography.DataProtectionScope]::CurrentUser)
        $protectedPassword = [BitConverter]::ToString($protectedBytes).Replace('-', '')
    } finally {
        [Array]::Clear($passwordBytes, 0, $passwordBytes.Length)
        $credential = $null
    }
    $dimensions = $Resolution.Split('x')
    $rdp = @(
        'screen mode id:i:1',
        ('desktopwidth:i:' + $dimensions[0]),
        ('desktopheight:i:' + $dimensions[1]),
        'session bpp:i:24',
        ('full address:s:' + $current.wsl_ip + ':3390'),
        'username:s:local-desktop',
        ('password 51:b:' + $protectedPassword),
        'prompt for credentials:i:0',
        'enablecredsspsupport:i:0',
        'authentication level:i:2',
        'negotiate security layer:i:1',
        'autoreconnection enabled:i:1',
        'redirectclipboard:i:0','redirectprinters:i:0','redirectdrives:i:0',
        'redirectsmartcards:i:0','redirectcomports:i:0','audiomode:i:2',
        'use multimon:i:0','dynamic resolution:i:1','smart sizing:i:0'
    )
    $rdp | Set-Content -LiteralPath $rdpPath -Encoding unicode
    $protectedPassword = $null
    if (-not $NoConnect) {
        Start-Process -FilePath "$env:SystemRoot\System32\mstsc.exe" -ArgumentList ('"' + $rdpPath + '"')
    }
    $current | ConvertTo-Json -Depth 8
} catch {
    if ($startedBridge -or $startedSession) {
        try { Invoke-LinuxControl 'local-stop' | Out-Null } catch { Write-Warning 'Local desktop cleanup needs inspection; use Status.' }
        Stop-OwnedBridge
    }
    throw
}

