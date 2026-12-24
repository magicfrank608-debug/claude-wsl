"""Transfer only lock-selected media over stdin. Never mount a host directory."""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tarfile

base = Path(__file__).resolve().parent
distro, mode = sys.argv[1:]
if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]*", distro) or mode not in ("install", "verify"):
    sys.exit("Invalid target or mode")
os.environ["WSL_UTF8"] = "1"
cmd = ["wsl.exe", "-d", distro, "-u", "root", "--exec"]
stage = subprocess.check_output([*cmd, "mktemp", "-d", "/var/tmp/claude-rebuild-base.XXXXXXXX"]).decode().strip()
if not re.fullmatch(r"/var/tmp/claude-rebuild-base\.[A-Za-z0-9]{8}", stage):
    sys.exit("WSL failed to create a private staging directory")
try:
    files = [base / "install-base.py", base / "base-lock.json"]
    release = json.loads(files[1].read_text("utf8"))
    if mode == "install":
        for p in release["packages"]:
            if p["media"]:
                if not re.fullmatch(r"[0-9a-f]{64}", p["sha256"]):
                    raise ValueError("Malformed package hash")
                files.append(base / "media/debs" / (p["sha256"] + ".deb"))
        files.append(base / "media/tools.tar.gz")
    with subprocess.Popen([*cmd, "tar", "-xmf", "-", "-C", stage], stdin=subprocess.PIPE) as proc:
        try:
            with tarfile.open(fileobj=proc.stdin, mode="w|") as archive:
                for path in files:
                    archive.add(path, arcname=path.name, recursive=False)
        finally:
            proc.stdin.close()
        if proc.wait():
            raise RuntimeError("WSL failed to stage the signed media")
    subprocess.run([*cmd, "unshare", "--net", "--", "python3", stage + "/install-base.py", mode],
                   check=True)
finally:
    subprocess.run([*cmd, "rm", "-rf", "--", stage], check=True)
