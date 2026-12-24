function Invoke-DesktopProcess {
    param([string]$File,[string]$Arguments,[int]$Timeout=20000)
    $info=New-Object Diagnostics.ProcessStartInfo
    $info.FileName=$File;$info.Arguments=$Arguments
    $info.UseShellExecute=$false;$info.CreateNoWindow=$true
    $info.RedirectStandardOutput=$true;$info.RedirectStandardError=$true
    $info.StandardOutputEncoding=[Text.Encoding]::UTF8
    $info.StandardErrorEncoding=[Text.Encoding]::UTF8
    $process=New-Object Diagnostics.Process
    $process.StartInfo=$info
    try {
        if(-not $process.Start()){throw 'Could not start helper process'}
        $stdout=$process.StandardOutput.ReadToEndAsync()
        $stderr=$process.StandardError.ReadToEndAsync()
        if(-not $process.WaitForExit($Timeout)){
            $process.Kill()
            throw 'Helper timed out; retry on next health check.'
        }
        if(-not $stdout.Wait(3000)){throw 'Helper stdout did not close after process exit; retry shortly.'}
        $text=$stdout.GetAwaiter().GetResult()
        $errorText=''
        if($stderr.Wait(1000)){$errorText=$stderr.GetAwaiter().GetResult()}
        if($process.ExitCode -ne 0){throw ('Helper failed: '+$errorText.Trim())}
        return $text
    } finally {$process.Dispose()}
}
function Invoke-DesktopControl {
    param([ValidateSet('status','ensure')][string]$Action)
    Invoke-DesktopProcess -File "$env:SystemRoot\System32\wsl.exe" -Arguments ('-d Claude-WSL -u root --exec /usr/local/sbin/claude-remote-control '+$Action)
}
