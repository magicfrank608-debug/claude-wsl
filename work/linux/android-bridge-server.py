#!/usr/bin/python3
"""Windows-only TCP proxy and DNS ingress into the existing WSL guarded path."""
import asyncio
import ctypes
import json
import os
from pathlib import Path
import pwd
import signal
import struct
import sys
import time

EXPECTED='@@EXPECTED_EGRESS_IPV4@@'
STATE=Path('/run/claude-egress-guard/status.json')
PROXY='/run/claude-workspace/proxy.sock'
DNS='/run/claude-workspace/android-dns/resolver.sock'
address,gateway=sys.argv[1:3]

def permitted():
    try:
        status=json.loads(STATE.read_text())
        probes=status.get('probes',[])
        return (status.get('open') and status.get('expected_ip')==EXPECTED
            and 0 <= time.time()-status['checked_at'] < 12
            and len(probes)==2 and all(p.get('ok') and p.get('ip')==EXPECTED for p in probes))
    except (OSError,ValueError,KeyError):
        return False

async def dns_query(data):
    if not permitted() or len(data)>65535:
        raise ConnectionError('Network gate closed')
    reader,writer=await asyncio.open_unix_connection(DNS)
    try:
        writer.write(struct.pack('!H',len(data))+data)
        await writer.drain()
        length=struct.unpack('!H',await reader.readexactly(2))[0]
        return await reader.readexactly(length)
    finally:
        writer.close()
        await writer.wait_closed()

class UdpDns(asyncio.DatagramProtocol):
    def __init__(self,allowed):self.allowed=allowed
    def connection_made(self,transport):self.transport=transport
    def datagram_received(self,data,peer):
        if peer[0] in self.allowed:
            asyncio.create_task(self.answer(data,peer))
    async def answer(self,data,peer):
        try:self.transport.sendto(await asyncio.wait_for(dns_query(data),4),peer)
        except (OSError,asyncio.TimeoutError,asyncio.IncompleteReadError):pass

async def tcp_dns(reader,writer):
    try:
        if writer.get_extra_info('peername')[0] not in (gateway,'10.77.0.2'):return
        while permitted():
            length=struct.unpack('!H',await asyncio.wait_for(reader.readexactly(2),10))[0]
            data=await asyncio.wait_for(reader.readexactly(length),4)
            answer=await asyncio.wait_for(dns_query(data),4)
            writer.write(struct.pack('!H',len(answer))+answer)
            await writer.drain()
    except (OSError,asyncio.TimeoutError,asyncio.IncompleteReadError):pass
    finally:writer.close()

async def proxy(reader,writer):
    upstream=None
    try:
        if writer.get_extra_info('peername')[0]!=gateway or not permitted():return
        incoming,upstream=await asyncio.open_unix_connection(PROXY)
        async def pump(source,destination):
            while True:
                data=await source.read(65536)
                if not data:break
                destination.write(data)
                await destination.drain()
        tasks=[asyncio.create_task(pump(reader,upstream)),asyncio.create_task(pump(incoming,writer))]
        done,pending=await asyncio.wait(tasks,return_when=asyncio.FIRST_COMPLETED)
        for task in pending:task.cancel()
        await asyncio.gather(*tasks,return_exceptions=True)
    except OSError:pass
    finally:
        writer.close()
        if upstream is not None:upstream.close()

async def main():
    tcp=await asyncio.start_server(proxy,address,17900,start_serving=False)
    dns=await asyncio.start_server(tcp_dns,address,53,start_serving=False)
    transport,_=await asyncio.get_running_loop().create_datagram_endpoint(lambda:UdpDns({gateway}),local_addr=(address,53))
    extra=None
    if Path('/sys/class/net/ca-wg').exists():
        extra=await asyncio.start_server(tcp_dns,'10.77.0.1',53,start_serving=False)
        await asyncio.get_running_loop().create_datagram_endpoint(lambda:UdpDns({'10.77.0.2'}),local_addr=('10.77.0.1',53))
    identity=pwd.getpwnam('claude')
    os.setgroups([identity.pw_gid])
    os.setgid(identity.pw_gid)
    os.setuid(identity.pw_uid)
    if ctypes.CDLL(None).prctl(38,1,0,0,0)!=0:raise RuntimeError('Cannot drop privilege escalation')
    await tcp.start_serving()
    await dns.start_serving()
    if extra is not None:await extra.start_serving()
    print(json.dumps({'ready':True,'address':address,'proxy_port':17900,'dns_port':53,'allowed_client':gateway,'uid':os.getuid()}),flush=True)
    await asyncio.Future()

asyncio.run(main())
