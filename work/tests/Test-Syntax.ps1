# Parse every script with the running engine, exactly as it reads files from disk.
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).ProviderPath
$failed = 0
foreach ($file in Get-ChildItem -LiteralPath $root -Recurse -File -Filter '*.ps1') {
    $bytes = [IO.File]::ReadAllBytes($file.FullName)
    $marked = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
    if (!$marked -and ($bytes | Where-Object { $_ -gt 127 } | Select-Object -First 1)) {
        Write-Output "FAIL $($file.FullName): non-ASCII text needs a UTF-8 byte order mark for PowerShell 5.1"
        $failed++
    }
    $errors = $null; $tokens = $null
    $null = [Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors)
    foreach ($problem in $errors) { Write-Output "FAIL $($file.FullName): $problem"; $failed++ }
}
if ($failed) { exit 1 }
Write-Output 'All scripts parse.'
