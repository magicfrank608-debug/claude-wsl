# Start a native program with redirected binary streams. Works in Windows PowerShell 5.1,
# whose .NET Framework has no ProcessStartInfo.ArgumentList.
function ConvertTo-NativeArgument([string]$Value) {
    # Standard C runtime rules: double the backslashes before a quote and at the end.
    '"' + ($Value -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"'
}
function Start-NativeProcess([string]$File, [string[]]$Arguments, [switch]$RedirectInput) {
    $utf8 = New-Object Text.UTF8Encoding($false)
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = $File
    $info.Arguments = ($Arguments | ForEach-Object { ConvertTo-NativeArgument $_ }) -join ' '
    $info.UseShellExecute = $false
    $info.RedirectStandardInput = $RedirectInput
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.StandardErrorEncoding = $utf8
    $info.StandardOutputEncoding = $utf8
    [Diagnostics.Process]::Start($info)
}
