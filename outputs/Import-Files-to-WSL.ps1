param([string[]]$SourcePath)
$ErrorActionPreference = 'Stop'
$env:WSL_UTF8 = '1'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)

# Transfer only the files selected by the user through WSL stdin. No drive
# mounts, network shares, public requests, root privileges, or file execution.
$taskPython = @'
import os, sys, uuid
from pathlib import Path

batch, name, expected = sys.argv[1], sys.argv[2], int(sys.argv[3])
if not batch or any(c not in '0123456789abcdef-' for c in batch):
    raise ValueError('Invalid import batch')
if not name or name in ('.', '..') or '/' in name or '\\' in name:
    raise ValueError('Invalid file name')
root = Path('/home/claude/Downloads/Imports')
root.mkdir(mode=0o700, parents=True, exist_ok=True)
if root.resolve() != root:
    raise ValueError('Import directory must not be a symbolic link')
folder = root / batch
folder.mkdir(mode=0o700, exist_ok=True)
if folder.resolve() != folder:
    raise ValueError('Import batch must not be a symbolic link')
temporary = folder / ('.import-' + uuid.uuid4().hex + '.partial')
target = folder / name
if target.exists() or target.is_symlink():
    target = folder / (Path(name).stem + '-' + uuid.uuid4().hex[:8] + Path(name).suffix)
try:
    count = 0
    with os.fdopen(os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), 'wb') as output:
        while True:
            data = sys.stdin.buffer.read(1024 * 1024)
            if not data:
                break
            output.write(data)
            count += len(data)
    if count != expected:
        raise ValueError('Transfer interrupted: file size mismatch')
    # Atomic publication without overwriting an existing file.
    os.link(temporary, target)
    temporary.unlink()
    print(str(target))
except BaseException:
    temporary.unlink(missing_ok=True)
    raise
'@

try {
    if (!$SourcePath -or !$SourcePath.Count) {
        Add-Type -AssemblyName System.Windows.Forms
        $taskDialog = [Windows.Forms.OpenFileDialog]::new()
        try {
            $taskDialog.Title = '选择要复制到 Claude-WSL 的文件（可多选）'
            $taskDialog.Multiselect = $true
            $taskDialog.CheckFileExists = $true
            $taskDialog.Filter = '所有文件 (*.*)|*.*'
            if ($taskDialog.ShowDialog() -ne [Windows.Forms.DialogResult]::OK) { exit 0 }
            $SourcePath = @($taskDialog.FileNames)
        } finally { $taskDialog.Dispose() }
    }
    $taskBatch = [DateTime]::Now.ToString('yyyyMMdd-HHmmss') + '-' + [Guid]::NewGuid().ToString('N').Substring(0,8)
    foreach ($taskSource in $SourcePath) {
        $taskItem = Get-Item -LiteralPath $taskSource
        if ($taskItem.PSIsContainer) { throw '文件夹请使用 Import-Folder-to-WSL.cmd 导入。' }
        if ($taskItem.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw '请选择普通文件，不要选择链接或云占位文件。'
        }
        $taskStream = [IO.File]::OpenRead($taskItem.FullName)
        $taskProcess = $null
        try {
            $taskInfo = [Diagnostics.ProcessStartInfo]::new((Join-Path $env:SystemRoot 'System32/wsl.exe'))
            $taskInfo.UseShellExecute = $false
            $taskInfo.RedirectStandardInput = $true
            $taskInfo.RedirectStandardOutput = $true
            $taskInfo.RedirectStandardError = $true
            $taskInfo.StandardOutputEncoding = [Text.UTF8Encoding]::new($false)
            $taskInfo.StandardErrorEncoding = [Text.UTF8Encoding]::new($false)
            foreach ($taskArg in @('-d','Claude-WSL','-u','claude','--exec','/usr/bin/python3','-I','-c',$taskPython,$taskBatch,$taskItem.Name,[string]$taskStream.Length)) {
                $taskInfo.ArgumentList.Add($taskArg)
            }
            $taskProcess = [Diagnostics.Process]::Start($taskInfo)
            $taskOutput = $taskProcess.StandardOutput.ReadToEndAsync()
            $taskError = $taskProcess.StandardError.ReadToEndAsync()
            try { $taskStream.CopyTo($taskProcess.StandardInput.BaseStream) }
            finally { $taskProcess.StandardInput.Close() }
            $taskProcess.WaitForExit()
            if ($taskProcess.ExitCode -ne 0) { throw ('WSL 导入失败：' + $taskError.Result) }
            Write-Host ('已导入：' + $taskOutput.Result.Trim())
        } finally {
            $taskStream.Dispose()
            if ($taskProcess) { $taskProcess.Dispose() }
        }
    }
    Write-Host ''
    Write-Host '完成。在 Claude-WSL.cmd files 打开的 Downloads 中，进入 Imports 文件夹。'
    Write-Host '然后可在 WSL 内的 Claude 聊天附件或 Code 文件选择器中选择这些文件。'
} catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    exit 1
}

