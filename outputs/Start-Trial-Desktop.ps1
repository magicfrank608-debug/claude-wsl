# Prefer this engine's modules even when started from a PowerShell 7 terminal.
if ($PSVersionTable.PSEdition -eq 'Desktop') {
    $native = Join-Path $PSHOME 'Modules'
    $env:PSModulePath = (@($native) + @($env:PSModulePath -split ';' | Where-Object { $_ -and $_ -ne $native })) -join ';'
}
$desktopMutex = [Threading.Mutex]::new($false, 'Local\ClaudeWSL-TrialDesktop-Launcher')
$desktopMutexOwned = $false
try {
    try { $desktopMutexOwned = $desktopMutex.WaitOne(0) }
    catch [Threading.AbandonedMutexException] { $desktopMutexOwned = $true }
    if (-not $desktopMutexOwned) { Write-Output 'Claude-WSL trial desktop is already running.'; exit 0 }
    # Also recognize a desktop started before this single-instance protection was installed.
    $existingLauncher = Get-CimInstance Win32_Process | Where-Object {
        $_.ProcessId -ne $PID -and $_.Name -in @('pwsh.exe','powershell.exe') -and
        $_.CommandLine -notmatch '(?i)\s-(?:Command|EncodedCommand)(?:\s|:)' -and
        $_.CommandLine -match ('(?i)(?:^|\s)-File\s+' + '["]?' + [regex]::Escape($PSCommandPath) + '["]?(?:\s|$)')
    } | Select-Object -First 1
    if ($existingLauncher) { Write-Output 'Claude-WSL trial desktop is already running.'; exit 0 }
$ErrorActionPreference='Stop'
# Each invocation needs its own log: a healthy desktop keeps its launcher alive.
$runId=(Get-Date -Format 'yyyyMMdd-HHmmss-fff')+'-'+$PID+'-'+[Guid]::NewGuid().ToString('N').Substring(0,8)
$launchLog=Join-Path $PSScriptRoot ('trial-desktop-launch-'+$runId+'.log')
$launchLog|Set-Content -LiteralPath (Join-Path $PSScriptRoot 'trial-desktop-last-log.txt') -Encoding utf8
try {
    $launcher=Join-Path $PSScriptRoot 'Start-Claude-WSL.ps1'
    # Windows PowerShell 5.1 can turn native stderr into a terminating
    # error under *>> and Stop. Keep both pipes outside its error stream.
    function Invoke-DesktopStage([string]$Stage) {
        $info = New-Object Diagnostics.ProcessStartInfo
        $info.FileName = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
        $info.Arguments = '-NoProfile -ExecutionPolicy Bypass -File "' + $launcher + '" -Mode ' + $Stage
        if ($Stage -eq 'Run') { $info.Arguments += ' -Command /usr/local/bin/claude-trial-desktop' }
        $info.UseShellExecute = $false
        $info.CreateNoWindow = $true
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        $info.StandardOutputEncoding = [Text.Encoding]::UTF8
        $info.StandardErrorEncoding = [Text.Encoding]::UTF8
        "Starting $Stage" | Add-Content -LiteralPath $launchLog -Encoding utf8
        $child = [Diagnostics.Process]::Start($info)
        try {
            $stdout = $child.StandardOutput.ReadToEndAsync()
            $stderr = $child.StandardError.ReadToEndAsync()
            $child.WaitForExit()
            # A background proxy can retain inherited pipe handles after Init exits.
            foreach ($stream in @($stderr, $stdout)) {
                if ($stream.Wait(1000)) {
                    if ($stream.Result) { $stream.Result.Trim() | Add-Content -LiteralPath $launchLog -Encoding utf8 }
                } else {
                    'Output pipe still open after child exit.' | Add-Content -LiteralPath $launchLog -Encoding utf8
                }
            }
            "$Stage exit code $($child.ExitCode)" | Add-Content -LiteralPath $launchLog -Encoding utf8
            return $child.ExitCode
        } finally { $child.Dispose() }
    }
    # A transient IP-check timeout closes the existing guard. Retry through the
    # normal launcher, preserving the pinned-exit and isolation checks.
    for($attempt=1;$attempt -le 3;$attempt++){
        ('Network initialization attempt '+$attempt) | Add-Content -LiteralPath $launchLog -Encoding utf8
        $stageExit = Invoke-DesktopStage Init
        if($stageExit -eq 0){break}
        if($attempt -lt 3){Start-Sleep -Seconds 2}
    }
    if($stageExit -ne 0){throw ('Desktop network initialization failed. Log: '+$launchLog)}
    # Read-only check: notify on degraded graphics; never restart or stop work.
    try {
        & { $ErrorActionPreference = 'Continue'; & (Join-Path $PSScriptRoot 'Check-WSLg-Display.ps1') -WarnIfDegraded } *>&1 | Add-Content -LiteralPath $launchLog -Encoding utf8
    } catch {
        ('Display health check unavailable: '+$_.Exception.Message) | Add-Content -LiteralPath $launchLog -Encoding utf8
    }
    $stageExit = Invoke-DesktopStage Run
    if($stageExit -ne 0){
        $details=(Get-Content -LiteralPath $launchLog -Tail 12 -ErrorAction SilentlyContinue)-join [Environment]::NewLine
        throw ('Desktop startup failed. Log: '+$launchLog+[Environment]::NewLine+$details)
    }
} catch {
    $failureMessage=$_.Exception.Message
    $failureMessage | Add-Content -LiteralPath $launchLog -Encoding utf8 -ErrorAction SilentlyContinue
    $failureMessage | Set-Content -LiteralPath (Join-Path $PSScriptRoot 'trial-desktop-error.txt') -Encoding utf8
    try {
        Add-Type -AssemblyName System.Windows.Forms
        [System.Windows.Forms.MessageBox]::Show(
            "桌面启动失败。详细错误已保存到：`n$launchLog`n`n$failureMessage",
            'Claude-WSL 桌面启动失败',
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
    } catch {
        # Keep the original failure and log even if a dialog cannot be shown.
    }
    exit 1
}

} finally {
    if ($desktopMutexOwned) { $desktopMutex.ReleaseMutex() }
    $desktopMutex.Dispose()
}
