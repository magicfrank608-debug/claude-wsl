"""Change the pinned public egress IPv4 of a deployed guest. Runs as root, from stdin.

The gate is closed first and stays closed: the launcher reopens it only after both
probes report the new address.
"""
import fcntl
import ipaddress
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import tempfile
import time

ROOT = Path(os.environ.get('PANEL_TEST_ROOT', '/'))
GUARD = ROOT / 'usr/local/sbin/claude-egress-guard'
TARGETS = (GUARD, ROOT / 'usr/local/sbin/claude-verify-desktop',
           ROOT / 'usr/local/libexec/android-bridge-server.py')
PIN = ROOT / 'etc/claude-workspace/expected-egress-ip'
STATE = ROOT / 'run/claude-egress-guard'
ASSIGNMENT = re.compile(rb"(?m)^(EXPECTED\s*=\s*)'([^'\n]*)'")


def replace(path, data, mode):
    fd, temp = tempfile.mkstemp(prefix='.panel-', dir=path.parent)
    try:
        with os.fdopen(fd, 'wb') as f:
            f.write(data)
            os.fchown(f.fileno(), os.geteuid(), os.getegid())
            os.fchmod(f.fileno(), mode)
        os.replace(temp, path)
    finally:
        Path(temp).unlink(missing_ok=True)


def stop(pidfile, needle):
    """Stop a process that still has the previous address in memory."""
    try:
        pid = int(pidfile.read_text())
        if needle not in Path(f'/proc/{pid}/cmdline').read_bytes():
            return False
        os.kill(pid, signal.SIGTERM)
    except (OSError, ValueError):
        return False
    for _ in range(50):
        try:
            if Path(f'/proc/{pid}/stat').read_text().rsplit(')', 1)[1].split()[0] == 'Z':
                return True
        except OSError:
            return True
        time.sleep(0.1)
    raise SystemExit('A process using the previous address did not stop.')


ip = ipaddress.IPv4Address(sys.argv[1])
if not ip.is_global or ip.is_multicast:
    raise SystemExit('The pinned address must be a public unicast IPv4.')
if not GUARD.is_file():
    raise SystemExit('The egress guard is not deployed in this distribution.')

# Prepare every replacement before changing anything.
changes = []
for path in TARGETS:
    if not path.exists():
        continue
    if path.is_symlink():
        raise SystemExit(f'Unexpected symlink: {path}')
    data, count = ASSIGNMENT.subn(rb"\g<1>'" + str(ip).encode() + b"'", path.read_bytes())
    if count != 1:
        raise SystemExit(f'Could not identify the pinned address in {path}')
    changes.append((path, data, path.stat().st_mode & 0o777))

if all(path.read_bytes() == data for path, data, _ in changes) and PIN.is_file() and PIN.read_text().strip() == str(ip):
    print('unchanged')
    raise SystemExit(0)

# A distribution that is still booting may not have its firewall table yet.
for attempt in range(10):
    closed = subprocess.run([str(GUARD), 'close', 'egress_ip_change'], capture_output=True, text=True)
    if closed.returncode == 0:
        break
    time.sleep(1)
else:
    raise SystemExit('Could not close the egress gate: ' + closed.stderr[-300:])
with (STATE / 'control.lock').open('a') as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    stop(STATE / 'monitor.pid', b'claude-egress-guard\x00monitor')
    for change in changes:
        replace(*change)
    replace(PIN, f'{ip}\n'.encode(), 0o600)
    if stop(ROOT / 'run/claude-workspace/android-ingress.pid', b'android-bridge-server.py'):
        print('android-bridge-stopped')
