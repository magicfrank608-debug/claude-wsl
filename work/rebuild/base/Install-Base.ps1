param([Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9][A-Za-z0-9._-]*$')][string]$Distro,
      [switch]$VerifyOnly, [switch]$FreshProduction)
$ErrorActionPreference='Stop'
if($Distro -ieq 'Claude-WSL' -and -not $VerifyOnly -and -not $FreshProduction){
    throw 'For a new production seed explicitly pass -FreshProduction.'
}
$mode=if($VerifyOnly){'verify'}else{'install'}
& python.exe (Join-Path $PSScriptRoot 'transfer-base.py') $Distro $mode
if($LASTEXITCODE -ne 0){throw "Offline base $mode failed (exit $LASTEXITCODE)."}
