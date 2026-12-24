"""Emit only installed program trees. Never select a home, profile, DB, or cache."""
import os
from pathlib import Path
import re
import subprocess

home = Path("/home/claude")
local = home / ".local"
claude = (local / "bin/claude").resolve(strict=True)
versions = local / "share/claude/versions"
if claude.parent != versions or not re.fullmatch(r"\d+\.\d+\.\d+", claude.name):
    raise RuntimeError("Unexpected Claude CLI installation")
roots = [
    Path("/opt/node"), Path("/opt/firefox"), claude,
    local / "lib/node_modules/@openai/codex",
    local / "lib/node_modules/@earendil-works/pi-coding-agent",
    local / "bin/agy", local / "share/edge-tts-venv",
    local / "share/gnome-screenshot-noflash",
    local / "opt/devin-desktop/3.12.32/usr", local / "opt/minio/minio",
    local / "opt/minio/mc", local / "opt/pkgroot/usr",
    home / "Documents/Codex/tools/computer-use-linux/0.7.35/computer-use-linux",
]
roots += [local / "opt/mysql" / s for s in ("bin", "lib", "share", "support-files",
                                           "README", "LICENSE", "include", "docs", "man")]
roots += [local / "bin" / s for s in ("claude", "codex", "pi", "edge-tts", "gnome-screenshot")]
# This npmrc is part of Node's npm distribution. Even this path must not contain auth.
npmrc = Path("/opt/node/lib/node_modules/npm/.npmrc")
if re.search(r"(auth|token|password|://)", npmrc.read_text(), re.I):
    raise RuntimeError("Unexpected vendor npmrc")
for path in roots:
    if not path.exists():
        raise FileNotFoundError(path)
    if path.is_dir():
        for directory, dirs, files in os.walk(path, followlinks=False):
            if {".ssh", ".git", "keyrings", ".aws", ".gnupg"} & set(dirs):
                raise ValueError("Personal content in program tree: " + str(path))
            if {".env", "logins.json", "Cookies", "id_rsa", "credentials.json"} & set(files):
                raise ValueError("Personal file in program tree: " + str(path))
subprocess.run(["tar", "--format=posix", "--sort=name", "--numeric-owner",
                "--use-compress-program=gzip -1", "-cf", "-", "-C", "/",
                *[str(p.relative_to("/")) for p in roots]], check=True)
