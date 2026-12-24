Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$script:RemoteRoot = Join-Path $env:ProgramData 'ClaudeWslRemote'
$script:OwnerFile = Join-Path $script:RemoteRoot 'owner.json'
$script:Utf8 = New-Object System.Text.UTF8Encoding($false)

function Assert-Admin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    if (-not ([Security.Principal.WindowsPrincipal]::new($identity)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Run this management operation in an elevated PowerShell window.'
    }
}
function Write-Utf8([string]$Path, [string]$Text) {
    [IO.File]::WriteAllText($Path, $Text, $script:Utf8)
}
function Read-Owner {
    if (-not (Test-Path -LiteralPath $script:OwnerFile)) { throw 'Remote access is not installed.' }
    Get-Content -LiteralPath $script:OwnerFile -Raw | ConvertFrom-Json
}
function Invoke-CapturedProcess([string]$Executable,[string]$Arguments,[int]$TimeoutSeconds=90) {
    $start=New-Object Diagnostics.ProcessStartInfo
    $start.FileName=$Executable
    $start.Arguments=$Arguments
    $start.UseShellExecute=$false
    $start.CreateNoWindow=$true
    $start.RedirectStandardInput=$true
    $start.RedirectStandardOutput=$true
    $start.RedirectStandardError=$true
    $start.StandardOutputEncoding=$script:Utf8
    $start.StandardErrorEncoding=$script:Utf8
    # ProcessStartInfo bypasses PowerShell 7's Windows PowerShell environment cleanup.
    $start.EnvironmentVariables['PSModulePath']="$env:WINDIR\System32\WindowsPowerShell\v1.0\Modules;$env:ProgramFiles\WindowsPowerShell\Modules"
    $start.EnvironmentVariables['WSL_UTF8']='1'
    $process=New-Object Diagnostics.Process
    $process.StartInfo=$start
    try {
        [void]$process.Start()
        $process.StandardInput.Close()
        $stdout=$process.StandardOutput.ReadToEndAsync()
        $stderr=$process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit($TimeoutSeconds*1000)) { $process.Kill(); throw 'Child process timed out.' }
        [pscustomobject]@{ExitCode=$process.ExitCode;Stdout=$stdout.Result;Stderr=$stderr.Result}
    } finally { $process.Dispose() }
}
function Assert-Owner($Owner) {
    if ([Security.Principal.WindowsIdentity]::GetCurrent().User.Value -ne $Owner.Sid) {
        throw 'Run as the Windows account that owns Claude-WSL, including when elevated.'
    }
}
function Get-Tailscale {
    $exe = Join-Path $env:ProgramFiles 'Tailscale\tailscale.exe'
    if (-not (Test-Path -LiteralPath $exe)) { throw 'Tailscale is not installed.' }
    $exe
}
function Get-TailStatus {
    $exe = Get-Tailscale
    $result = & $exe status --json
    if ($LASTEXITCODE -ne 0) { throw 'Cannot query Tailscale.' }
    $result | ConvertFrom-Json
}
function Assert-TailIPv4([string]$Address) {
    $ip = $null
    if (-not [Net.IPAddress]::TryParse($Address, [ref]$ip)) { throw 'Invalid IP address.' }
    $bytes = $ip.GetAddressBytes()
    if ($bytes.Length -ne 4 -or $bytes[0] -ne 100 -or $bytes[1] -lt 64 -or $bytes[1] -gt 127) {
        throw 'Expected a Tailscale IPv4 address in 100.64.0.0/10.'
    }
}
function Normalize-PublicKey([string]$Path) {
    $value = (Get-Content -LiteralPath $Path -Raw).Trim()
    if ($value -notmatch '^ssh-ed25519\s+([A-Za-z0-9+/]+={0,2})(?:\s+[^\r\n]*)?$') {
        throw 'Expected one plain Ed25519 public key, without authorized_keys options.'
    }
    $canonical = 'ssh-ed25519 ' + $Matches[1]
    $temp = Join-Path $env:TEMP ('claude-public-' + [Guid]::NewGuid().ToString('N') + '.pub')
    try {
        Write-Utf8 $temp ($canonical + "`n")
        $null = & "$env:WINDIR\System32\OpenSSH\ssh-keygen.exe" -lf $temp
        if ($LASTEXITCODE -ne 0) { throw 'Invalid SSH public key.' }
    } finally { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
    $canonical
}
function Invoke-LinuxPython([string]$Code, [string[]]$Arguments = @()) {
    $encoded = [Convert]::ToBase64String($script:Utf8.GetBytes($Code))
    $expression = "exec(__import__('base64').b64decode('$encoded'))"
    $env:WSL_UTF8 = '1'
    $nativeArgs='-d Claude-WSL -u root --exec /usr/bin/python3 -c "'+$expression+'" '+($Arguments -join ' ')
    $result=Invoke-CapturedProcess "$env:WINDIR\System32\wsl.exe" $nativeArgs
    if ($result.ExitCode -ne 0) { throw ('WSL management command failed: '+$result.Stderr) }
    $result.Stdout.TrimEnd()
}
function Set-LinuxClient([string]$Name, [string]$Key = '') {
    $code = @'
import base64, datetime, os, pathlib, sys
name, encoded = sys.argv[1:]
p = pathlib.Path('/home/claude/.local/share/cursor-ssh/authorized_keys')
original = p.read_text() if p.exists() else ''
begin = '# claude-remote:' + name + ':begin'
end = '# claude-remote:' + name + ':end'
lines, active = [], False
for line in original.splitlines():
    if line == begin:
        if active: raise RuntimeError('Malformed key markers')
        active = True
    elif line == end:
        if not active: raise RuntimeError('Malformed key markers')
        active = False
    elif not active: lines.append(line)
if active: raise RuntimeError('Unclosed key marker')
if encoded != '-':
    key = base64.b64decode(encoded).decode()
    lines += [begin, 'no-agent-forwarding,no-X11-forwarding ' + key + ' claude-remote:' + name, end]
stamp = datetime.datetime.now().strftime('%Y%m%d%H%M%S%f')
if p.exists():
    backup = p.with_name('authorized_keys.remote-backup.' + stamp)
    backup.write_text(original)
    os.chmod(backup, 0o600)
    os.chown(backup, 1000, 1000)
temp = p.with_name('authorized_keys.remote-new')
temp.write_text('\n'.join(lines) + '\n')
os.chmod(temp, 0o600)
os.chown(temp, 1000, 1000)
os.replace(temp, p)
'@
    $encoded = if ($Key) { [Convert]::ToBase64String($script:Utf8.GetBytes($Key)) } else { '-' }
    Invoke-LinuxPython $code @($Name, $encoded) | Out-Null
}
function Get-Clients {
    $path = Join-Path $script:RemoteRoot 'clients.json'
    if (Test-Path -LiteralPath $path) {
        $parsed=Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        foreach ($client in $parsed) { Write-Output $client }
    }
}
function Test-WorkspaceReady {
    # Listing running distros does not start one. A health check executed by
    # Windows sshd must never boot WSLg inside service session 0.
    $running=Invoke-CapturedProcess "$env:WINDIR\System32\wsl.exe" '--list --running --quiet' 15
    if($running.ExitCode -ne 0 -or @($running.Stdout -split '\r?\n' | ForEach-Object {$_.Trim()} | Where-Object {$_ -ceq 'Claude-WSL'}).Count -eq 0){return $false}
    if (-not (Get-NetTCPConnection -State Listen -LocalPort 17897 -ErrorAction SilentlyContinue)) { return $false }
    $code=@'
import json, subprocess, sys
s=json.loads(subprocess.check_output(['/usr/local/sbin/claude-egress-guard','status'],text=True))
p=subprocess.run(['/usr/sbin/ip','netns','exec','claude-work','/usr/bin/ss','-lnt'],capture_output=True,text=True)
sys.exit(0 if s.get('open') and s.get('monitor_alive') and p.returncode == 0 and '127.0.0.1:2222' in p.stdout else 1)
'@
    try { Invoke-LinuxPython $code | Out-Null; return $true } catch { return $false }
}
function Save-Clients([object[]]$Clients) {
    $path = Join-Path $script:RemoteRoot 'clients.json'
    Write-Utf8 ($path + '.new') (ConvertTo-Json -InputObject @($Clients) -Depth 6)
    Move-Item -LiteralPath ($path + '.new') -Destination $path -Force
}
function Set-OuterKeys([object[]]$Clients) {
    $lines = @($Clients | ForEach-Object {
        'from="' + $_.TailIP + '",no-agent-forwarding,no-port-forwarding,no-X11-forwarding,no-pty ' + $_.HostKey + ' claude-remote:' + $_.Name
    })
    Write-Utf8 (Join-Path $script:RemoteRoot 'authorized_keys') (($lines -join "`n") + "`n")
}
function New-ClientFirewall($Client, [string]$HostIP, [string]$InterfaceAlias) {
    $name = 'ClaudeWslRemote-' + $Client.Name
    Get-NetFirewallRule -Name $name -ErrorAction SilentlyContinue | Remove-NetFirewallRule
    New-NetFirewallRule -Name $name -DisplayName ('Claude WSL Remote - ' + $Client.Name) -Direction Inbound -Action Allow -Protocol TCP -LocalPort 22222 -LocalAddress $HostIP -RemoteAddress $Client.TailIP -InterfaceAlias $InterfaceAlias -Profile Any | Out-Null
}
