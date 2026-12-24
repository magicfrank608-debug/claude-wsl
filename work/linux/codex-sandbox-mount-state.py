#!/usr/bin/python3
import os,json
from pathlib import Path
lines=Path('/proc/self/mountinfo').read_text().splitlines()
fields=dict(x.split(':',1) for x in Path('/proc/self/status').read_text().splitlines() if ':' in x)
try:
 daemon_mask='empty' if not os.listdir('/mnt/wslg/distro/tmp/codex-daemon-1000') else 'unexpected-data'
except PermissionError:
 daemon_mask='access-denied'
print(json.dumps({
 'root_readonly':'ro' in next(x.split()[5] for x in lines if x.split()[4]=='/').split(','),
 'distro_mask_entries':os.listdir('/mnt/wslg/distro'),
 'codex_alias_mask':daemon_mask,
 'windows_c_users_visible':os.path.exists('/mnt/c/Users'),
 'windows_d_mounted':any(x.split()[4]=='/mnt/d' or x.split()[4].startswith('/mnt/d/') for x in lines),
 'windows_d_directory_empty':not os.listdir('/mnt/d'),
 'NoNewPrivs':fields['NoNewPrivs'].strip(),
 'Seccomp':fields['Seccomp'].strip()
}))