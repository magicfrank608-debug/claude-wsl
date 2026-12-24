"""Build the offline media on Windows from approved apt records and program trees."""
import argparse
import concurrent.futures
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile
import time
import urllib.parse
import urllib.request

HERE = Path(__file__).resolve().parent
MEDIA = HERE / "media"
DEBS = MEDIA / "debs"
LOCK = HERE / "base-lock.json"
SEED = HERE.parents[1] / "ubuntu-24.04.wsl"
SEED_SHA = "bb415d824822c4b878125729af451a5d18fb13d1cf5cbed9a7393ad64ac6039e"
HOSTS = {"archive.ubuntu.com", "security.ubuntu.com", "dl.google.com",
         "downloads.claude.ai", "downloads.cursor.com", "persistent.oaistatic.com"}
os.environ["WSL_UTF8"] = "1"


def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as f:
        for b in iter(lambda: f.read(2 << 20), b""):
            h.update(b)
    return h.hexdigest()


def live(*args, **kwargs):
    return subprocess.run(["wsl.exe", "-d", "Claude-WSL", "-u", "root", "--exec",
                           *args], check=True, **kwargs)


def inventory():
    if digest(SEED) != SEED_SHA:
        raise ValueError("Unexpected Ubuntu seed")
    with tarfile.open(SEED, "r|gz") as t:
        for obj in t:
            if obj.name.lstrip("./") == "var/lib/dpkg/status":
                text = t.extractfile(obj).read().decode()
                break
        else:
            raise ValueError("Seed does not contain a dpkg database")
    seed = {}
    for para in text.split("\n\n"):
        fields = dict(x.split(": ", 1) for x in para.splitlines()
                      if x and x[0] != " " and ": " in x)
        if fields.get("Status", "").endswith("ok installed"):
            seed[fields["Package"]] = fields["Version"]
    code = """
import apt, json, subprocess, email.utils, datetime
from pathlib import Path
c=apt.Cache()
rows=[]
for p in c:
    if not p.is_installed: continue
    v=p.installed
    if not v.sha256 or not any(o.trusted for o in v.origins):
        raise ValueError('Untrusted or missing release record: '+p.name)
    rows.append(dict(name=p.name, version=v.version, arch=v.architecture, url=v.uri,
                     sha256=v.sha256, size=v.size, auto=p.is_auto_installed))
dates = [email.utils.parsedate_to_datetime(line[6:]) for release in
         Path('/var/lib/apt/lists').glob('*ubuntu.com*InRelease')
         for line in release.read_text().splitlines() if line.startswith('Date: ')]
snapshot = (max(dates)+datetime.timedelta(hours=3)).strftime('%Y%m%dT%H%M%SZ')
print(json.dumps(dict(packages=rows, ubuntuSnapshot=snapshot, holds=subprocess.check_output(
    ['apt-mark','showhold'],text=True).splitlines())))
"""
    data = json.loads(live("python3", "-c", code, stdout=subprocess.PIPE).stdout)
    for p in data["packages"]:
        url = urllib.parse.urlsplit(p["url"])
        if url.hostname not in HOSTS or url.username or url.password or url.query:
            raise ValueError("Unexpected repository for " + p["name"])
        p["url"] = url._replace(scheme="https").geturl()
        p["media"] = seed.get(p["name"]) != p["version"]
    data["seedSha256"] = SEED_SHA
    data["seedPackages"] = seed
    data["seedExtras"] = sorted(set(seed) - {p["name"] for p in data["packages"]})
    return data


