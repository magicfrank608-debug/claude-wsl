$ErrorActionPreference = 'Stop'
$env:WSL_UTF8 = '1'
$wsl = Join-Path $env:WINDIR 'System32\wsl.exe'
$distribution = @('-d', 'Claude-WSL', '-u', 'root', '--exec')
$launcher = Join-Path $PSScriptRoot 'Start-Claude-WSL.ps1'

function Get-IsolatedGuardStatus {
    $status = & $wsl @distribution /usr/local/sbin/claude-egress-guard status
    if ($LASTEXITCODE -ne 0) { throw 'Cannot read the Claude-WSL network guard.' }
    $status | ConvertFrom-Json
}

$deadline = [Diagnostics.Stopwatch]::StartNew()
do {
    $guard = Get-IsolatedGuardStatus
    if (-not $guard.open -and -not $guard.auto_recovery_eligible -and
        $guard.reason -ne 'boot_or_policy_change') {
        throw "The Claude-WSL network guard requires manual attention ($($guard.reason))."
    }

    $listener = & $wsl @distribution ip netns exec claude-work ss -H -lnt 'sport = :2222'
    $ready = $LASTEXITCODE -eq 0 -and $listener -match '127\.0\.0\.1:2222\s'
    if ($ready -and $guard.open -and $guard.monitor_alive) { exit 0 }

    if (-not $ready -or -not $guard.monitor_alive -or $guard.reason -eq 'boot_or_policy_change') {
        # The workspace launcher initializes the proxy, verifies the exit, then
        # starts sshd as the isolated user. The sshd helper serializes starts.
        & $launcher -Mode Run -Command @('/usr/local/bin/cursor-isolated-sshd')
        if ($LASTEXITCODE -eq 0) { exit 0 }
    }
    Start-Sleep -Seconds 1
} while ($deadline.Elapsed.TotalSeconds -lt 25)

throw 'Timed out waiting for Claude-WSL SSH and its verified network exit.'
