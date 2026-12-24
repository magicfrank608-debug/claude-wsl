param([string]$FolderPath)
$ErrorActionPreference = 'Stop'
$env:WSL_UTF8 = '1'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)

# A local tar stream carries only the selected directory. No shared drive,
# root privileges, public network, or execution of imported content is used.
$taskPython = @'
import os, shutil, sys, tarfile
from pathlib import Path, PurePosixPath

batch, name = sys.argv[1:3]
if not batch or any(c not in '0123456789abcdef-' for c in batch):
    raise ValueError('Invalid batch')
if not name or name in ('.', '..') or '/' in name or chr(92) in name:
    raise ValueError('Invalid directory name')
root = Path('/home/claude/Downloads/Imports')
root.mkdir(mode=0o700, parents=True, exist_ok=True)
if root.resolve() != root:
    raise ValueError('Import directory must not be a symbolic link')
folder = root / batch
folder.mkdir(mode=0o700)
if folder.resolve() != folder:
    raise ValueError('Import batch must not be a symbolic link')
temporary = folder / ('.' + batch + '.partial')
temporary.mkdir(mode=0o700)

def relative(value):
    path = PurePosixPath(value)
    if path.is_absolute() or '..' in path.parts or chr(92) in value:
        raise ValueError('Unsafe archive path')
    return path

try:
    with tarfile.open(fileobj=sys.stdin.buffer, mode='r|') as archive:
        for member in archive:
            path = relative(member.name)
            if str(path) == '.':
                if not member.isdir():
                    raise ValueError('Invalid archive root')
                continue
            destination = temporary.joinpath(*path.parts)
            destination.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
            if member.isdir():
                destination.mkdir(mode=0o700, exist_ok=True)
            elif member.isfile():
                source = archive.extractfile(member)
                if source is None:
                    raise ValueError('Missing file data')
                with source, os.fdopen(os.open(destination, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), 'wb') as output:
                    shutil.copyfileobj(source, output, 1024 * 1024)
            elif member.islnk():
                # Preserve contents, rather than retaining a filesystem link.
                original = temporary.joinpath(*relative(member.linkname).parts)
                if not original.is_file() or original.is_symlink():
                    raise ValueError('Invalid hard link')
                with original.open('rb') as source, os.fdopen(os.open(destination, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), 'wb') as output:
                    shutil.copyfileobj(source, output, 1024 * 1024)
            else:
                raise ValueError('Symbolic links and special files are not imported')
    # Consume all tar padding before closing stdin. The sender checks tar's exit
    # status before committing, since a failed tar can still emit a valid archive.
    while sys.stdin.buffer.read(1024 * 1024):
        pass
except BaseException:
    print('Incomplete import retained at ' + str(temporary), file=sys.stderr)
    raise
'@

$taskCommit = @'
import os, sys
from pathlib import Path
batch, name = sys.argv[1:3]
if not batch or any(c not in '0123456789abcdef-' for c in batch):
    raise ValueError('Invalid batch')
if not name or name in ('.', '..') or '/' in name or chr(92) in name:
    raise ValueError('Invalid directory name')
folder = Path('/home/claude/Downloads/Imports') / batch
partial = folder / ('.' + batch + '.partial')
target = folder / name
if partial.resolve(strict=True) != partial or not partial.is_dir():
    raise ValueError('Invalid import staging directory')
if target != partial:
    if target.exists() or target.is_symlink():
        raise FileExistsError(target)
    os.rename(partial, target)
print(target)
'@

