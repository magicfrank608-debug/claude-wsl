#!/usr/bin/python3
import contextlib
import io
import json
import os
from pathlib import Path
import runpy
import signal
import socket
import struct
import subprocess
import sys
import threading
import time

GUARD = '/usr/local/sbin/claude-egress-guard'
STATE = Path('/run/claude-egress-guard')

def run(args, **kwargs):
    return subprocess.run(args, capture_output=True, text=True, timeout=20, **kwargs)

def status():
    return json.loads((STATE / 'status.json').read_text())

def snapshot():
    expected_ns = Path('/run/claude-workspace/netns-id').read_text().strip()
    processes = []
    for path in Path('/proc').iterdir():
        if not path.name.isdigit():
            continue
        try:
            exe = os.readlink(path / 'exe')
            comm = (path / 'comm').read_text().strip()
            wanted = '/usr/lib/claude-desktop/' in exe or comm in (
                'gnome-keyring-d', 'xdg-desktop-por', 'fcitx5', 'dbus-daemon',
                'gcr-prompter', 'gcr4-prompter')
            if not wanted:
                continue
            fields = dict(line.split(':', 1) for line in (path / 'status').read_text().splitlines() if ':' in line)
            args = (path / 'cmdline').read_bytes().split(b'\0')
            namespace = os.readlink(path / 'ns/net')
            user_namespace = os.readlink(path / 'ns/user')
            child_user_namespace = user_namespace != os.readlink('/proc/self/ns/user')
            root_stat = (path / 'root').stat()
            host_root_stat = Path('/').stat()
            chrooted = (root_stat.st_dev, root_stat.st_ino) != (host_root_stat.st_dev, host_root_stat.st_ino)
            shares_absent = all(not (path / 'root' / relative).exists() for relative in
                                ('mnt/wsl', 'mnt/wslg/distro', 'mnt/c', 'mnt/d'))
            mountinfo = (path / 'mountinfo').read_text()
            links = routes = None
            restricted_child = False
            if namespace != expected_ns:
                output = run(['nsenter', '-t', path.name, '-n', 'ip', '-j', 'link'])
                route = run(['nsenter', '-t', path.name, '-n', 'ip', '-j', 'route'])
                if output.returncode == route.returncode == 0:
                    links, routes = json.loads(output.stdout), json.loads(route.stdout)
                    restricted_child = all(link['ifname'] == 'lo' for link in links) and not routes
            processes.append({
                'pid': int(path.name), 'name': comm, 'uid': int(fields['Uid'].split()[0]),
                'network_namespace': namespace, 'network_restricted': namespace == expected_ns or restricted_child,
                'child_user_namespace': child_user_namespace,
                'user_namespace': user_namespace,
                'sandbox_chroot_hides_shares': chrooted and shares_absent,
                'effective_caps': fields['CapEff'].strip(), 'no_new_privileges': fields['NoNewPrivs'].strip() == '1',
                'seccomp': fields.get('Seccomp', '').strip(),
                'no_sandbox_flag': b'--no-sandbox' in args,
                'wsl_share_masked': any(' /mnt/wsl ' in line and ' - tmpfs ' in line and 'mode=000' in line for line in mountinfo.splitlines()),
                'distro_alias_masked': any(' /mnt/wslg/distro ' in line and ' - tmpfs ' in line for line in mountinfo.splitlines()),
            })
        except (OSError, ValueError):
            continue
    app = [p for p in processes if p['name'] == 'claude-desktop']
    checks = {
        'desktop_running': bool(app),
        'ordinary_users': all(p['uid'] == 1000 for p in processes),
        'network_restricted': all(p['network_restricted'] for p in processes),
        'no_host_effective_capabilities': all(int(p['effective_caps'], 16) == 0 or p['child_user_namespace'] for p in processes),
        'no_new_privileges': all(p['no_new_privileges'] for p in processes),
        'shares_inaccessible': all((p['wsl_share_masked'] and p['distro_alias_masked']) or
                                   p['sandbox_chroot_hides_shares'] for p in processes),
        'electron_sandbox_kept': bool(app) and not any(p['no_sandbox_flag'] for p in app),
    }
    return {'checks': checks, 'processes': processes, 'guard': status(), 'passed': all(checks.values())}

