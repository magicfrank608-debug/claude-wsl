$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'Common.ps1')
$owner=Read-Owner
Assert-Owner $owner
$lock=$null
try {
    $deadline=[DateTime]::UtcNow.AddSeconds(95)
    while(-not $lock){
        try{$lock=[IO.File]::Open((Join-Path $script:RemoteRoot 'logs\prepare.lock'),'OpenOrCreate','ReadWrite','None')}
        catch [IO.IOException]{if([DateTime]::UtcNow -ge $deadline){throw 'Initialization lock timeout.'};Start-Sleep -Milliseconds 500}
    }
    $env:PATH=(Join-Path $env:ProgramFiles 'nodejs')+';'+$env:PATH
    $env:WSL_UTF8='1'
    foreach($pin in $owner.PinnedFiles){
        if((Get-FileHash -LiteralPath $pin.Path -Algorithm SHA256).Hash -ne $pin.Sha256){throw ('Pinned dependency changed: '+$pin.Path)}
    }
    $launcher=Join-Path $owner.Workspace 'outputs\Start-Claude-WSL.ps1'
    for($attempt=1;$attempt -le 3;$attempt++){
        [IO.File]::AppendAllText((Join-Path $script:RemoteRoot 'logs\workspace.log'),[DateTime]::UtcNow.ToString('o')+" scheduled initialization attempt=$attempt`n",$script:Utf8)
        try {
            # The existing launcher was authored without StrictMode; do not impose
            # the management scripts' stricter missing-property rules on it.
            Set-StrictMode -Off
            & $launcher -Mode Run -Command @('/usr/local/bin/cursor-isolated-sshd')
            $launcherExit=$LASTEXITCODE
        } finally { Set-StrictMode -Version Latest }
        if($launcherExit -eq 0 -and (Test-WorkspaceReady)){exit 0}
        Start-Sleep -Seconds 2
    }
    throw 'Fixed-exit verification or isolated SSH startup failed.'
}catch{
    [IO.File]::AppendAllText((Join-Path $script:RemoteRoot 'logs\workspace.log'),[DateTime]::UtcNow.ToString('o')+' ERROR '+$_.Exception.Message+"`n",$script:Utf8)
    throw
}finally{if($lock){$lock.Dispose()}}
