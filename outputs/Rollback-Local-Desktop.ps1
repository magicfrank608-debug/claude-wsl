param([switch]$CheckOnly)
$ErrorActionPreference='Stop'
$env:WSL_UTF8='1'
$manifestPath=Join-Path $PSScriptRoot 'local-desktop-deployment.json'
$manifest=Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
foreach($file in $manifest.windows_backups){
    if((Get-FileHash -LiteralPath $file.backup -Algorithm SHA256).Hash -ne $file.sha256){throw 'A Windows backup no longer matches its recorded hash.'}
}
foreach($file in $manifest.windows_installed){
    if((Get-FileHash -LiteralPath $file.path -Algorithm SHA256).Hash -ne $file.sha256){throw 'A deployed Windows source changed after installation; inspect before rollback.'}
}
$backup=$manifest.linux_backup_directory
if($backup -notmatch '^/var/backups/claude-local-desktop/\d{8}T\d{6}Z$'){throw 'Unexpected Linux backup location'}
$verify=@'
import pathlib,json,hashlib
base=pathlib.Path('BACKUP')
for r in json.loads((base/'manifest.json').read_text()):
 p=pathlib.Path(r['backup']);assert p.parent==base and hashlib.sha256(p.read_bytes()).hexdigest()==r['sha256']
for r in json.loads((base/'installed.json').read_text()):
 assert hashlib.sha256(pathlib.Path(r['path']).read_bytes()).hexdigest()==r['sha256']
print('Linux backups and installed source hashes verified.')
'@
$verify=$verify.Replace('BACKUP',$backup)
$verify | & wsl.exe -d Claude-WSL -u root --exec python3 -
if($LASTEXITCODE -ne 0){throw 'Linux source verification failed; nothing was replaced.'}
if($CheckOnly){
    [pscustomobject]@{windows_backups_valid=$true;linux_backups_valid=$true;installed_sources_unchanged=$true;linux_backup_directory=$manifest.linux_backup_directory;check_only=$true} | ConvertTo-Json
    exit 0
}
& "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -STA -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'Start-Local-Desktop.ps1') -Action Stop
if($LASTEXITCODE -ne 0){throw 'The local desktop could not be stopped; rollback did not replace files.'}
$backup=$manifest.linux_backup_directory
if($backup -notmatch '^/var/backups/claude-local-desktop/\d{8}T\d{6}Z$'){throw 'Unexpected Linux backup location'}
$restore=@'
import pathlib,hashlib,json,shutil,os
base=pathlib.Path('BACKUP')
records=json.loads((base/'manifest.json').read_text())
allowed={'/usr/local/bin/claude-remote-session','/usr/local/sbin/claude-remote-control','/usr/local/bin/cursor-desktop-isolated','/usr/local/sbin/claude-egress-guard','/usr/local/bin/claude-desktop','/usr/local/bin/codex-desktop-isolated','/usr/local/bin/claude-trial-app'}
installed=json.loads((base/'installed.json').read_text())
for r in installed:
 assert r['path'] in allowed | {'/usr/local/libexec/claude-local-desktop.py'}
 assert hashlib.sha256(pathlib.Path(r['path']).read_bytes()).hexdigest()==r['sha256'],'Installed source changed since deployment; inspect before rollback'
for r in records:
 p=pathlib.Path(r['backup']);assert r['path'] in allowed
 assert p.parent==base and hashlib.sha256(p.read_bytes()).hexdigest()==r['sha256'],'Backup verification failed'
for r in records:
 target=pathlib.Path(r['path']);tmp=target.with_name(target.name+'.restore-local-desktop')
 shutil.copy2(r['backup'],tmp);os.chown(tmp,0,0);os.replace(tmp,target)
module=pathlib.Path('/usr/local/libexec/claude-local-desktop.py')
if module.is_file() and not module.is_symlink():module.rename(base/'disabled-local-module.py')
print('Original Linux launchers restored; local desktop module archived.')
'@
$restore=$restore.Replace('BACKUP',$backup)
$restore | & wsl.exe -d Claude-WSL -u root --exec python3 -
if($LASTEXITCODE -ne 0){throw 'Linux rollback failed; Windows files were not replaced.'}
foreach($file in $manifest.windows_backups){Copy-Item -LiteralPath $file.backup -Destination $file.path -Force}
'rolled back' | Set-Content -LiteralPath (Join-Path $PSScriptRoot 'local-desktop.disabled') -Encoding ascii
'Local desktop disabled. Original Xephyr and legacy remote launchers retained.'
