$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'Common.ps1')
Assert-Admin
Assert-Owner (Read-Owner)
$deadline=[DateTime]::UtcNow.AddSeconds(90)
do {
    $tail=Get-TailStatus
    if ($tail.BackendState -eq 'Running') {
        & (Join-Path $PSScriptRoot 'Manage-Remote.ps1') -Action ConfigureNetwork
        exit 0
    }
    Start-Sleep -Seconds 3
} while ([DateTime]::UtcNow -lt $deadline)
throw 'Tailscale login/network is not ready. Log in, then run this task again.'
