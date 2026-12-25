#requires -Version 5.1
# Run on Windows with powershell.exe or pwsh.exe. The fixture has no sockets.
param([string]$Launcher, [string]$Preparer, [string]$ConcurrentFixture,
      [ValidateSet('Live','Legacy')][string]$Profile='Live')
$ErrorActionPreference = 'Stop'
# A Python parent running under pwsh can pass PS7's modules into Windows PowerShell.
# Prefer the test engine's native cmdlets in this process and its fixture children.
if ($PSVersionTable.PSEdition -eq 'Desktop') {
    $nativeModules = Join-Path $PSHOME 'Modules'
    $env:PSModulePath = (@($nativeModules) + @($env:PSModulePath -split ';' | Where-Object { $_ -and $_ -ne $nativeModules })) -join ';'
}
$project = (Resolve-Path (Join-Path $PSScriptRoot '../..')).ProviderPath
$scratch = Join-Path ([IO.Path]::GetTempPath()) ('claude-proxy-test-' + [guid]::NewGuid().ToString('N'))
if ($ConcurrentFixture) {
    $scratch = [IO.Path]::GetFullPath($ConcurrentFixture)
    if ([IO.Path]::GetDirectoryName($scratch) -ne [IO.Path]::GetTempPath().TrimEnd('\') -or
        [IO.Path]::GetFileName($scratch) -notmatch '^claude-proxy-test-[0-9a-f]{32}$') {
        throw 'Expected a temporary test workspace'
    }
}
$private = Join-Path $scratch 'runtime/proxy'
$exe = Join-Path $private 'mihomo.exe'
$output = Join-Path $scratch 'outputs'
$oldExe = Join-Path $scratch 'old/runtime/proxy/mihomo.exe'.Replace('/', '\')  # A copy in another folder
$entry = Join-Path $output 'Start-Claude-WSL.ps1'
$utf8 = [Text.UTF8Encoding]::new($false)
$gateway = '192.0.2.1'
$source = '192.0.2.2'
$adapter = 'Fixture NIC'
$foreign = $false
$calls = [Collections.Generic.List[string]]::new()

function Save-Json($file, $data) {
    [IO.File]::WriteAllText((Join-Path $private $file), ($data | ConvertTo-Json -Compress), $utf8)
}
function Get-FixtureProxies {
    Get-Process -Name mihomo -ErrorAction SilentlyContinue | Where-Object { $_.Path -in $exe, $oldExe }
}
function wsl.exe {
    $global:LASTEXITCODE = 0
    if ($args -contains 'route') {
        return ConvertTo-Json -Compress -InputObject @(@{dst='default'; dev='eth0'; gateway=$gateway},
            @{dst='192.0.2.0/24'; dev='eth0'; prefsrc=$source})
    }
    if ($args -contains 'close') { $calls.Add('close'); return }
    if ($args -contains 'init') { $calls.Add('init'); return }
    throw 'Unexpected WSL call in test'
}
function Get-NetAdapter { param([switch]$Physical) [pscustomobject]@{Name=$adapter; Status='Up'} }
function Get-NetRoute { [pscustomobject]@{InterfaceAlias=$adapter; RouteMetric=1; InterfaceIndex=1} }
function Get-NetIPInterface { [pscustomobject]@{InterfaceMetric=1} }
function Get-NetTCPConnection {
    param($State, $LocalPort, $ErrorAction)
    if ($LocalPort -ne 17897) { throw 'Unexpected port in test' }
    if ($foreign) { [pscustomobject]@{OwningProcess=$PID; LocalAddress=$gateway}; return }
    foreach ($p in Get-FixtureProxies) {
        $bound = Join-Path (Split-Path -Parent $p.Path) ('listener-' + $p.Id)
        # Windows reuses process numbers, so a marker older than the process belongs to an earlier one.
        if ([IO.File]::Exists($bound) -and [IO.File]::GetLastWriteTimeUtc($bound) -ge $p.StartTime.ToUniversalTime()) {
            [pscustomobject]@{OwningProcess=$p.Id; LocalAddress=[IO.File]::ReadAllText($bound)}
        }
    }
}
function Stop-Process {
    param($Id, $InputObject, [switch]$Force)
    if ($InputObject) { $Id = $InputObject.Id }
    $p = Get-Process -Id $Id
    if ($p.Path -notin $exe, $oldExe) { throw 'TEST: attempted to stop a foreign process' }
    Microsoft.PowerShell.Management\Stop-Process -InputObject $p -Force:$Force
    $calls.Add('stop')
}
function Invoke-Fixture([string]$Scenario, [switch]$ShouldFail) {
    $calls.Clear()
    $errorMessage = $null
    try {
        & $entry -Mode Init | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "Exit $LASTEXITCODE" }
    } catch { $errorMessage = $_.Exception.Message }
    if (($ShouldFail -and !$errorMessage) -or (!$ShouldFail -and $errorMessage)) {
        throw "$Scenario returned an unexpected result: $errorMessage"
    }
    if ($errorMessage -like '*TEST:*') { throw $errorMessage }
    if ($calls.Contains('init') -eq $ShouldFail.IsPresent) { throw "$Scenario dispatched incorrectly" }
}
function Current-Id {
    $ps = @(Get-FixtureProxies)
    if ($ps.Count -ne 1) { throw 'Expected one fixture proxy' }
    $ps[0].Id
}
function Confirm-Restart($Scenario, $oldId) {
    Invoke-Fixture $Scenario
    if ((Current-Id) -eq $oldId) { throw "$Scenario reused an outdated process" }
    Write-Output "PASS $Scenario"
}

if ($ConcurrentFixture) {
    [IO.File]::WriteAllText((Join-Path $scratch "ready-$PID"), '')
    $deadline = [Diagnostics.Stopwatch]::StartNew()
    while (!(Test-Path -LiteralPath (Join-Path $scratch 'release-both'))) {
        if ($deadline.Elapsed.TotalSeconds -gt 15) { throw 'Timed out waiting for the runner' }
        Start-Sleep -Milliseconds 50
    }
    Invoke-Fixture 'parallel first start'
    [IO.File]::WriteAllText((Join-Path $scratch "result-$PID"), (Current-Id).ToString())
    return
}

try {
    $null = [IO.Directory]::CreateDirectory($private)
    $null = [IO.Directory]::CreateDirectory($output)
    if (!$Launcher) { $Launcher = Join-Path $project 'outputs/Start-Claude-WSL.ps1' }
    Copy-Item -LiteralPath $Launcher -Destination $entry
    if (!$Preparer) { $Preparer = Join-Path $project 'runtime/prepare-proxy.cjs' }
    Copy-Item -LiteralPath $Preparer -Destination (Join-Path $scratch 'runtime/prepare-proxy.cjs')
    # The launcher starts and stops an actual short-lived executable in our temp directory.
    # It implements the config validator and a PID-tagged readiness marker only.
    $stubSource = Join-Path $scratch 'ProxyDouble.cs'
    [IO.File]::WriteAllText($stubSource, @'
using System;
using System.Diagnostics;
using System.IO;
using System.Text.RegularExpressions;
using System.Threading;
class ProxyDouble {
    static int Main(string[] args) {
        string dir = Path.GetDirectoryName(typeof(ProxyDouble).Assembly.Location);
        if (Array.IndexOf(args, "-t") >= 0)
            return File.Exists(Path.Combine(dir, "reject-validation")) ? 1 : 0;
        if (File.Exists(Path.Combine(dir, "reject-start"))) return 1;
        if (File.Exists(Path.Combine(dir, "slow-start"))) Thread.Sleep(300);
        string config = File.ReadAllText(args[Array.IndexOf(args, "-f") + 1]);
        string ip = Regex.Match(config, @"""bind-address""\s*:\s*""([^""]+)""").Groups[1].Value;
        if (File.Exists(Path.Combine(dir, "wrong-address"))) ip = "192.0.2.254";
        // In one step, so that the launcher never reads a half-written marker.
        string marker = Path.Combine(dir, "listener-" + Process.GetCurrentProcess().Id);
        string part = Path.Combine(dir, "part-" + Process.GetCurrentProcess().Id);
        File.WriteAllText(part, ip);
        File.Delete(marker);
        File.Move(part, marker);
        Thread.Sleep(Timeout.Infinite);
        return 0;
    }
}
'@, $utf8)
    $compiler = Join-Path $env:WINDIR 'Microsoft.NET/Framework64/v4.0.30319/csc.exe'
    & $compiler /nologo /target:exe "/out:$exe" $stubSource
    if ($LASTEXITCODE -ne 0) { throw 'Could not compile the fixture proxy' }
    if ($Profile -eq 'Legacy') {
        Save-Json 'node.json' @{name='Pinned upstream'; type='socks5'; server='198.51.100.1'; port=1080}
    } else {
        $nodes = @(
            @{name='Configured upstream 1'; type='hysteria2'; server='198.51.100.1'; port=443}
            @{name='Configured upstream 2'; type='vless'; server='198.51.100.2'; port=443}
        )
        Save-Json 'upstreams.json' $nodes
    }
    $upstream = @{type='socks5'; server='203.0.113.1'; port=1080;
                  username='test'; password='fixture-a'; udp=$false}
    Save-Json 'exit.json' $upstream
    [IO.File]::WriteAllText((Join-Path $private 'approved-exit.pin'), $upstream.server, $utf8)

    # Both launcher processes observe the same cold directory, with a delayed listener.
    $slow = Join-Path $private 'slow-start'
    [IO.File]::WriteAllText($slow, '')
    $shell = (Get-Process -Id $PID).Path
    $children = @()
    try {
        foreach ($index in 1..2) {
            $child = Start-Process -FilePath $shell -WindowStyle Hidden -PassThru -ArgumentList @(
                '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $PSCommandPath + '"'),
                '-ConcurrentFixture', ('"' + $scratch + '"')) -RedirectStandardError (Join-Path $scratch "error-$index")
            # Cache the process handle on .NET Framework while the barrier keeps it alive.
            $null = $child.Handle
            $children += $child
        }
        $wait = [Diagnostics.Stopwatch]::StartNew()
        while (@(Get-ChildItem -LiteralPath $scratch -Filter 'ready-*').Count -lt 2) {
            if ($wait.Elapsed.TotalSeconds -gt 15) { throw 'Two concurrent launchers did not reach the barrier' }
            Start-Sleep -Milliseconds 50
        }
        [IO.File]::WriteAllText((Join-Path $scratch 'release-both'), '')
        foreach ($child in $children) {
            if (!$child.WaitForExit(20000)) { throw 'Concurrent launch timed out' }
            $result = Join-Path $scratch ('result-' + $child.Id)
            if ($child.ExitCode -ne 0 -or !(Test-Path -LiteralPath $result) -or
                [IO.File]::ReadAllText($result) -ne (Current-Id).ToString()) {
                $diag = @(Get-ChildItem -LiteralPath $scratch -Filter 'error-*' | Get-Content)
                throw "Concurrent launcher $($child.Id) returned $($child.ExitCode), result exists=$(Test-Path -LiteralPath $result). $diag"
            }
        }
        if (@(Get-ChildItem -LiteralPath $private -Filter 'listener-*').Count -ne 1) { throw 'More than one proxy started' }
        Write-Output 'PASS simultaneous cold starts'
    } finally {
        foreach ($child in $children) {
            if (!$child.HasExited) { Microsoft.PowerShell.Management\Stop-Process -InputObject $child -Force }
        }
    }
    [IO.File]::Delete($slow)
    $previous = Current-Id
    Invoke-Fixture 'unchanged'
    if ((Current-Id) -ne $previous) { throw 'Unchanged config restarted the listener' }
    Write-Output 'PASS first start and reuse'
    $config = Get-Content -LiteralPath (Join-Path $private 'config.yaml') -Raw | ConvertFrom-Json
    $expected = if ($Profile -eq 'Legacy') { 'Pinned upstream' } else { 'Upstream fallback' }
    if ($config.proxies[-1].'dialer-proxy' -ne $expected -or $config.rules.Count -ne 1 -or
        $config.rules[0] -ne 'MATCH,Pinned exit' -or $config.'lan-allowed-ips'.Count -ne 1 -or
        $config.'lan-allowed-ips'[0] -ne "$source/32") { throw 'Unexpected generated policy' }
    Write-Output "PASS $Profile configuration"
    $gateway = '192.0.2.10'; Confirm-Restart 'gateway change' $previous
    $previous = Current-Id; $source = '192.0.2.11'; Confirm-Restart 'source change' $previous
    $previous = Current-Id; $adapter = 'Other NIC'; Confirm-Restart 'adapter change' $previous
    $previous = Current-Id; $upstream.password = 'fixture-b'; Save-Json 'exit.json' $upstream
    Confirm-Restart 'upstream config change' $previous

    $applied = Join-Path $private 'applied-config.json'
    $previous = Current-Id
    [IO.File]::Delete($applied)
    Confirm-Restart 'legacy listener without applied state' $previous
    $previous = Current-Id
    Invoke-Fixture 'reuse after migration'
    if ((Current-Id) -ne $previous) { throw 'Migrated listener restarted twice' }
    [IO.File]::WriteAllText($applied, '{', $utf8)
    Confirm-Restart 'corrupt applied state' $previous
    $previous = Current-Id
    $other = Get-Content -LiteralPath $applied -Raw | ConvertFrom-Json
    $other.startTimeUtcTicks = '1'
    Save-Json 'applied-config.json' $other
    Confirm-Restart 'reused PID with different start time' $previous

    Get-FixtureProxies | ForEach-Object { Stop-Process -Id $_.Id; $null = $_.WaitForExit(5000) }
    $oldFolder = Split-Path -Parent $oldExe
    $null = [IO.Directory]::CreateDirectory($oldFolder)
    Copy-Item -LiteralPath $exe -Destination $oldExe
    Copy-Item -LiteralPath (Join-Path $private 'config.yaml') -Destination $oldFolder
    $old = Start-Process -FilePath $oldExe -WindowStyle Hidden -PassThru -ArgumentList @('-f', ('"' + (Join-Path $oldFolder 'config.yaml') + '"'))
    for ($i = 0; $i -lt 100 -and !(Get-NetTCPConnection -LocalPort 17897); $i++) { Start-Sleep -Milliseconds 50 }
    $settings = Join-Path $private 'exit.json'
    Move-Item -LiteralPath $settings -Destination "$settings.off"
    Invoke-Fixture 'new folder without settings' -ShouldFail
    if ($calls.Count -or (Current-Id) -ne $old.Id) { throw 'A folder without settings disturbed the running proxy' }
    Move-Item -LiteralPath "$settings.off" -Destination $settings
    Confirm-Restart 'proxy of another folder' $old.Id
    if ((Get-Process -Id (Current-Id)).Path -ne $exe) { throw 'The proxy of the other folder still runs' }

    $previous = Current-Id
    $foreign = $true
    Invoke-Fixture 'foreign listener' -ShouldFail
    $foreign = $false
    if (!$calls.Contains('close')) { throw 'Foreign listener did not close the gate' }
    if ((Current-Id) -ne $previous) { throw 'Foreign listener changed a process' }
    Write-Output 'PASS foreign listener'
    $upstream.udp = $true; Save-Json 'exit.json' $upstream
    Invoke-Fixture 'invalid private input' -ShouldFail
    if (!$calls.Contains('close')) { throw 'Invalid private input did not close the gate' }
    $upstream.udp = $false; Save-Json 'exit.json' $upstream
    Invoke-Fixture 'recovery after invalid input'
    Write-Output 'PASS invalid private input and recovery'
    if ($Profile -ne 'Legacy') {
        $nodes[0]['skip-cert-verify'] = $true
        Save-Json 'upstreams.json' $nodes
        Invoke-Fixture 'certificate verification disabled' -ShouldFail
        if (!$calls.Contains('close')) { throw 'Insecure configuration did not close the gate' }
        $nodes[0].Remove('skip-cert-verify')
        Save-Json 'upstreams.json' $nodes
        Invoke-Fixture 'recovery after certificate policy rejection'
        Write-Output 'PASS certificate policy and recovery'
    }

    $pin = Join-Path $private 'approved-exit.pin'
    [IO.File]::WriteAllText($pin, '203.0.113.99', $utf8)
    Invoke-Fixture 'wrong exit pin' -ShouldFail
    if (!$calls.Contains('close')) { throw 'Wrong pin did not close the gate' }
    [IO.File]::WriteAllText($pin, $upstream.server, $utf8)
    Invoke-Fixture 'pin recovery'
    Write-Output 'PASS exit pin mismatch and recovery'

    $validation = Join-Path $private 'reject-validation'
    $null = New-Item -ItemType File -Path $validation
    $adapter = 'Third NIC'
    Invoke-Fixture 'validator rejection' -ShouldFail
    [IO.File]::Delete($validation)
    Invoke-Fixture 'validator recovery'
    Write-Output 'PASS validator rejection and recovery'

    $startup = Join-Path $private 'reject-start'
    $null = New-Item -ItemType File -Path $startup
    $source = '192.0.2.12'
    Invoke-Fixture 'startup failure' -ShouldFail
    [IO.File]::Delete($startup)
    Invoke-Fixture 'startup recovery'
    $previous = Current-Id
    Invoke-Fixture 'reuse after recovery'
    if ((Current-Id) -ne $previous) { throw 'Repeated recovery restarted the listener' }
    Write-Output 'PASS startup failure, recovery and reuse'

    $wrongAddress = Join-Path $private 'wrong-address'
    $null = New-Item -ItemType File -Path $wrongAddress
    $gateway = '192.0.2.30'
    Invoke-Fixture 'listener bound to wrong address' -ShouldFail
    [IO.File]::Delete($wrongAddress)
    Invoke-Fixture 'recover expected binding'
    Write-Output 'PASS wrong bound address and recovery'
} finally {
    foreach ($p in Get-FixtureProxies) {
        Microsoft.PowerShell.Management\Stop-Process -InputObject $p -Force
        $null = $p.WaitForExit(5000)
    }
    $resolved = [IO.Path]::GetFullPath($scratch)
    if ([IO.Directory]::Exists($resolved) -and [IO.Path]::GetDirectoryName($resolved) -eq [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\') -and [IO.Path]::GetFileName($resolved) -match '^claude-proxy-test-[0-9a-f]{32}$') {
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