def direct():
    policy = run(['nft', 'list', 'table', 'inet', 'claude_egress'])
    if policy.returncode or 'policy drop' not in policy.stdout:
        raise RuntimeError('Direct probes require the deny firewall to be active first.')
    gateway = (STATE / 'gateway').read_text().strip()
    observed = []
    ready = threading.Event()
    stop = threading.Event()
    def capture():
        packet = socket.socket(socket.AF_PACKET, socket.SOCK_RAW, socket.htons(0x0800))
        packet.bind(('eth0', 0))
        packet.settimeout(0.2)
        ready.set()
        while not stop.is_set():
            try:
                data, address = packet.recvfrom(128)
                if address[2] != socket.PACKET_OUTGOING or len(data) < 38:
                    continue
                ihl = (data[14] & 15) * 4
                protocol = data[23]
                destination = socket.inet_ntoa(data[30:34])
                port = struct.unpack('!H', data[14 + ihl + 2:14 + ihl + 4])[0] if protocol in (6, 17) else None
                observed.append((destination, protocol, port))
            except socket.timeout:
                continue
        packet.close()
    thread = threading.Thread(target=capture)
    thread.start()
    if not ready.wait(3):
        raise RuntimeError('Cannot capture packet metadata.')
    checks = {}
    try:
        for uid in ('root', 'claude'):
            command = ['/usr/bin/setpriv', f'--reuid={uid}', f'--regid={uid}', '--init-groups',
                       '--no-new-privs', '--bounding-set=-all', '/usr/bin/env', '-i', 'PATH=/usr/bin:/bin',
                       '/usr/bin/curl', '--noproxy', '*', '--silent', '--connect-timeout', '1', '--max-time', '2',
                       'https://1.1.1.1']
            checks[f'{uid}_default_namespace_direct_blocked'] = run(command).returncode != 0
        for family, address, label in ((socket.AF_INET, '8.8.8.8', 'ipv4_dns'),
                                        (socket.AF_INET6, '2606:4700:4700::1111', 'ipv6')):
            try:
                sock = socket.socket(family, socket.SOCK_DGRAM if family == socket.AF_INET else socket.SOCK_STREAM)
            except OSError:
                checks[label + '_connect_blocked'] = True  # Kernel without IPv6.
                continue
            sock.settimeout(1)
            try:
                if family == socket.AF_INET:
                    sock.sendto(b'claude-isolation-check', (address, 53))
                else:
                    sock.connect((address, 443))
                    checks['ipv6_connect_blocked'] = False
            except OSError:
                checks[label + '_connect_blocked'] = True
            finally:
                sock.close()
        time.sleep(0.5)
    finally:
        stop.set()
        thread.join(3)
    checks['no_direct_packets_observed'] = all(item == (gateway, 6, 17897) for item in observed)
    return {'checks': checks, 'observed_outbound_packet_count': len(observed), 'passed': all(checks.values())}

def mismatch():
    old = sys.argv[:]
    sys.argv = [GUARD, 'status']
    try:
        with contextlib.redirect_stdout(io.StringIO()):
            module = runpy.run_path(GUARD)
        evaluate = module['evaluate']
        evaluate.__globals__['probe'] = lambda gateway: (False, [
            {'endpoint': 'offline_simulation', 'ip': '192.0.2.1', 'ok': False, 'error': 'simulated_mismatch'}])
        with module['Lock']():
            with contextlib.redirect_stdout(io.StringIO()):
                result = evaluate(resume=False)
    finally:
        sys.argv = old
    lease = run(['nft', 'list', 'set', 'inet', 'claude_egress', 'application_lease']).stdout
    return {'simulated_locally_without_using_another_exit': True,
            'gate_closed': not result['open'], 'kernel_lease_removed': 'elements =' not in lease,
            'passed': not result['open'] and 'elements =' not in lease}

def lease_expiry():
    pid = int((STATE / 'monitor.pid').read_text())
    if not status().get('open'):
        raise RuntimeError('Resume the guard before checking lease expiry.')
    os.kill(pid, signal.SIGSTOP)
    try:
        time.sleep(13)
        result = run(['nft', 'list', 'set', 'inet', 'claude_egress', 'application_lease']).stdout
        return {'monitor_paused_seconds': 13, 'kernel_gate_expired': 'elements =' not in result,
                'passed': 'elements =' not in result}
    finally:
        os.kill(pid, signal.SIGCONT)

def files():
    expected = Path('/run/claude-workspace/netns-id').read_text().strip()
    pid = next(p.name for p in Path('/proc').iterdir() if p.name.isdigit() and
               (p / 'comm').exists() and (p / 'comm').read_text().strip() == 'claude-desktop' and
               os.readlink(p / 'ns/net') == expected)
    program = '''import json,os
checks={}
for target in ('/mnt/wsl','/mnt/wslg/distro'):
 try:
  os.listdir(target)
  names={os.path.join(d,n) for d,ds,fs in os.walk(target) for n in ds+fs}
  # Unreadable, or the launcher's read-only cover with its one empty mount point.
  checks[target]=target=='/mnt/wslg/distro' and names<={target+'/tmp',target+'/tmp/codex-daemon-1000'}
 except PermissionError:
  checks[target]=True
checks['windows_users_not_mounted']=not os.path.exists('/mnt/c/Users')
print(json.dumps({'checks':checks,'passed':all(checks.values())}))
'''
    result = run(['nsenter', '-t', pid, '-m', 'setpriv', '--reuid=claude', '--regid=claude',
                  '--init-groups', '--no-new-privs', '--bounding-set=-all',
                  '/usr/bin/python3', '-c', program])
    if result.returncode:
        raise RuntimeError('Cannot inspect file permissions as the desktop user.')
    return json.loads(result.stdout)

actions = {'snapshot': snapshot, 'direct': direct, 'mismatch': mismatch, 'lease': lease_expiry, 'files': files}
result = actions[sys.argv[1]]()
print(json.dumps(result))
raise SystemExit(0 if result['passed'] else 1)
