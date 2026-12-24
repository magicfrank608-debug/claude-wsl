param([switch]$Pair, [switch]$Background)

$ErrorActionPreference = 'Stop'
$env:WSL_UTF8 = '1'
$app = Join-Path $env:LOCALAPPDATA 'Programs\t3code\T3 Code (Beta).exe'
if (-not (Test-Path -LiteralPath $app -PathType Leaf)) {
    throw 'The Windows T3 Code desktop app was not found.'
}
$launcher = Join-Path $PSScriptRoot 'Start-Claude-WSL.ps1'
$pwshPath = Join-Path $PSHOME 'pwsh.exe'
$bridgeUrl = 'http://127.0.0.1:43773'
$sshPath = Join-Path $env:WINDIR 'System32\OpenSSH\ssh.exe'

function Invoke-IsolatedCommand([string[]]$Arguments) {
    $literalArgs = ($Arguments | ForEach-Object { "'" + $_.Replace("'", "''") + "'" }) -join ','
    $literalPath = "'" + $launcher.Replace("'", "''") + "'"
    $invocation = '$ProgressPreference = ''SilentlyContinue''; ' + "& $literalPath -Mode Run -Command @($literalArgs)"
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($invocation))
    $lines = & $pwshPath -NoProfile -EncodedCommand $encoded
    if ($LASTEXITCODE -ne 0) {
        throw 'The isolated Claude-WSL command failed. Check the fixed-egress preflight.'
    }
    $lines
}

function Test-T3Bridge {
    try {
        $response = Invoke-WebRequest -Uri "$bridgeUrl/" -NoProxy -TimeoutSec 2
        return $response.StatusCode -eq 200
    } catch {
        return $false
    }
}

function Open-T3Desktop {
    if (-not $Pair) {
        Start-Process -FilePath $app
        return
    }
    $pairOutput = Invoke-IsolatedCommand @(
        '/home/claude/.local/bin/t3','pair','--ttl','5m','--label','Windows T3 Code'
    )
    $entry = $pairOutput | Where-Object { $_ -match '^Pairing URL: http://127\.0\.0\.1:3773/pair#\S+$' } | Select-Object -First 1
    if (-not $entry) {
        throw 'T3 Code did not return a local pairing link.'
    }
    $localUrl = $entry.Substring('Pairing URL: '.Length)
    $pairUrl = $bridgeUrl + ([uri]$localUrl).PathAndQuery + ([uri]$localUrl).Fragment
    $appLink = 't3code://pair?pairingUrl=' + [uri]::EscapeDataString($pairUrl)
    Start-Process -FilePath $appLink
}

function Stop-T3Tunnel([Diagnostics.Process]$Tunnel) {
    if ($null -ne $Tunnel) {
        try {
            if (-not $Tunnel.HasExited) { $Tunnel.Kill() }
        } finally {
            $Tunnel.Dispose()
        }
    }
}

function Start-T3Tunnel {
    Invoke-IsolatedCommand @('/home/claude/.local/bin/t3-claude-workspace','--windows') | Out-Host
    $startInfo = [Diagnostics.ProcessStartInfo]::new($sshPath)
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    foreach ($arg in @('-N','-T','-o','BatchMode=yes','-o','ExitOnForwardFailure=yes','-o','ConnectTimeout=12',
        '-L','127.0.0.1:43773:127.0.0.1:3773','Claude-WSL-Isolated')) {
        $startInfo.ArgumentList.Add($arg)
    }
    $tunnel = [Diagnostics.Process]::Start($startInfo)
    try {
        for ($attempt = 0; $attempt -lt 30; $attempt++) {
            if ($tunnel.HasExited) { throw 'The isolated SSH tunnel could not start.' }
            $listener = Get-NetTCPConnection -LocalAddress 127.0.0.1 -LocalPort 43773 -State Listen -ErrorAction SilentlyContinue
            if ($listener.OwningProcess -eq $tunnel.Id -and (Test-T3Bridge)) { return $tunnel }
            Start-Sleep -Milliseconds 300
        }
        throw 'The isolated SSH tunnel did not reach the WSL T3 server.'
    } catch {
        Stop-T3Tunnel $tunnel
        throw
    }
}

function Enter-T3Mutex([Threading.Mutex]$Mutex, [int]$Timeout) {
    try { return $Mutex.WaitOne($Timeout) }
    catch [Threading.AbandonedMutexException] { return $true }
}

if ($Background -and $Pair) { throw 'Pairing requires the interactive launch mode.' }
$tunnelMutex = [Threading.Mutex]::new($false, 'Local\ClaudeWSL-T3Code-43773')
$startupMutex = $null
$ownsStartup = $false
$ownsTunnel = $false
try {
    if ($Background) {
        $startupMutex = [Threading.Mutex]::new($false, 'Local\ClaudeWSL-T3Code-Autostart')
        $ownsStartup = Enter-T3Mutex $startupMutex 0
        if (-not $ownsStartup) { return }
    }
    $ownsTunnel = Enter-T3Mutex $tunnelMutex $(if ($Background) { -1 } else { 0 })
    if (-not $ownsTunnel) {
        if (-not (Test-T3Bridge)) { throw 'The isolated T3 tunnel is starting or unavailable.' }
        Open-T3Desktop
        return
    }
    do {
        $ssh = $null
        try {
            $ssh = Start-T3Tunnel
            if ($Background) {
                $failures = 0
                while (-not $ssh.WaitForExit(15000)) {
                    if (Test-T3Bridge) { $failures = 0 }
                    else { $failures++ }
                    if ($failures -ge 2) { break }
                }
            } else {
                Write-Host "Windows T3 Code is connected through $bridgeUrl. Keep this window open to use the tunnel."
                Open-T3Desktop
                while (-not $ssh.WaitForExit(1000)) { }
                if ($ssh.ExitCode -ne 0) { throw 'The isolated SSH tunnel disconnected.' }
            }
        } catch {
            if (-not $Background) { throw }
        } finally {
            Stop-T3Tunnel $ssh
        }
        if ($Background) { Start-Sleep -Seconds 10 }
    } while ($Background)
} finally {
    if ($ownsTunnel) { $tunnelMutex.ReleaseMutex() }
    $tunnelMutex.Dispose()
    if ($null -ne $startupMutex) {
        if ($ownsStartup) { $startupMutex.ReleaseMutex() }
        $startupMutex.Dispose()
    }
}
