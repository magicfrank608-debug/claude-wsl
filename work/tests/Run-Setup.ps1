# Runs outputs/Setup.ps1 on Linux for setup-resume.sh. Replaces only the Windows firewall and network queries.
$env:PROCESSOR_ARCHITECTURE = 'AMD64'
function global:Get-NetFirewallRule { if (!$env:FAKE_NO_FIREWALL) { [pscustomobject]@{Name='Claude-WSL-Proxy'} } }
function global:Get-NetFirewallApplicationFilter { [pscustomobject]@{Program=[IO.Path]::GetFullPath((Join-Path $env:FAKE_ROOT 'runtime/proxy/mihomo.exe'))} }
function global:Get-NetTCPConnection { }
$options = @{}
for ($i = 0; $i -lt $args.Count; $i++) {
    $name = $args[$i].TrimStart('-')
    if ($i + 1 -lt $args.Count -and $args[$i + 1] -notlike '-*') { $options[$name] = $args[++$i] } else { $options[$name] = $true }
}
& (Join-Path $env:FAKE_ROOT 'outputs/Setup.ps1') @options
exit $LASTEXITCODE
