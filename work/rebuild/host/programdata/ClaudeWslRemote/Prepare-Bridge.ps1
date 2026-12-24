$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'Common.ps1')
$owner=Read-Owner
Assert-Owner $owner
foreach ($pin in $owner.PinnedFiles) {
    if ((Get-FileHash -LiteralPath $pin.Path -Algorithm SHA256).Hash -ne $pin.Sha256) { throw ('Pinned dependency changed: '+$pin.Path) }
}
if (Test-WorkspaceReady) { exit 0 }
# Keep daemon startup outside the SSH service job and under the logged-in owner.
$task=Get-ScheduledTask -TaskName 'ClaudeWslRemote-Prepare'
if ($task.State -ne 'Running') { Start-ScheduledTask -InputObject $task }
$deadline=[DateTime]::UtcNow.AddSeconds(85)
do {
    Start-Sleep -Seconds 1
    if (Test-WorkspaceReady) { exit 0 }
} while ([DateTime]::UtcNow -lt $deadline)
throw 'Workspace recovery failed. Ensure the WSL owner is logged in and inspect logs/workspace.log.'
