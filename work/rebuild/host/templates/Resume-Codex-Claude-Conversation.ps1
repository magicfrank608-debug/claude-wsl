param([guid]$SessionId)
$ErrorActionPreference = 'Stop'
$cli = @('--resume')
if ($SessionId) { $cli += $SessionId.ToString() }
& (Join-Path $PSScriptRoot 'Start-Claude-WSL.ps1') -Mode Claude -Command $cli
exit $LASTEXITCODE
