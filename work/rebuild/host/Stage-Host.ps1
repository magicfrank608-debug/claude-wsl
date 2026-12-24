#requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Destination,
    [switch]$VerifyOnly
)
$ErrorActionPreference = 'Stop'
$workspace = (Get-Item -LiteralPath (Join-Path $PSScriptRoot '../../..')).FullName
$destinationPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destination)
$sourceFiles = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'workspace-files.json') -Raw | ConvertFrom-Json
$portableFiles = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'portable-files.json') -Raw | ConvertFrom-Json

function Assert-Hash($file, $expected) {
    if ((Get-FileHash -Algorithm SHA256 -LiteralPath $file).Hash -ine $expected) {
        throw "Release hash mismatch: $file"
    }
}
function Get-ReleaseScript($entry) {
    $source=Join-Path $workspace $entry.path
    Assert-Hash $source $entry.sha256
    $content=[IO.File]::ReadAllText($source)
    if ($entry.path -match '\.cmd$') {
        $content=$content.Replace('%LOCALAPPDATA%\Microsoft\WindowsApps\pwsh.exe','pwsh.exe')
        $content=$content.Replace('C:\ProgramData\','%ProgramData%\')
    } elseif ($entry.path -like '*/Start-Cursor-Claude-WSL.ps1') {
        $content=$content -replace "(?m)^\s*\`$taskCursor='[^']*'", '    $taskCursor=if($env:CLAUDE_WSL_CURSOR_PATH){$env:CLAUDE_WSL_CURSOR_PATH}else{(Get-Command Cursor.exe -ErrorAction Stop).Source}'
    }
    return $content
}
function Test-Bundle($dir) {
    $index = Get-Content -Raw -LiteralPath (Join-Path $dir 'bundle.json') | ConvertFrom-Json
    $releasePaths = @($sourceFiles | ForEach-Object { 'workspace/'+$_.path }) + @($portableFiles.path)
    if ($index.format -ne 1 -or (Compare-Object $releasePaths @($index.files.path))) {
        throw 'Host bundle does not describe the release file list.'
    }
    $expected = @('bundle.json') + @($index.files.path)
    $actual = @(Get-ChildItem -File -Recurse -Force -LiteralPath $dir | ForEach-Object {
        [IO.Path]::GetRelativePath($dir,$_.FullName).Replace('\','/')
    })
    if (Compare-Object $expected $actual) { throw 'Host bundle file list differs from its manifest.' }
    foreach ($entry in $index.files) { Assert-Hash (Join-Path $dir $entry.path) $entry.sha256 }
    foreach ($entry in $portableFiles) { Assert-Hash (Join-Path $dir $entry.path) $entry.sha256 }
    # bundle.json travels with the files. Check transformed scripts against the
    # independently pinned sources too, including encoding and line endings.
    foreach ($entry in $sourceFiles) {
        $file = Join-Path $dir ('workspace/'+$entry.path)
        if ($entry.path -match '\.(cmd|ps1)$') {
            $encoding = [Text.UTF8Encoding]::new($entry.path -like '*.ps1')
            $content = Get-ReleaseScript $entry
            [byte[]]$bytes = $encoding.GetPreamble() + $encoding.GetBytes($content)
            $stream = [IO.MemoryStream]::new($bytes)
            try { Assert-Hash $file (Get-FileHash -InputStream $stream).Hash }
            finally { $stream.Dispose() }
        } else {
            Assert-Hash $file $entry.sha256
        }
    }
    foreach ($script in Get-ChildItem -File -Recurse -LiteralPath $dir -Filter '*.ps1') {
        $errors=$null; $tokens=$null
        $null=[Management.Automation.Language.Parser]::ParseFile($script.FullName,[ref]$tokens,[ref]$errors)
        if ($errors.Count) { throw "PowerShell syntax error in $($script.FullName): $($errors[0])" }
    }
    [pscustomobject]@{stage=$dir; verified=$index.files.Count; mode='offline-host-stage'}
}
if ($VerifyOnly) { Test-Bundle $destinationPath; return }
if (Test-Path -LiteralPath $destinationPath) { throw 'Choose a new destination.' }
$parent=Split-Path -Parent $destinationPath
if (!(Test-Path -LiteralPath $parent -PathType Container)) { throw 'Create the parent directory first.' }
# All writes happen in a new sibling; the requested name is published only after validation.
$stage=Join-Path $parent ('.host-stage-'+[guid]::NewGuid().ToString('N'))
$null=New-Item -ItemType Directory -Path $stage
foreach ($entry in $sourceFiles) {
    $source=Join-Path $workspace $entry.path
    $target=Join-Path $stage ('workspace/'+$entry.path)
    $null=[IO.Directory]::CreateDirectory((Split-Path -Parent $target))
    if ($entry.path -notmatch '\.(cmd|ps1)$') {
        Assert-Hash $source $entry.sha256
        Copy-Item -LiteralPath $source -Destination $target
        continue
    }
    $content=Get-ReleaseScript $entry
    # Windows PowerShell 5 uses the active code page for UTF-8 without BOM.
    [IO.File]::WriteAllText($target,$content,[Text.UTF8Encoding]::new($entry.path -like '*.ps1'))
}
foreach ($entry in $portableFiles) {
    $source=Join-Path $PSScriptRoot $entry.source
    Assert-Hash $source $entry.sha256
    $target=Join-Path $stage $entry.path
    $null=[IO.Directory]::CreateDirectory((Split-Path -Parent $target))
    Copy-Item -LiteralPath $source -Destination $target
}
$files=foreach ($file in Get-ChildItem -File -Recurse -Force -LiteralPath $stage) {
    [ordered]@{path=[IO.Path]::GetRelativePath($stage,$file.FullName).Replace('\','/');sha256=(Get-FileHash -LiteralPath $file.FullName).Hash.ToLowerInvariant()}
}
@{format=1; files=@($files)} | ConvertTo-Json -Depth 4 | Set-Content -Encoding utf8 -LiteralPath (Join-Path $stage 'bundle.json')
$null=Test-Bundle $stage
[IO.Directory]::Move($stage,$destinationPath)
Test-Bundle $destinationPath
