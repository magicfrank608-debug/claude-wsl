# Start a native program with redirected binary streams. Works in Windows PowerShell 5.1,
# whose .NET Framework has no ProcessStartInfo.ArgumentList.
function ConvertTo-NativeArgument([string]$Value) {
    # wsl.exe reads the raw command line and does not recognize quoted options.
    if ($Value -and $Value -notmatch '[\s"]') { return $Value }
    # Standard C runtime rules: double the backslashes before a quote and at the end.
    '"' + ($Value -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1') + '"'
}
function Start-NativeProcess([string]$File, [string[]]$Arguments, [switch]$RedirectInput, [string]$WorkingDirectory) {
    $utf8 = New-Object Text.UTF8Encoding($false)
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = $File
    $info.Arguments = ($Arguments | ForEach-Object { ConvertTo-NativeArgument $_ }) -join ' '
    $info.UseShellExecute = $false
    if ($WorkingDirectory) { $info.WorkingDirectory = $WorkingDirectory }
    $info.RedirectStandardInput = $RedirectInput
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.StandardErrorEncoding = $utf8
    $info.StandardOutputEncoding = $utf8
    # .NET Framework writes the preamble of the console encoding to the new process's
    # stdin as soon as it starts, which would corrupt a binary stream.
    $previous = [Console]::InputEncoding
    try {
        if ($RedirectInput) { [Console]::InputEncoding = $utf8 }
        [Diagnostics.Process]::Start($info)
    } finally { if ($RedirectInput) { [Console]::InputEncoding = $previous } }
}
