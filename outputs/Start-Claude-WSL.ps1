param(
    [ValidateSet('Shell','Claude','Login','Browser','Init','Run','Stop','UpdateDesktop','InstallApps','Status')]
    [string]$Mode = 'Shell',
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$Command
)
$ErrorActionPreference = 'Stop'
if ($null -eq $Command) { $Command = @() } # @($null) would add an empty argument.
$taskUtf8 = New-Object System.Text.UTF8Encoding($false)
$OutputEncoding = $taskUtf8
[Console]::InputEncoding = $taskUtf8
[Console]::OutputEncoding = $taskUtf8
$taskRoot = Split-Path -Parent $PSScriptRoot
$taskRuntime = Join-Path $taskRoot 'runtime'
$taskPrivate = Join-Path $taskRuntime 'proxy'
$taskExe = Join-Path $taskPrivate 'mihomo.exe'
$env:WSL_UTF8 = '1'
# Tasks and other launchers do not pass through Claude-WSL.cmd, which adds the private Node.js.
if (!(Get-Command node.exe -ErrorAction SilentlyContinue)) { $env:PATH += ';' + (Join-Path $taskRuntime 'node') }


# binding.json describes the generated configuration. Only this receipt describes a
# configuration that this launcher actually started and observed listening.
$taskConfig = Join-Path $taskPrivate 'config.yaml'
$taskAppliedFile = Join-Path $taskPrivate 'applied-config.json'

function Get-ProxyListener([string]$Gateway) {
    $listeners = @(Get-NetTCPConnection -State Listen -LocalPort 17897 -ErrorAction SilentlyContinue)
    if ($listeners.Count -eq 0) { return }
    $owners = @($listeners.OwningProcess | Sort-Object -Unique)
    if ($owners.Count -ne 1) { throw 'Port 17897 has multiple owners.' }
    $process = Get-Process -Id $owners[0]
    if ($process.Path -ne $taskExe) { throw 'Port 17897 belongs to another program.' }
    [pscustomobject]@{
        Process = $process
        CorrectAddress = ($listeners.Count -eq 1 -and $listeners[0].LocalAddress -eq $Gateway)
    }
}

function Stop-DedicatedProxy($Process) {
    if ($Process -and -not $Process.HasExited) {
        if ($Process.Path -ne $taskExe) { throw 'Unexpected proxy executable.' }
        Stop-Process -InputObject $Process -ErrorAction Stop
        if (-not $Process.WaitForExit(5000)) { throw 'Dedicated proxy did not stop.' }
    }
}

function Open-ProxyLock {
    $lockFile = Join-Path $taskPrivate 'launcher.lock'
    $wait = [Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        try { return [IO.File]::Open($lockFile, 'OpenOrCreate', 'ReadWrite', 'None') }
        catch [IO.IOException] {
            if (($_.Exception.GetBaseException().HResult -band 0xffff) -ne 32 -or $wait.Elapsed.TotalSeconds -ge 30) { throw }
            Start-Sleep -Milliseconds 100
        }
    }
}

