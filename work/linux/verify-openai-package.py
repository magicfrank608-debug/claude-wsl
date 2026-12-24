#!/usr/bin/python3
import base64, gzip, hashlib, lzma, re, subprocess
from pathlib import Path

cache=Path.home()/'Downloads/openai-setup'
package=cache/'chatgpt_amd64.deb'
control=cache/'package-control'
control.mkdir(mode=0o700,exist_ok=True)
subprocess.run(['dpkg-deb','-e',str(package),str(control)],check=True)
postinst=(control/'postinst').read_text()
key=base64.b64decode(re.search(r"SIGNING_KEY_BASE64='([^']+)'",postinst).group(1))
keyfile=cache/'repository-key.gpg'
keyfile.write_bytes(key)
repo='https://persistent.oaistatic.com/codex-app-prod/linux/deb'
def download(url,path):
    subprocess.run(['curl','--fail','--location','--silent','--show-error','--retry','2','--connect-timeout','10','--max-time','90',url,'-o',str(path)],check=True)
release=cache/'InRelease'
download(repo+'/dists/stable/InRelease',release)
subprocess.run(['gpgv','--keyring',str(keyfile),str(release)],check=True)
text=release.read_text()
entry=None
for suffix in ('main/binary-amd64/Packages.xz','main/binary-amd64/Packages.gz','main/binary-amd64/Packages'):
    match=re.search(r'^\s+([0-9a-f]{64})\s+(\d+)\s+('+re.escape(suffix)+r')\s*$',text,re.M)
    if match:
        entry=(match.group(1),int(match.group(2)),match.group(3)); break
if entry is None:
    raise RuntimeError('No signed amd64 package index found')
index=cache/Path(entry[2]).name
download(repo+'/dists/stable/'+entry[2],index)
data=index.read_bytes()
if len(data)!=entry[1] or hashlib.sha256(data).hexdigest()!=entry[0]:
    raise RuntimeError('Repository index hash mismatch')
if index.suffix=='.xz': data=lzma.decompress(data)
if index.suffix=='.gz': data=gzip.decompress(data)
version=subprocess.check_output(['dpkg-deb','-f',str(package),'Version'],text=True).strip()
digest=hashlib.file_digest(package.open('rb'),'sha256').hexdigest()
found=False
for paragraph in data.decode().strip().split('\n\n'):
    fields=dict(line.split(': ',1) for line in paragraph.splitlines() if ': ' in line and not line.startswith(' '))
    if fields.get('Package')=='chatgpt' and fields.get('Version')==version:
        if fields.get('SHA256')!=digest:
            raise RuntimeError('Package hash differs from signed repository')
        found=True
if not found:
    raise RuntimeError('Downloaded package is absent from the signed index')
print('Verified official repository signature, index SHA256, and package SHA256. Version '+version)
