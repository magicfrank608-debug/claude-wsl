# Replace a copy of the program with a published commit: Test-Update.ps1 OWNER/REPOSITORY SHA
param([Parameter(Mandatory)][string]$Repository, [Parameter(Mandatory)][string]$Sha)
$ErrorActionPreference = 'Stop'
$project = (Resolve-Path (Join-Path $PSScriptRoot '../..')).ProviderPath
$copy = Join-Path ([IO.Path]::GetTempPath()) 'claude wsl update'
if (Test-Path -LiteralPath $copy) { Remove-Item -LiteralPath $copy -Recurse -Force }
$null = New-Item -ItemType Directory -Path (Join-Path $copy 'runtime/proxy'), (Join-Path $copy 'panel')
[IO.File]::WriteAllText((Join-Path $copy 'runtime/proxy/exit.json'), 'private')
[IO.File]::WriteAllText((Join-Path $copy 'panel/server.cjs'), 'old')
$script = Join-Path $project 'outputs/Update-Project.ps1'
$latest = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script -Action Check -Repository $Repository
if ($LASTEXITCODE -ne 0 -or $latest -notmatch '^[0-9a-f]{40} \d{4}-\d\d-\d\d$') { throw "FAIL check: $latest" }
Write-Output "ok   latest version: $latest"
& powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script -Action Apply -Repository $Repository -Sha $Sha -Root $copy
if ($LASTEXITCODE -ne 0) { throw 'FAIL apply' }
if ([IO.File]::ReadAllText((Join-Path $copy 'runtime/proxy/exit.json')) -ne 'private') { throw 'FAIL private settings changed' }
if (![IO.File]::ReadAllText((Join-Path $copy 'version.txt')).StartsWith("$Sha 20")) { throw 'FAIL version.txt' }
if ((Get-FileHash (Join-Path $copy 'panel/server.cjs')).Hash -ne (Get-FileHash (Join-Path $project 'panel/server.cjs')).Hash) { throw 'FAIL files differ' }
if (([IO.File]::ReadAllText((Join-Path $copy 'Claude-WSL.cmd'))) -notmatch "`r`n") { throw 'FAIL line endings of Claude-WSL.cmd' }
Write-Output 'ok   the program is replaced and private settings stay'
exit 0
