#requires -RunAsAdministrator
param([Parameter(Mandatory)][string]$Workspace)
$ErrorActionPreference = 'Stop'
$workspacePath = (Resolve-Path -LiteralPath $Workspace).ProviderPath
if (!(Test-Path -LiteralPath (Join-Path $workspacePath 'outputs\Start-Claude-WSL.ps1') -PathType Leaf)) {
    throw 'Select the restored workspace root.'
}
$root=Join-Path $env:ProgramData 'ClaudeWslDesktop'
$components=@('Prepare','Network')
if (Test-Path -LiteralPath $root) { throw 'Desktop support already exists. Refusing to replace it.' }
foreach ($part in $components) {
    if (Get-ScheduledTask -TaskName "ClaudeWslDesktop-$part" -ErrorAction SilentlyContinue) { throw "Task already exists: $part" }
}
$account=[Security.Principal.WindowsIdentity]::GetCurrent()
$sid=$account.User.Value
$managedFiles=@('Common-Desktop.ps1','Prepare-Desktop.ps1','Network-Desktop.ps1','Manage-Desktop.ps1')
foreach ($name in $managedFiles) {
    if (!(Test-Path -LiteralPath (Join-Path $PSScriptRoot "programdata/ClaudeWslDesktop/$name") -PathType Leaf)) {throw "Source missing: $name"}
}
# The Network task runs elevated; executable files must be writable only by administrators.
$null=New-Item -ItemType Directory -Path $root
& icacls.exe $root /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' "*${sid}:(OI)(CI)RX" | Out-Null
if ($LASTEXITCODE) { throw "Could not secure $root" }
$published=@()
try {
    foreach ($name in $managedFiles) { Copy-Item -LiteralPath (Join-Path $PSScriptRoot "programdata/ClaudeWslDesktop/$name") -Destination (Join-Path $root $name) }
    @{workspace=$workspacePath} | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $root 'deployment.json') -Encoding UTF8
    'disabled' | Set-Content -LiteralPath (Join-Path $root 'disabled')
    $state=Join-Path $env:LOCALAPPDATA 'ClaudeWslDesktop'
    $null=[IO.Directory]::CreateDirectory($state)
    'disabled' | Set-Content -LiteralPath (Join-Path $state 'disabled')
    $trigger=New-ScheduledTaskTrigger -AtLogOn -User $account.Name
    $settings=New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) -MultipleInstances IgnoreNew
    foreach ($part in $components) {
        $level=if ($part -eq 'Network') {'Highest'} else {'Limited'}
        $principal=New-ScheduledTaskPrincipal -UserId $account.Name -LogonType Interactive -RunLevel $level
        $arg='-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "'+(Join-Path $root "$part-Desktop.ps1")+'"'
        $action=New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -Argument $arg
        $task=Register-ScheduledTask -TaskName "ClaudeWslDesktop-$part" -Action $action -Principal $principal -Trigger $trigger -Settings $settings
        $published += $task.TaskName
    }
} catch {
    foreach ($name in $published) { Unregister-ScheduledTask -TaskName $name -Confirm:$false }
    throw "Desktop installation stopped with disabled markers. Review $root before retrying. $($_.Exception.Message)"
}
Write-Output 'Desktop tasks installed with the remote desktop disabled. The Start-Remote-Desktop launcher enables it.'
