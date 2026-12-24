"""Create or check the portable offline release using only its declared inputs."""
import argparse
import hashlib
import json
from pathlib import Path, PurePosixPath
import tempfile
import zipfile

import rebuild

ROOT = rebuild.WORK.parent
HERE = rebuild.HERE
INDEX = 'release-sha256.json'
SCRIPTS = (
    'README.md', 'rebuild.py', 'package.py',
    'guest/README.md', 'guest/deploy.py', 'guest/files.json', 'guest/Verify-Live.py',
    'base/README.md', 'base/base-lock.json', 'base/Install-Base.ps1', 'base/install-base.py',
    'base/transfer-base.py', 'base/Prepare-Base.py', 'base/pack-tools.py',
)


def relative(name):
    p = PurePosixPath(name)
    if not p.parts or p.is_absolute() or '..' in p.parts or ':' in name or '\\' in name or str(p) != name:
        raise ValueError(f'Invalid release path: {name}')
    return name


def inputs(host):
    yield 'README.md', HERE / 'README.md', None
    yield 'work/ubuntu-24.04.wsl', rebuild.SEED, rebuild.SEED_SHA
    for name in SCRIPTS:
        yield 'work/rebuild/' + name, HERE / name, None
    guest_lock = json.loads((HERE / 'guest/files.json').read_text('utf-8'))
    guest_hashes = {row['source']: row['sha256'] for row in guest_lock}
    for name, path in rebuild.guest_sources().items():
        if name.startswith('work/linux/'):
            yield name, path, guest_hashes[path.name]
    base = HERE / 'base'
    lock = json.loads((base / 'base-lock.json').read_text('utf-8'))
    if lock['seedSha256'] != rebuild.SEED_SHA:
        raise ValueError('Release and base refer to different Ubuntu seeds')
    yield 'work/rebuild/base/media/tools.tar.gz', base / 'media/tools.tar.gz', lock['toolsSha256']
    for row in lock['packages']:
        if row['media']:
            name = 'media/debs/' + row['sha256'] + '.deb'
            yield 'work/rebuild/base/' + name, base / name, row['sha256']
    yield 'windows/bundle.json', host / 'bundle.json', None
    for row in json.loads((host / 'bundle.json').read_text('utf-8-sig'))['files']:
        name = relative(row['path'])
        yield 'windows/' + name, host / name, row['sha256']


def digest_stream(src, dst=None):
    h = hashlib.sha256()
    for block in iter(lambda: src.read(4 << 20), b''):
        h.update(block)
        if dst is not None:
            dst.write(block)
    return h.hexdigest()


def pack(target):
    if target.exists() or target.with_suffix(target.suffix + '.sha256').exists():
        raise FileExistsError('Choose a new release filename')
    with tempfile.TemporaryDirectory(dir=target.parent) as temp:
        temp = Path(temp)
        stage_script = HERE / 'host/Stage-Host.ps1'
        if stage_script.is_file():
            host = temp / 'windows'
            rebuild.ps(stage_script, '-Destination', host)
        else:
            host = ROOT / 'windows'
            published = json.loads((ROOT / INDEX).read_text('utf-8'))
            if rebuild.hashfile(host / 'bundle.json') != published['windows/bundle.json']:
                raise ValueError('Windows release manifest differs from the published package')
        partial = temp / 'release.zip'
        sums = {}
        with zipfile.ZipFile(partial, 'x', compression=zipfile.ZIP_STORED) as z:
            for name, path, expected in inputs(host):
                relative(name)
                if name in sums or path.is_symlink() or not path.is_file():
                    raise ValueError('Invalid release file: ' + name)
                with path.open('rb') as f, z.open(name, 'w', force_zip64=True) as out:
                    sha = digest_stream(f, out)
                if expected and sha != expected:
                    raise ValueError('File changed: ' + name)
                sums[name] = sha
            z.writestr(INDEX, json.dumps(sums, indent=2, ensure_ascii=False) + '\n')
        check_zip(partial)
        sha = rebuild.hashfile(partial)
        side = temp / 'checksum'
        side.write_text(sha + '  ' + target.name + '\n', 'ascii')
        partial.rename(target)
        side.rename(target.with_suffix(target.suffix + '.sha256'))
        print(f'{target} ({target.stat().st_size:,} bytes)\nSHA-256 {sha}')


def read_index(data):
    sums = json.loads(data)
    required = {'README.md', 'windows/bundle.json', 'work/ubuntu-24.04.wsl',
                *('work/rebuild/' + name for name in SCRIPTS)}
    if not isinstance(sums, dict) or not required.issubset(sums) or INDEX in sums:
        raise ValueError('Incomplete release index')
    if len(sums) != len({name.casefold() for name in sums}):
        raise ValueError('Duplicate Windows release path')
    return sums


def check_zip(archive):
    with zipfile.ZipFile(archive) as z:
        sums = read_index(z.read(INDEX))
        names = z.namelist()
        if set(names) != set(sums) | {INDEX} or len(names) != len({n.casefold() for n in names}):
            raise ValueError('Unexpected archive contents')
        for name, sha in sums.items():
            with z.open(relative(name)) as f:
                if digest_stream(f) != sha:
                    raise ValueError('Archive checksum failed: ' + name)
    print(f'Verified {len(sums)} archive files', flush=True)


def check_dir(directory):
    index = directory / INDEX
    if index.is_symlink() or index.resolve().parent != directory.resolve():
        raise ValueError('Unexpected release index location')
    sums = read_index(index.read_text('utf-8'))
    for name, sha in sums.items():
        path = directory / relative(name)
        if path.is_symlink() or not path.resolve().is_relative_to(directory.resolve()) or rebuild.hashfile(path) != sha:
            raise ValueError('Extracted file differs: ' + name)
    print(f'Verified {len(sums)} extracted files', flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('operation', choices=['pack', 'check'])
    parser.add_argument('path', type=Path)
    args = parser.parse_args()
    dest = args.path.resolve()
    if args.operation == 'pack':
        pack(dest)
    elif dest.is_dir():
        check_dir(dest)
    else:
        check_zip(dest)
