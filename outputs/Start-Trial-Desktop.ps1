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
    # A transient IP-check timeout closes the existing guard. Retry through the
    # normal launcher, preserving the pinned-exit and isolation checks.
    for($attempt=1;$attempt -le 3;$attempt++){
        ('Network initialization attempt '+$attempt) | Add-Content -LiteralPath $launchLog -Encoding utf8
        & $launcher -Mode Init *>> $launchLog
        if($LASTEXITCODE -eq 0){break}
        if($attempt -lt 3){Start-Sleep -Seconds 2}
    }
    if($LASTEXITCODE -ne 0){throw ('Desktop network initialization failed. Log: '+$launchLog)}
    # Read-only check: notify on degraded graphics; never restart or stop work.
    try {
        & (Join-Path $PSScriptRoot 'Check-WSLg-Display.ps1') -WarnIfDegraded *>> $launchLog
    } catch {
        ('Display health check unavailable: '+$_.Exception.Message) | Add-Content -LiteralPath $launchLog -Encoding utf8
    }
    & $launcher -Mode Run -Command @('/usr/local/bin/claude-trial-desktop') *>> $launchLog
    if($LASTEXITCODE -ne 0){
        $details=(Get-Content -LiteralPath $launchLog -Tail 12 -ErrorAction SilentlyContinue)-join [Environment]::NewLine
        throw ('Desktop startup failed. Log: '+$launchLog+[Environment]::NewLine+$details)
    }
} catch {
    $failureMessage=$_.Exception.Message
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