function Initialize-DedicatedProxy {
    $process = $null
    try {
        $listener = Get-ProxyListener $taskGateway
        if ($listener) { $process = $listener.Process }
        $subscription = Get-Item -LiteralPath (Join-Path $taskPrivate 'subscription.json') -ErrorAction SilentlyContinue
        if ($subscription -and $subscription.LastWriteTimeUtc -lt [DateTime]::UtcNow.AddDays(-1)) {
            # Best effort: a failed update keeps yesterday's nodes.
            & node.exe (Join-Path $taskRuntime 'subscription.cjs')
        }
        & node.exe (Join-Path $taskRuntime 'prepare-proxy.cjs') $taskGateway $taskSource $taskPhysicalRoute.InterfaceAlias | Out-Null
        if ($LASTEXITCODE -ne 0) { throw 'The required fixed-exit proxy configuration is invalid.' }
        $hash = (Get-FileHash -LiteralPath $taskConfig -Algorithm SHA256).Hash
        if ($listener -and $listener.CorrectAddress) {
            $applied = $null
            if (Test-Path -LiteralPath $taskAppliedFile -PathType Leaf) {
                try { $applied = Get-Content -LiteralPath $taskAppliedFile -Raw | ConvertFrom-Json -ErrorAction Stop }
                catch { $applied = $null }
            }
            if ($applied -is [pscustomobject] -and $applied.configSha256 -eq $hash -and
                $applied.processId -eq $process.Id -and
                $applied.startTimeUtcTicks -ceq $process.StartTime.ToUniversalTime().Ticks.ToString([Globalization.CultureInfo]::InvariantCulture)) { return }
        }
        & $taskExe -t -d $taskPrivate -f $taskConfig | Out-Null
        if ($LASTEXITCODE -ne 0) { throw 'Dedicated proxy configuration failed validation.' }
        Stop-DedicatedProxy $process
        $process = Start-Process -FilePath $taskExe -ArgumentList @('-d',('"' + $taskPrivate + '"'),'-f',('"' + $taskConfig + '"')) `
            -WindowStyle Hidden -RedirectStandardOutput (Join-Path $taskPrivate 'stdout.log') `
            -RedirectStandardError (Join-Path $taskPrivate 'stderr.log') -PassThru
        $deadline = [Diagnostics.Stopwatch]::StartNew()
        do {
            if ($process.HasExited) { throw 'Dedicated proxy exited during startup.' }
            $listener = Get-ProxyListener $taskGateway
            if ($listener) {
                if ($listener.Process.Id -ne $process.Id -or -not $listener.CorrectAddress) {
                    throw 'Unexpected listener on the dedicated proxy port.'
                }
                $receipt = @{configSha256=$hash; processId=$process.Id; startTimeUtcTicks=$process.StartTime.ToUniversalTime().Ticks.ToString([Globalization.CultureInfo]::InvariantCulture)}
                $temp = $taskAppliedFile + '.new'
                [IO.File]::WriteAllText($temp, ($receipt | ConvertTo-Json -Compress), $taskUtf8)
                if ([IO.File]::Exists($taskAppliedFile)) {
                    [IO.File]::Replace($temp, $taskAppliedFile, [NullString]::Value)
                } else {
                    [IO.File]::Move($temp, $taskAppliedFile)
                }
                if ($subscription) { $script:taskWarmUp = $true }
                return
            }
            Start-Sleep -Milliseconds 100
        } while ($deadline.Elapsed.TotalSeconds -lt 5)
        throw 'Dedicated proxy did not open its expected listener.'
    } catch {
        try { & wsl.exe -d Claude-WSL -u root --exec /usr/local/sbin/claude-egress-guard close invalid_proxy_configuration }
        finally { Stop-DedicatedProxy $process }
        throw
    }
}

if ($Mode -eq 'Status') {
    # Asking a stopped distribution would start it.
    $running = @(& wsl.exe --list --running --quiet | ForEach-Object { $_.Trim() })
    if ($running -notcontains 'Claude-WSL') { Write-Output ('Claude-WSL ' + [char]0x672A + [char]0x8FD0 + [char]0x884C); exit 0 }
    & wsl.exe -d Claude-WSL -u root --exec /usr/local/sbin/claude-egress-guard explain
    exit $LASTEXITCODE
}
if ($Mode -eq 'Claude' -and $env:CLAUDE_WSL_ARGS) {
    # powershell.exe -File cannot pass arguments that start with a dash, so Claude-WSL.cmd
    # hands over its raw command line. The first word is the command itself.
    $words = @([regex]::Matches($env:CLAUDE_WSL_ARGS, '(?:"[^"]*"|[^\s"])+') | ForEach-Object { $_.Value.Replace('"', '') })
    $Command = @($words | Select-Object -Skip 1)
}

