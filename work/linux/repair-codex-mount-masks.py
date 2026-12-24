#!/usr/bin/python3
"""Migrate only existing private, empty WSLg masks; never expose their backing mount."""
import json, os, subprocess, sys
from pathlib import Path
TARGET='/mnt/wslg/distro'
if os.geteuid()!=0:
    raise SystemExit('Root is required for mount maintenance.')
if '--inside' in sys.argv:
    rows=[line.split() for line in Path('/proc/self/mountinfo').read_text().splitlines() if line.split()[4]==TARGET]
    row=rows[-1]
    sep=row.index('-')
    options=set(row[5].split(',')) | set(row[sep+3].split(','))
    if row[sep+1]!='tmpfs' or not {'mode=000','nosuid','nodev','noexec'}<=options or any(v.startswith(('shared:','master:')) for v in row[6:sep]):
        raise SystemExit('Refusing to modify anything except the expected private mask.')
    if set(p.name for p in Path(TARGET).iterdir()) - {"tmp"}:
        raise SystemExit('Expected an empty mask.')
    try:
        subprocess.run(['mount','-o','remount,rw,mode=0555,nosuid,nodev,noexec',TARGET],check=True)
        os.chmod(TARGET,0o555)
        subprocess.run(['install','-d','-m','0555',TARGET+'/tmp',TARGET+'/tmp/codex-daemon-1000'],check=True)
        subprocess.run(['mount','-o','remount,ro,nosuid,nodev,noexec',TARGET],check=True)
        if (Path(TARGET).stat().st_mode & 0o777)!=0o555:
            raise RuntimeError('Mask mode was not updated.')
    except BaseException:
        subprocess.run(['mount','-o','remount,rw,nosuid,nodev,noexec',TARGET],check=True)
        os.chmod(TARGET,0)
        subprocess.run(['mount','-o','remount,ro,nosuid,nodev,noexec',TARGET],check=True)
        raise
    print('readonly-empty-mask-ready')
    raise SystemExit(0)
expected=Path('/run/claude-workspace/netns-id').read_text().strip()
user_ns=os.readlink('/proc/self/ns/user')
seen=set()
results=[]
for p in Path('/proc').iterdir():
    if not p.name.isdigit(): continue
    try:
        if os.readlink(p/'ns/net')!=expected or os.readlink(p/'ns/user')!=user_ns: continue
        namespace=os.readlink(p/'ns/mnt')
        if namespace in seen: continue
        seen.add(namespace)
        rows=[x for x in (p/'mountinfo').read_text().splitlines() if x.split()[4]==TARGET]
        if not rows or ' - tmpfs ' not in rows[-1] or 'mode=000' not in rows[-1]: continue
    except (OSError, ValueError, IndexError):
        continue
    result=subprocess.run(['nsenter','-t',p.name,'-m','--',sys.executable,__file__,'--inside'],capture_output=True,text=True,timeout=20)
    results.append({'pid':int(p.name),'namespace':namespace,'success':result.returncode==0,'message':(result.stdout+result.stderr).strip()})
    if result.returncode: break
print(json.dumps(results,indent=2))
raise SystemExit(0 if all(r['success'] for r in results) else 1)