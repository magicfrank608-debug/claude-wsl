#requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Destination,
    [switch]$VerifyOnly
)
$ErrorActionPreference = 'Stop'
$workspace = (Get-Item -LiteralPath (Join-Path $PSScriptRoot '../../..')).FullName
$destinationPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destination)
$release = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'release-files.json') -Raw | ConvertFrom-Json
# Bundle path -> source path.
$sources = [ordered]@{}
foreach ($path in $release.workspace) { $sources['workspace/' + $path] = Join-Path $workspace $path }
foreach ($path in $release.host) { $sources[$path] = Join-Path $PSScriptRoot $path }

function Get-Sha256($file) { (Get-FileHash -Algorithm SHA256 -LiteralPath $file).Hash.ToLowerInvariant() }
function Get-BundleFiles($dir) {
    foreach ($file in Get-ChildItem -File -Recurse -Force -LiteralPath $dir) {
        [IO.Path]::GetRelativePath($dir, $file.FullName).Replace('\', '/')
    }
}
function Test-Bundle($dir) {
    $index = Get-Content -Raw -LiteralPath (Join-Path $dir 'bundle.json') | ConvertFrom-Json
    if ($index.format -ne 1 -or (Compare-Object @($sources.Keys) @($index.files.path))) {
        throw 'Host bundle does not describe the release file list.'
    }
    if (Compare-Object (@('bundle.json') + @($index.files.path)) @(Get-BundleFiles $dir)) {
        throw 'Host bundle file list differs from its manifest.'
    }
    foreach ($entry in $index.files) {
        $actual = Get-Sha256 (Join-Path $dir $entry.path)
        # bundle.json travels with the files, so compare with the sources as well.
        if ($actual -ne $entry.sha256 -or $actual -ne (Get-Sha256 $sources[$entry.path])) {
            throw "Release hash mismatch: $($entry.path)"
        }
    }
    # Binaries that are not in git are pinned by the release list.
    foreach ($pin in $release.'external-sha256'.PSObject.Properties) {
        if ((Get-Sha256 (Join-Path $dir ('workspace/' + $pin.Name))) -ne $pin.Value) { throw "Release hash mismatch: $($pin.Name)" }
    }
    foreach ($script in Get-ChildItem -File -Recurse -LiteralPath $dir -Filter '*.ps1') {
        $errors = $null; $tokens = $null
        $null = [Management.Automation.Language.Parser]::ParseFile($script.FullName, [ref]$tokens, [ref]$errors)
        if ($errors.Count) { throw "PowerShell syntax error in $($script.FullName): $($errors[0])" }
    }
    [pscustomobject]@{stage=$dir; verified=$index.files.Count; mode='offline-host-stage'}
}
if ($VerifyOnly) { Test-Bundle $destinationPath; return }
if (Test-Path -LiteralPath $destinationPath) { throw 'Choose a new destination.' }
$parent = Split-Path -Parent $destinationPath
if (!(Test-Path -LiteralPath $parent -PathType Container)) { throw 'Create the parent directory first.' }
# All writes happen in a new sibling; the requested name is published only after validation.
$stage = Join-Path $parent ('.host-stage-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $stage
foreach ($path in $sources.Keys) {
    $target = Join-Path $stage $path
    $null = [IO.Directory]::CreateDirectory((Split-Path -Parent $target))
    Copy-Item -LiteralPath $sources[$path] -Destination $target
}
$files = foreach ($path in Get-BundleFiles $stage) { [ordered]@{path=$path; sha256=(Get-Sha256 (Join-Path $stage $path))} }
@{format=1; files=@($files)} | ConvertTo-Json -Depth 4 | Set-Content -Encoding utf8 -LiteralPath (Join-Path $stage 'bundle.json')
$null = Test-Bundle $stage
[IO.Directory]::Move($stage, $destinationPath)
Test-Bundle $destinationPath
