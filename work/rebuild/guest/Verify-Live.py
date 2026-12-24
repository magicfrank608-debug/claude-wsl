"""Verify the original workstation's deployed guest files from Windows without writing to WSL."""
import argparse
import base64
import gzip
import hashlib
import json
import os
from pathlib import Path
import subprocess


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--distro", default="Claude-WSL")
    args = parser.parse_args()
    here = Path(__file__).resolve().parent
    root = here.parent.parent / "linux"
    rows = []
    for row in json.loads((here / "files.json").read_text(encoding="utf-8")):
        path = root / row["source"]
        if path.parent != root or path.is_symlink():
            raise SystemExit("Unexpected source path")
        data = path.read_bytes()
        if hashlib.sha256(data).hexdigest() != row["sha256"]:
            raise SystemExit("Source digest mismatch: " + path.name)
        rows.append([row, base64.b64encode(data).decode()])
    payload = json.dumps({"implementation": (here / "deploy.py").read_text(encoding="utf-8"), "rows": rows})
    check = """
import argparse, base64, gzip, json, sys
from pathlib import Path
release = json.loads(gzip.decompress(sys.stdin.buffer.read()))
ns = {"__file__": "/dev/stdin", "__name__": "verify_release"}
exec(compile(release["implementation"], "deploy.py", "exec"), ns)
rows = [(Path(r["path"]), r, base64.b64decode(content)) for r, content in release["rows"]]
args = argparse.Namespace(rehearsal=False, live=True)
ns["verify"](rows, ns["get_pin"](args), args)
"""
    subprocess.run(["wsl.exe", "-d", args.distro, "-u", "root", "--exec", "python3", "-c", check],
                   input=gzip.compress(payload.encode()), env={**os.environ, "WSL_UTF8": "1"}, check=True)


if __name__ == "__main__":
    main()
