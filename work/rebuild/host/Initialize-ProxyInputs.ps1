param(
    [Parameter(Mandatory)][string]$Workspace,
    [Parameter(Mandatory)][string]$PrivateInputDirectory
)
$ErrorActionPreference='Stop'
$root=(Resolve-Path -LiteralPath $Workspace).ProviderPath
$target=Join-Path $root 'runtime/proxy'
if (!(Test-Path -LiteralPath (Join-Path $target 'mihomo.exe') -PathType Leaf)) {throw 'Select a staged workspace first.'}
$upstreams = @('node.json','upstreams.json')
$selected = @($upstreams | Where-Object { Test-Path -LiteralPath (Join-Path $PrivateInputDirectory $_) -PathType Leaf })
if ($selected.Count -ne 1) { throw 'Supply exactly one upstream file in a separate input directory.' }
foreach ($file in $upstreams + 'alternate-exit.json') {
    if (Test-Path -LiteralPath (Join-Path $target $file)) { throw 'An upstream or exit configuration already exists.' }
}
$names=@($selected[0],'exit.json','approved-exit.pin')
foreach ($name in $names) {
    if (Test-Path -LiteralPath (Join-Path $target $name)) {throw 'Private inputs already exist. Refusing to replace them.'}
    if (!(Test-Path -LiteralPath (Join-Path $PrivateInputDirectory $name) -PathType Leaf)) {throw "Missing private input: $name"}
}
$pin=(Get-Content -LiteralPath (Join-Path $PrivateInputDirectory 'approved-exit.pin') -Raw).Trim()
$ip=$null
if (![Net.IPAddress]::TryParse($pin,[ref]$ip) -or $ip.AddressFamily -ne 'InterNetwork' -or $ip.ToString() -ne $pin) {throw 'Invalid pinned server IPv4.'}
# Validate in memory using the same policy as the staged launcher.
$preparer=Join-Path $root 'runtime/prepare-proxy.cjs'
& node.exe $preparer --check-inputs (Resolve-Path -LiteralPath $PrivateInputDirectory).ProviderPath
if ($LASTEXITCODE -ne 0) { throw 'Private inputs disagree with the pinned policy.' }
$sid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
& icacls.exe $target /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' "*${sid}:(OI)(CI)F" | Out-Null
if ($LASTEXITCODE) {throw 'Could not apply private directory permissions.'}
$created=@()
try {
    foreach ($name in $names) {
        $to=Join-Path $target $name
        [IO.File]::Copy((Resolve-Path -LiteralPath (Join-Path $PrivateInputDirectory $name)).ProviderPath,$to,$false)
        $created += $to
    }
    & node.exe $preparer --check-inputs $target
    if ($LASTEXITCODE -ne 0) { throw 'Copied private inputs failed validation.' }
} catch {
    foreach($file in $created){[IO.File]::Delete($file)}
    throw
}
Write-Output 'Private inputs installed. Use the regular launcher after the guest policy has also been provisioned.'
