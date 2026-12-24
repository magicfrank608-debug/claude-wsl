$ErrorActionPreference='Stop'
$runId=(Get-Date -Format 'yyyyMMdd-HHmmss-fff')+'-'+$PID
$launchLog=Join-Path $PSScriptRoot ('cursor-linux-launch-'+$runId+'.log')
$launcher=Join-Path $PSScriptRoot 'Start-Claude-WSL.ps1'
$gate=[Threading.Mutex]::new($false,'Local\ClaudeWSLCursorDesktopStartup')
$held=$false
try {
    try { $held=$gate.WaitOne(60000) } catch [Threading.AbandonedMutexException] { $held=$true }
    if(-not $held){throw '另一个 Cursor 桌面启动仍在进行，请稍后重试。'}
    & $launcher -Mode Run -Command @('/usr/local/bin/cursor-desktop-isolated','--check-desktop') *>> $launchLog
    if($LASTEXITCODE -eq 20){
        Start-Process -FilePath (Join-Path $PSHOME 'pwsh.exe') -ArgumentList @('-NoProfile','-WindowStyle','Hidden','-File',('"'+(Join-Path $PSScriptRoot 'Start-Trial-Desktop.ps1')+'"')) -WindowStyle Hidden | Out-Null
        $ready=$false
        for($attempt=0;$attempt -lt 12;$attempt++){
            Start-Sleep -Seconds 1
            & $launcher -Mode Run -Command @('/usr/local/bin/cursor-desktop-isolated','--check-desktop') *>> $launchLog
            if($LASTEXITCODE -eq 0){$ready=$true;break}
            if($LASTEXITCODE -ne 20){throw "Xfce 桌面预检失败。日志：$launchLog"}
        }
        if(-not $ready){throw "Xfce 桌面未能就绪。日志：$launchLog"}
    } elseif($LASTEXITCODE -ne 0){throw "Xfce 桌面预检失败。日志：$launchLog"}
    $gate.ReleaseMutex();$held=$false
    & $launcher -Mode Run -Command @('/usr/local/bin/cursor-desktop-isolated','--new-window') *>> $launchLog
    if($LASTEXITCODE -ne 0){throw "Linux Cursor 启动失败。请保存并正常退出仍在独立窗口运行的 Linux Cursor，再重试。日志：$launchLog"}
} catch {
    $failureMessage=$_.Exception.Message
    $failureMessage | Add-Content -LiteralPath $launchLog -Encoding utf8
    Add-Type -AssemblyName System.Windows.Forms
    [System.Windows.Forms.MessageBox]::Show($failureMessage,'Cursor Xfce 启动失败',[System.Windows.Forms.MessageBoxButtons]::OK,[System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
    exit 1
} finally {
    if($held){$gate.ReleaseMutex()}
    $gate.Dispose()
}