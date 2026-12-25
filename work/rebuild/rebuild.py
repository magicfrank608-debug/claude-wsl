"""Rebuild a fresh WSL distribution, or verify a completed side-by-side rehearsal."""
import argparse
import hashlib
import ipaddress
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tarfile
import tempfile

HERE = Path(__file__).resolve().parent
WORK = HERE.parent
SEED = WORK / 'ubuntu-24.04.wsl'
SEED_SHA = 'bb415d824822c4b878125729af451a5d18fb13d1cf5cbed9a7393ad64ac6039e'
STAGE = '/var/lib/claude-workstation-rebuild/source'
SAFE = b'[boot]\nsystemd=false\n[automount]\nenabled=false\nmountFsTab=false\n[interop]\nenabled=false\nappendWindowsPath=false\n[network]\ngenerateResolvConf=false\n[user]\ndefault=root\n'


def check(args, **kw):
    return subprocess.run(args, check=True, **kw)


def distro_list():
    data = check(['wsl.exe', '--list', '--quiet'], stdout=subprocess.PIPE).stdout
    return {n.strip().casefold() for n in data.decode('utf-16-le' if b'\0' in data else 'utf-8-sig').splitlines() if n.strip()}


def guest(name, *args, **kw):
    return check(['wsl.exe', '-d', name, '-u', 'root', '--exec', *args], **kw)


def ps(script, *args):
    check(['pwsh.exe', '-NoProfile', '-File', str(script), *map(str, args)])


def hashfile(path):
    h = hashlib.sha256()
    with path.open('rb') as f:
        for block in iter(lambda: f.read(1024 * 1024), b''):
            h.update(block)
    return h.hexdigest()


def guest_sources():
    rows = json.loads((HERE / 'guest/files.json').read_text('utf-8'))
    sources = {}
    for row in rows:
        filename = row['source']
        path = WORK / 'linux' / filename
        if Path(filename).name != filename or path.is_symlink() or not path.is_file():
            raise ValueError(f'Invalid guest input: {filename}')
        sources['work/linux/' + filename] = path
    for filename in ('deploy.py', 'files.json', 'components.json'):
        sources['work/rebuild/guest/' + filename] = HERE / 'guest' / filename
    return sources


def verify_guest_sources(name):
    sums = ''.join(f'{hashfile(source)}  {STAGE}/{arc}\n' for arc, source in guest_sources().items())
    guest(name, 'sha256sum', '--status', '--check', '-', input=sums.encode())


def stage_guest(name):
    with tempfile.TemporaryFile() as out:
        with tarfile.open(fileobj=out, mode='w') as tar:
            for arc, source in guest_sources().items():
                tar.add(source, arc, recursive=False)
        out.seek(0)
        guest(name, 'install', '-d', '-m', '0700', STAGE)
        guest(name, 'tar', '--no-same-owner', '-xf', '-', '-C', STAGE, stdin=out)


def new_site_inputs(directory):
    if not directory.is_dir() or directory.is_symlink():
        raise ValueError('Invalid site input directory')
    payload = {}
    for leaf in ('cursor-authorized-keys', 'android-server.conf', 'android-bridge.enabled'):
        file = directory / leaf
        if file.is_symlink() or (file.exists() and (not file.is_file() or file.stat().st_size > 1048576)):
            raise ValueError(f'Invalid site input: {leaf}')
        if file.is_file():
            payload[leaf] = file.read_bytes()
    if not payload:
        raise ValueError('Site directory contains no recognized inputs')
    return payload


def install_guest(name, script, production, inputs, fresh_dev_data):
    verify_guest_sources(name)
    options = ['--with', 'all'] + ([] if production else ['--rehearsal'])
    if fresh_dev_data:
        options.append('--fresh-dev-data')
    if not production:
        guest(name, 'unshare', '--net', '--', 'python3', script, 'install', *options)
        return
    private = guest(name, 'mktemp', '-d', '/run/claude-site.XXXXXXXX', stdout=subprocess.PIPE).stdout.decode().strip()
    if not re.fullmatch(r'/run/claude-site\.[A-Za-z0-9]{8}', private):
        raise ValueError('Failed to allocate private site input directory')
    try:
        for leaf, content in inputs.items():
            file = private + '/' + leaf
            guest(name, 'install', '-m', '0600', '/dev/null', file)
            guest(name, 'tee', file, input=content, stdout=subprocess.DEVNULL)
        guest(name, 'unshare', '--net', '--', 'python3', script, 'install',
              '--expected-ip-file', private + '/expected-ip', '--site-dir', private, *options)
    finally:
        guest(name, 'rm', '-rf', '--', private)


