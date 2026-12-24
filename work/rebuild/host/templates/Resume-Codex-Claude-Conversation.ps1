param([guid]$SessionId)
$ErrorActionPreference = 'Stop'
$cli = @('--resume')
if ($SessionId) { $cli += $SessionId.ToString() }
$cli += @('--model','claude-opus-5-5','--effort','high')
& (Join-Path $PSScriptRoot 'Start-Claude-WSL.ps1') -Mode Claude -Command $cli
exit $LASTEXITCODE
