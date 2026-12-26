"""CONNECT proxy whose HTTPS sites report the address in DIRECTORY/reply, or hang.

DIRECTORY/reply-HOST overrides the answer of one site. DIRECTORY/delay holds every new
connection for that many seconds, like a slow chain of proxies.
"""
import pathlib
import socket
import ssl
import sys
import threading
import time

address, directory = sys.argv[1], pathlib.Path(sys.argv[2])
tls = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
tls.load_cert_chain(directory / 'tls.crt', directory / 'tls.key')


def request(connection):
    data = b''
    while b'\r\n\r\n' not in data:
        chunk = connection.recv(4096)
        if not chunk:
            raise ConnectionError
        data += chunk
    return data


def serve(connection):
    try:
        host = request(connection).split()[1].decode().rsplit(':', 1)[0]
        connection.sendall(b'HTTP/1.1 200 OK\r\n\r\n')
        if (directory / 'delay').exists():
            time.sleep(float((directory / 'delay').read_text()))
        connection = tls.wrap_socket(connection, server_side=True)
        while True:
            request(connection)
            override = directory / f'reply-{host}'
            reply = (override if override.exists() else directory / 'reply').read_text().strip()
            if reply == 'hang':
                time.sleep(6)
                return
            connection.sendall(f'HTTP/1.1 200 OK\r\nContent-Length: {len(reply)}\r\n\r\n{reply}'.encode())
    except OSError:
        pass
    finally:
        connection.close()


listener = socket.create_server((address, 17897))
while True:
    client, _ = listener.accept()
    threading.Thread(target=serve, args=(client,), daemon=True).start()
