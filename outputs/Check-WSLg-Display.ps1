param([switch]$WarnIfDegraded)
$env:WSL_UTF8='1'
$probe=@'
import json,pathlib,re,time
p=pathlib.Path('/mnt/wslg/weston.log')
lines=p.read_text(errors='replace').splitlines()
values=[]
for line in lines:
    if re.search(r'\] weston [0-9]',line):values=[]
    if (m:=re.search(r'RDP backend: use_gfxredir = ([01])\b',line)):values.append(int(m.group(1)))
boot_epoch=time.time()-float(pathlib.Path('/proc/uptime').read_text().split()[0])
if p.stat().st_mtime < boot_epoch-5:values=[]
print(json.dumps({'state':'shared' if values and values[-1]==1 else 'copy' if values else 'unknown','boot_id':pathlib.Path('/proc/sys/kernel/random/boot_id').read_text().strip(),'read_only':True}))
'@
try {
    for($attempt=0;$attempt -lt 3;$attempt++){
        $response=@(& wsl.exe -d Claude-WSL -u root --exec /usr/bin/python3 -c $probe 2>$null)
        if($LASTEXITCODE -ne 0){throw 'Display status could not be read.'}
        $status=$response | Where-Object {$_.Trim().StartsWith('{')} | ConvertFrom-Json
        if(-not $status -or $status.state -notin @('shared','copy','unknown')){throw 'Unexpected display status.'}
        if($status.state -ne 'unknown' -or $attempt -eq 2){break}
        Start-Sleep -Milliseconds 250
    }
    Write-Output ($status | ConvertTo-Json -Compress)
    if($WarnIfDegraded -and $status.state -eq 'copy'){
        Write-Warning 'WSLg is in COPY MODE. The desktop can open but may be slow. No automatic restart was performed.'
        Add-Type -AssemblyName System.Windows.Forms
        [void][Windows.Forms.MessageBox]::Show(
            "本次 WSLg 启动已退回 COPY MODE，完整桌面可能明显卡顿。`r`n`r`n点确定后仍会打开桌面。恢复显示服务会关闭所有 WSL 图形应用，请先保存工作。`r`n本检查不会自动重启、关闭应用或修改配置。",
            'Claude-WSL 显示通道已退化', [Windows.Forms.MessageBoxButtons]::OK, [Windows.Forms.MessageBoxIcon]::Warning)
    }
} catch {
    Write-Warning ('WSLg display health check could not complete: '+$_.Exception.Message)
    Write-Output '{"state":"unknown","read_only":true}'
}
