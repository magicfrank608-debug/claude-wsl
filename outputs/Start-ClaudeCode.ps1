param(
    [string]$Distro = $env:CLAUDE_WSL_DISTRO,
    [string]$User = $env:CLAUDE_WSL_USER,
    [switch]$Check
)
$ErrorActionPreference = 'Stop'
$wsl = (Get-Command wsl.exe -CommandType Application -ErrorAction Stop | Select-Object -First 1).Source
$options = @()
if ($Distro) { $options += @('--distribution', $Distro) }
if ($User) { $options += @('--user', $User) }
$command = 'export PATH=$HOME/.local/bin:$PATH; exec claude'
if ($Check) { $command += ' --version' }
& $wsl @options --cd '~' --exec bash -lc $command
exit $LASTEXITCODE