$taskLock = Open-ProxyLock
try {
    if ($Mode -eq 'Stop') {
        # The firewall rules are shared with other distributions and would survive the shutdown.
        & wsl.exe -d Claude-WSL -u root --exec /usr/local/sbin/claude-egress-guard remove
        & wsl.exe --terminate Claude-WSL
        if ($LASTEXITCODE -ne 0) { throw 'Could not stop Claude-WSL.' }
        $listener = Get-ProxyListener
        if ($listener) { Stop-DedicatedProxy $listener.Process }
        Write-Output 'Claude-WSL and its dedicated proxy stopped. Clash Verge was not changed.'
        exit 0
    }

    $taskRouteText = & wsl.exe -d Claude-WSL -u root --exec ip -j route
    if ($LASTEXITCODE -ne 0) { throw 'Claude-WSL is unavailable.' }
    $taskRoutes = $taskRouteText | ConvertFrom-Json
    $taskDefault = @($taskRoutes | Where-Object dst -eq 'default')[0]
    $taskConnected = @($taskRoutes | Where-Object { $_.prefsrc -and $_.dev -eq $taskDefault.dev })[0]
    if (-not $taskDefault.gateway -or -not $taskConnected.prefsrc) { throw 'WSL NAT gateway could not be identified.' }
    $taskGateway = $taskDefault.gateway
    $taskSource = $taskConnected.prefsrc
    $taskPhysicalNames = @(Get-NetAdapter -Physical | Where-Object Status -eq 'Up' | Select-Object -ExpandProperty Name)
    $taskPhysicalRoute = Get-NetRoute -AddressFamily IPv4 -DestinationPrefix '0.0.0.0/0' |
        Where-Object InterfaceAlias -in $taskPhysicalNames |
        Sort-Object @{ Expression = { $_.RouteMetric + (Get-NetIPInterface -InterfaceIndex $_.InterfaceIndex -AddressFamily IPv4).InterfaceMetric } } |
        Select-Object -First 1
    if (-not $taskPhysicalRoute) { throw 'No active physical IPv4 route was found.' }
    Initialize-DedicatedProxy
} finally {
    $taskLock.Dispose()
}
if ($taskWarmUp) {
    # mihomo needs a few seconds to find a working node after it starts.
    for ($attempt = 0; $attempt -lt 5; $attempt++) {
        $report = & wsl.exe -d Claude-WSL -u root --exec /usr/local/sbin/claude-egress-guard ensure $taskGateway
        if ($LASTEXITCODE -eq 0) { break }
        # A site answered with another address, so waiting does not help.
        if ("$report" -match '"ip": "[0-9.]+"') { break }
        Start-Sleep -Seconds 3
    }
}

$taskAction = switch ($Mode) {
    'Init' { 'init' }
    'Shell' { 'shell' }
    'Claude' { 'run' }
    'Login' { 'run' }
    'Browser' { 'browser' }
    'Run' { 'run' }
    'UpdateDesktop' { 'admin' }
    'InstallApps' { 'admin' }
}
$taskMaintenance = @('/usr/bin/setpriv','--no-new-privs','--bounding-set=-net_admin,-net_raw,-sys_admin,-sys_ptrace,-sys_module,-sys_boot,-sys_time')
$taskClaude = '/usr/local/bin/claude-code'
if ($Mode -eq 'Claude') {
    # Not there yet when the files on Windows are newer than the distribution.
    & wsl.exe -d Claude-WSL -u root --exec /usr/bin/test -x $taskClaude
    if ($LASTEXITCODE -ne 0) { $taskClaude = '/home/claude/.local/bin/claude' }
}
[string[]]$taskLinuxCommand = switch ($Mode) {
    'Claude' { @($taskClaude) + @($Command) }
    'Login' { @('/home/claude/.local/bin/claude','auth','login','--claudeai') + @($Command) }
    'Browser' { if ($Command) { $Command } else { @('about:blank') } }
    'Run' { if (-not $Command) { throw 'Run mode requires a Linux command.' }; $Command }
    'UpdateDesktop' { $taskMaintenance + '/usr/local/sbin/claude-update-desktop' }
    'InstallApps' { $taskMaintenance + '/usr/local/sbin/claude-install-apps' }
    default { @() }
}
if ($Mode -eq 'Run' -and $Command.Count -eq 1 -and $Command[0] -eq '/usr/local/bin/claude-trial-desktop') {
    & powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'Clipboard-Bridge.ps1') -Gateway $taskGateway
    exit $LASTEXITCODE
}
& wsl.exe -d Claude-WSL -u root --exec /usr/local/sbin/claude-workspace $taskAction $taskGateway @taskLinuxCommand
exit $LASTEXITCODE