$taskTar = $null
$taskReceiver = $null
try {
    if (!$FolderPath) {
        Add-Type -AssemblyName System.Windows.Forms
        $taskDialog = [Windows.Forms.FolderBrowserDialog]::new()
        try {
            $taskDialog.Description = '选择要复制到 Claude-WSL 的文件夹（包含子目录）'
            $taskDialog.UseDescriptionForTitle = $true
            $taskDialog.ShowNewFolderButton = $false
            if ($taskDialog.ShowDialog() -ne [Windows.Forms.DialogResult]::OK) { exit 0 }
            $FolderPath = $taskDialog.SelectedPath
        } finally { $taskDialog.Dispose() }
    }
    $taskFolder = Get-Item -LiteralPath $FolderPath -Force
    if (!$taskFolder.PSIsContainer -or !$taskFolder.Parent) { throw '请选择一个普通文件夹，不要选择整个磁盘。' }
    if ($taskFolder.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw '请选择实际文件夹，不要选择链接或联接点。' }
    $taskLink = Get-ChildItem -LiteralPath $taskFolder.FullName -Recurse -Force -Attributes ReparsePoint | Select-Object -First 1
    if ($taskLink) { throw '文件夹中含有链接、联接点或云占位文件。请先准备一份完整的普通文件副本再导入。' }
    $taskTarExe = Join-Path $env:SystemRoot 'System32/tar.exe'
    $taskWsl = Join-Path $env:SystemRoot 'System32/wsl.exe'
    $taskBatch = [DateTime]::Now.ToString('yyyyMMdd-HHmmss') + '-' + [Guid]::NewGuid().ToString('N').Substring(0,8)
    if ($taskFolder.Name -eq ('.' + $taskBatch + '.partial')) { throw 'Reserved temporary name.' }
    $taskReceiveInfo = [Diagnostics.ProcessStartInfo]::new($taskWsl)
    $taskReceiveInfo.UseShellExecute = $false
    $taskReceiveInfo.RedirectStandardInput = $true
    $taskReceiveInfo.RedirectStandardError = $true
    $taskReceiveInfo.StandardErrorEncoding = [Text.UTF8Encoding]::new($false)
    foreach ($taskArg in @('-d','Claude-WSL','-u','claude','--exec','/usr/bin/python3','-I','-c',$taskPython,$taskBatch,$taskFolder.Name)) {
        $taskReceiveInfo.ArgumentList.Add($taskArg)
    }
    $taskReceiver = [Diagnostics.Process]::Start($taskReceiveInfo)
    $taskReceiveError = $taskReceiver.StandardError.ReadToEndAsync()
    $taskTarInfo = [Diagnostics.ProcessStartInfo]::new($taskTarExe)
    $taskTarInfo.UseShellExecute = $false
    $taskTarInfo.RedirectStandardOutput = $true
    $taskTarInfo.RedirectStandardError = $true
    foreach ($taskArg in @('-cf','-','-C',$taskFolder.FullName,'.')) { $taskTarInfo.ArgumentList.Add($taskArg) }
    Write-Host '正在复制文件夹和子目录，请等待完成……'
    $taskTar = [Diagnostics.Process]::Start($taskTarInfo)
    $taskTarError = $taskTar.StandardError.ReadToEndAsync()
    try { $taskTar.StandardOutput.BaseStream.CopyTo($taskReceiver.StandardInput.BaseStream) }
    finally { $taskReceiver.StandardInput.Close() }
    $taskTar.WaitForExit()
    $taskReceiver.WaitForExit()
    if ($taskTar.ExitCode -ne 0) { throw ('读取源文件夹未完整完成：' + $taskTarError.Result + '  请检查后重新导入；Windows 原文件保留。') }
    if ($taskReceiver.ExitCode -ne 0) { throw ('WSL 文件夹导入失败：' + $taskReceiveError.Result) }
    $imported = & $taskWsl -d Claude-WSL -u claude --exec /usr/bin/python3 -I -c $taskCommit $taskBatch $taskFolder.Name
    if ($LASTEXITCODE -ne 0) { throw "提交导入失败，请检查 Imports/$taskBatch 下的临时目录。" }
    Write-Host ('已导入：' + $imported)
    Write-Host '在 Claude-WSL.cmd files 打开的 Downloads 中，进入 Imports，即可找到本次文件夹副本。'
} catch {
    if ($taskReceiver) { try { $taskReceiver.StandardInput.Close() } catch {} }
    if ($taskTar -and !$taskTar.HasExited) { $taskTar.Kill() }
    Write-Host $_.Exception.Message -ForegroundColor Red
    exit 1
} finally {
    if ($taskTar) { $taskTar.Dispose() }
    if ($taskReceiver) { $taskReceiver.Dispose() }
}

