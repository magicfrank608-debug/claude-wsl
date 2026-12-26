"""Check that the desktop socket accepts only the generated password."""
from importlib.machinery import SourceFileLoader
import pathlib
import socket
import sys

local = SourceFileLoader('local_desktop', '/usr/local/libexec/claude-local-desktop.py').load_module()
SOCKET = pathlib.Path('/home/claude/.local/state/claude-remote-desktop/desktop.sock')


def attempt(password):
    with socket.socket(socket.AF_UNIX) as s:
        s.settimeout(5)
        s.connect(str(SOCKET))
        s.recv(12)
        s.sendall(b'RFB 003.008\n')
        types = s.recv(s.recv(1)[0])
        if types != b'\x02':
            raise SystemExit(f'FAIL security types {list(types)}, expected only VncAuth')
        s.sendall(b'\x02')
        challenge = b''
        while len(challenge) < 16:
            challenge += s.recv(16 - len(challenge))
        key = bytes(int(f'{b:08b}'[::-1], 2) for b in password.encode().ljust(8, b'\0'))
        s.sendall(local.des_encrypt(challenge, key))
        return int.from_bytes(s.recv(4), 'big') == 0


if not attempt(sys.argv[1]) or attempt('wrongpwd'):
    raise SystemExit('FAIL password check')
print('ok   desktop requires its password')