def program_hashes():
    paths = ["/opt/node/bin/node", "/opt/firefox/firefox-bin", "/opt/firefox/libxul.so",
             "/home/claude/.local/bin/claude", "/home/claude/.local/bin/codex",
             "/home/claude/.local/lib/node_modules/@openai/codex/node_modules/@openai/codex-linux-x64/vendor/x86_64-unknown-linux-musl/bin/codex",
             "/home/claude/.local/bin/pi", "/home/claude/.local/bin/agy",
             "/home/claude/.local/opt/devin-desktop/3.12.32/usr/share/devin-desktop/devin-desktop",
             "/home/claude/.local/opt/minio/minio", "/home/claude/.local/opt/minio/mc",
             "/home/claude/.local/opt/mysql/bin/mysqld", "/home/claude/.local/opt/pkgroot/usr/bin/redis-server",
             "/home/claude/Documents/Codex/tools/computer-use-linux/0.7.35/computer-use-linux"]
    rows = live("sha256sum", *paths, stdout=subprocess.PIPE).stdout.decode().splitlines()
    return {path: row.split()[0] for path, row in zip(paths, rows, strict=True)}


def download(p, cache, snapshot):
    dest = DEBS / (p["sha256"] + ".deb")
    if dest.exists() and digest(dest) == p["sha256"]:
        return
    partial = dest.with_suffix(".partial")
    for src in cache.get(p["size"], []):
        if digest(src) == p["sha256"]:
            shutil.copyfile(src, partial)
            if digest(partial) != p["sha256"]:
                raise ValueError("Cached package changed during copy: " + p["name"])
            partial.replace(dest)
            return
    urls = [p["url"]]
    address = urllib.parse.urlsplit(p["url"])
    if address.hostname in {"archive.ubuntu.com","security.ubuntu.com"}:
        urls.append("https://snapshot.ubuntu.com/ubuntu/" + snapshot
                    + address.path.removeprefix("/ubuntu"))
    for attempt, url in enumerate(urls * 2):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "Debian APT-HTTP/1.3"})
            with urllib.request.urlopen(req, timeout=45) as src, partial.open("wb") as out:
                shutil.copyfileobj(src, out, 1 << 20)
            if partial.stat().st_size != p["size"] or digest(partial) != p["sha256"]:
                raise ValueError("Package hash mismatch")
            partial.replace(dest)
            return
        except (OSError, ValueError) as e:
            if attempt == len(urls) * 2 - 1:
                raise RuntimeError("Unable to obtain " + p["name"] + ": " + str(e)) from e
            time.sleep(2 * (attempt + 1))


def tool_archive():
    dest = MEDIA / "tools.tar.gz"
    partial = dest.with_suffix(".partial")
    packer = (HERE / "pack-tools.py").read_text("utf8")
    with partial.open("wb") as out:
        live("python3", "-c", packer, stdout=out)
    partial.replace(dest)
    return digest(dest)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--capture", action="store_true",
                        help="record the current instance and package its allowlisted tools")
    args = parser.parse_args()
    DEBS.mkdir(exist_ok=True, parents=True)
    if args.capture:
        if LOCK.exists():
            raise SystemExit("This release is locked. Capture a new release in a separate source tree.")
        data = inventory()
        # Publish a lock only after all release inputs exist.
    else:
        data = json.loads(LOCK.read_text("utf8"))
    cache = {}
    if args.capture:
        for src in Path(r"\\wsl.localhost\Claude-WSL\var\cache\apt\archives").glob("*.deb"):
            cache.setdefault(src.stat().st_size, []).append(src)
    todo = [p for p in data["packages"] if p["media"]]
    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as pool:
        if args.capture:
            job = pool.submit(tool_archive)
        jobs = [pool.submit(download, p, cache, data["ubuntuSnapshot"]) for p in todo]
        for job_done in concurrent.futures.as_completed(jobs):
            job_done.result()
        if args.capture:
            data["toolsSha256"] = job.result()
    if args.capture:
        data["programs"] = program_hashes()
        temp = LOCK.with_suffix(".new")
        temp.write_text(json.dumps(data, indent=2) + "\n", "utf8")
        temp.replace(LOCK)
    elif digest(MEDIA / "tools.tar.gz") != data["toolsSha256"]:
        raise ValueError("Recover the exact program archive from the release media")
    print("Verified", len(todo), "offline packages;", len(data["packages"]), "installed versions")


if __name__ == "__main__":
    main()
