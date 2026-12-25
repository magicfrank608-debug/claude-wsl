# Copy files or one folder into ~/Downloads/Imports of the workspace through WSL stdin.
# Uses no drive mount, network share or root privileges, and runs nothing that it copies.
param([string[]]$Path, [switch]$Folder)
$ErrorActionPreference = 'Stop'
$env:WSL_UTF8 = '1'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
. (Join-Path $PSScriptRoot 'Native-Process.ps1')

# Stream: "D <base64 path>", "F <size> <base64 path>" followed by the bytes, then "E".
# Windows tar.exe is not used because it cannot represent names outside the system code page.
$receiver = @'
import base64, os, shutil, sys
from pathlib import Path
batch = sys.argv[1]
if not batch or any(c not in '0123456789abcdef-' for c in batch):
    raise SystemExit('Invalid batch')
root = Path('/home/claude/Downloads/Imports')
root.mkdir(mode=0o700, parents=True, exist_ok=True)
if root.resolve() != root:
    raise SystemExit('The import directory must not be a symbolic link')
staging = root / ('.' + batch + '.partial')
staging.mkdir(mode=0o700)
stream = sys.stdin.buffer
def target(encoded):
    parts = base64.b64decode(encoded, validate=True).decode('utf-8').split('/')
    if any(p in ('', '.', '..') or chr(0) in p or chr(92) in p for p in parts):
        raise ValueError('Unsafe path')
    path = staging.joinpath(*parts)
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    return path
try:
    while True:
        kind, *fields = stream.readline().decode('ascii').split()
        if kind == 'E':
            break
        if kind == 'D':
            target(fields[0]).mkdir(mode=0o700, exist_ok=True)
            continue
        remaining = int(fields[0])
        with os.fdopen(os.open(target(fields[1]), os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), 'wb') as output:
            while remaining:
                data = stream.read(min(remaining, 1 << 20))
                if not data:
                    raise ValueError('Transfer interrupted')
                output.write(data)
                remaining -= len(data)
    os.rename(staging, root / batch)
except BaseException:
    shutil.rmtree(staging, ignore_errors=True)
    raise
print(root / batch)
'@

function Select-Source {
    Add-Type -AssemblyName System.Windows.Forms
    if ($Folder) {
        $dialog = New-Object Windows.Forms.FolderBrowserDialog
        $dialog.Description = '选择要复制到 Claude-WSL 的文件夹（包含子目录）'
        $dialog.ShowNewFolderButton = $false
    } else {
        $dialog = New-Object Windows.Forms.OpenFileDialog
        $dialog.Title = '选择要复制到 Claude-WSL 的文件（可多选）'
        $dialog.Filter = '所有文件 (*.*)|*.*'
        $dialog.Multiselect = $true
    }
    try {
        if ($dialog.ShowDialog() -ne [Windows.Forms.DialogResult]::OK) { exit 0 }
        if ($Folder) { $dialog.SelectedPath } else { $dialog.FileNames }
    } finally { $dialog.Dispose() }
}
function Send-Line($Stream, [string]$Text) {
    $bytes = [Text.Encoding]::ASCII.GetBytes($Text + "`n")
    $Stream.Write($bytes, 0, $bytes.Length)
}
function Send-Item($Stream, $Item, [string]$Base) {
    $relative = $Item.FullName.Substring($Base.Length).TrimStart('\', '/').Replace('\', '/')
    $name = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($relative))
    if ($Item.PSIsContainer) { Send-Line $Stream "D $name"; return }
    $source = [IO.File]::Open($Item.FullName, 'Open', 'Read', 'ReadWrite')
    try {
        # The size is fixed now, so a file that is still being written cannot corrupt the stream.
        $remaining = $source.Length
        Send-Line $Stream "F $remaining $name"
        while ($remaining -gt 0) {
            $count = $source.Read($buffer, 0, [Math]::Min($remaining, $buffer.Length))
            if ($count -eq 0) { throw "复制过程中文件变小了：$($Item.FullName)" }
            $Stream.Write($buffer, 0, $count)
            $remaining -= $count
        }
    } finally { $source.Dispose() }
}

$process = $null
try {
    if (!$Path) { $Path = @(Select-Source) }
    $items = @(foreach ($entry in $Path) {
        $item = Get-Item -LiteralPath $entry -Force
        if ($item.PSIsContainer -ne $Folder.IsPresent) { throw "文件请用 import-files，文件夹请用 import-folder：$entry" }
        if ($Folder -and !$item.Parent) { throw '请选择普通文件夹，不要选择整个磁盘。' }
        $item
        if ($Folder) { Get-ChildItem -LiteralPath $item.FullName -Recurse -Force }
    })
    $link = $items | Where-Object { $_.Attributes -band [IO.FileAttributes]::ReparsePoint } | Select-Object -First 1
    if ($link) { throw "不能导入链接或云端占位文件，请先下载或换成普通文件：$($link.FullName)" }

    Write-Host '正在复制……'
    $batch = [DateTime]::Now.ToString('yyyyMMdd-HHmmss') + '-' + [Guid]::NewGuid().ToString('N').Substring(0, 8)
    $process = Start-NativeProcess (Join-Path $env:SystemRoot 'System32/wsl.exe') -RedirectInput @(
        '-d', 'Claude-WSL', '-u', 'claude', '--exec', '/usr/bin/python3', '-I', '-c', $receiver, $batch)
    $output = $process.StandardOutput.ReadToEndAsync()
    $errors = $process.StandardError.ReadToEndAsync()
    $stream = $process.StandardInput.BaseStream
    $buffer = New-Object byte[] 1048576
    try {
        $base = if ($Folder) { $items[0].Parent.FullName } else { $null }
        foreach ($item in $items) { Send-Item $stream $item $(if ($Folder) { $base } else { $item.DirectoryName }) }
        Send-Line $stream 'E'
    } catch [IO.IOException] {
        # The receiver explains a broken pipe better than this side can.
        if (!$process.WaitForExit(2000)) { throw }
    } finally { try { $stream.Dispose() } catch [IO.IOException] { } }
    $process.WaitForExit()
    if ($process.ExitCode -ne 0) { throw ('导入失败，没有留下不完整的文件：' + $errors.Result) }
    Write-Host ('已导入到 ' + $output.Result.Trim())
    Write-Host '在 Claude Code 中可以直接使用这个路径。'
} catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    exit 1
} finally { if ($process) { $process.Dispose() } }