def verify_marker(name, production):
    expected = b'production' if production else b'rehearsal'
    result = guest(name, 'cat', '/var/lib/claude-workstation-rebuild/guest-mode', stdout=subprocess.PIPE)
    if result.stdout.strip() != expected:
        raise ValueError('Target has no matching deployment marker')


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('operation', choices=['build', 'verify'])
    p.add_argument('--name', required=True, help='Claude-Rebuild-<label>, or Claude-WSL for a fresh production installation')
    p.add_argument('--directory', type=Path, help='New, non-existent install directory on a local drive')
    p.add_argument('--production', action='store_true', help='Use the canonical name on a machine without the original instance')
    p.add_argument('--expected-ip-file', type=Path, help='Private ASCII file for the production guest egress pin')
    p.add_argument('--site-dir', type=Path, help='Optional private directory for production guest access settings')
    p.add_argument('--fresh-dev-data', action='store_true', help='Initialize empty development data on build or check it on verify')
    args = p.parse_args()
    name = args.name
    if args.production and name != 'Claude-WSL' or not args.production and not re.fullmatch(r'Claude-Rebuild-[A-Za-z0-9][A-Za-z0-9-]{0,48}', name):
        p.error('Use a distinct rehearsal name, or explicitly choose production and Claude-WSL')
    if (args.site_dir or args.expected_ip_file) and (not args.production or args.operation != 'build'):
        p.error('Private inputs apply only to a new production build')
    os.environ['WSL_UTF8'] = '1'
    names = distro_list()
    mode_args = [] if args.production else ['--rehearsal']
    script = STAGE + '/work/rebuild/guest/deploy.py'
    base = HERE / 'base/Install-Base.ps1'
    if args.operation == 'verify':
        if name.casefold() not in names:
            p.error('Target is not registered')
        verify_marker(name, args.production)
    else:
        if name.casefold() in names:
            p.error('Target name already registered. A build needs a fresh target.')
        if not args.directory or args.directory.exists() or not args.directory.resolve().parent.is_dir():
            p.error('Choose a new install directory with an existing parent')
        inputs = {}
        if args.production:
            if not args.expected_ip_file:
                p.error('A private egress pin file is required')
            try:
                ip = ipaddress.IPv4Address(args.expected_ip_file.read_text('ascii').strip())
                if not ip.is_global:
                    raise ValueError()
                inputs['expected-ip'] = (str(ip) + '\n').encode('ascii')
            except ValueError:
                p.error('Invalid public egress IPv4')
            if args.site_dir:
                inputs.update(new_site_inputs(args.site_dir))
        if hashfile(SEED) != SEED_SHA:
            raise ValueError('Ubuntu seed checksum mismatch')
        for path in [base, HERE/'base/base-lock.json', HERE/'base/media/tools.tar.gz', HERE/'guest/files.json', HERE/'guest/components.json', HERE/'guest/deploy.py']:
            if not path.is_file():
                raise FileNotFoundError(path)
        lock = json.loads((HERE/'base/base-lock.json').read_text('utf-8'))
        for row in lock['packages']:
            if row['media']:
                deb = HERE/'base/media/debs'/(row['sha256'] + '.deb')
                if not deb.is_file() or deb.stat().st_size != row['size']:
                    raise ValueError('Offline package missing or truncated: ' + row['name'])
        guest_sources()
        folder = args.directory.resolve()
        folder.mkdir()
        print('Importing new distribution:', name, folder, flush=True)
        check(['wsl.exe', '--import', name, str(folder), str(SEED), '--version', '2'])
        guest(name, 'tee', '/etc/wsl.conf', input=SAFE, stdout=subprocess.DEVNULL)
        check(['wsl.exe', '--terminate', name])
        ps(base, '-Distro', name, *(['-FreshProduction'] if args.production else []))
        stage_guest(name)
        install_guest(name, script, args.production, inputs, args.fresh_dev_data)
        verify_marker(name, args.production)
    verify_guest_sources(name)
    ps(base, '-Distro', name, '-VerifyOnly', *(['-FreshProduction'] if args.production else []))
    if args.fresh_dev_data:
        mode_args.append('--fresh-dev-data')
    guest(name, 'unshare', '--net', '--', 'python3', script, 'verify', *mode_args)
    print('Base and custom guest verified:', name)


if __name__ == '__main__':
    main()
