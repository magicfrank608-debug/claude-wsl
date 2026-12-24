"""Runs as root in a target-only, offline network namespace."""
from pathlib import Path
import configparser
import grp
import hashlib
import json
import os
import pwd
import subprocess
import sys
import tempfile

stage = Path(__file__).resolve().parent
lock = json.loads((stage / "base-lock.json").read_text())
env = {**os.environ, "DEBIAN_FRONTEND": "noninteractive", "UCF_FORCE_CONFFOLD": "YES",
       "LC_ALL": "C", "NEEDRESTART_MODE": "l"}


def run(*cmd, **kw):
    return subprocess.run(cmd, env=env, check=True, **kw)


def offline_sources():
    source = stage / "empty.list"
    parts = stage / "empty.list.d"
    source.touch(exist_ok=True)
    parts.mkdir(exist_ok=True)
    return ("-o", f"Dir::Etc::sourcelist={source}", "-o", f"Dir::Etc::sourceparts={parts}")


def installed():
    fmt = "\x24{db:Status-Status}\t\x24{Package}\t\x24{Architecture}\t\x24{Version}\n"
    rows = run("dpkg-query", "-W", "-f=" + fmt, stdout=subprocess.PIPE, text=True).stdout.splitlines()
    return {(n, a): v for state, n, a, v in (r.split("\t") for r in rows) if state == "installed"}


def verify():
    expected = {(p["name"], p["arch"]): p["version"] for p in lock["packages"]}
    actual = installed()
    if expected != actual:
        bad = sorted(k for k in actual.keys() | expected.keys() if actual.get(k) != expected.get(k))
        raise ValueError(f"Package differences ({len(bad)}): {bad[:24]}")
    if run("dpkg", "--audit", stdout=subprocess.PIPE).stdout.strip():
        raise ValueError("dpkg reports unfinished packages")
    holds = run("apt-mark", "showhold", stdout=subprocess.PIPE, text=True).stdout.splitlines()
    if sorted(holds) != sorted(lock["holds"]):
        raise ValueError("APT hold state differs")
    auto = set(run("apt-mark", "showauto", stdout=subprocess.PIPE, text=True).stdout.splitlines())
    if auto != {p["name"] for p in lock["packages"] if p["auto"]}:
        raise ValueError("APT automatic/manual selections differ")
    run("apt-get", "check", *offline_sources(), stdout=subprocess.DEVNULL)
    for name, sha in lock["programs"].items():
        h = hashlib.sha256()
        with open(name, "rb") as f:
            for block in iter(lambda: f.read(4 << 20), b""):
                h.update(block)
        if h.hexdigest() != sha:
            raise ValueError("Program hash differs: " + name)
    path_env = "/home/claude/.local/bin:/opt/node/bin:/usr/local/bin:/usr/bin:/bin"
    with tempfile.TemporaryDirectory(prefix=".software-smoke-", dir="/home/claude") as home:
        os.chown(home, 1000, 1000)
        for app in ("/opt/node/bin/node", "/opt/firefox/firefox", "/home/claude/.local/bin/claude",
                    "/home/claude/.local/bin/codex"):
            r = run("runuser", "-u", "claude", "--", "env", "-i", f"PATH={path_env}",
                    f"HOME={home}", "LC_ALL=C", app, "--version",
                    stdout=subprocess.PIPE, text=True, timeout=90)
            print(r.stdout.strip(), flush=True)
    print(f"Verified {len(actual)} packages and {len(lock['programs'])} program hashes.")


def install():
    conf = configparser.ConfigParser()
    conf.read("/etc/wsl.conf")
    if (conf.has_option("boot", "command") or conf.getboolean("boot","systemd",fallback=True)
            or conf.getboolean("automount","enabled",fallback=True)
            or conf.getboolean("interop","enabled",fallback=True)
            or Path("/usr/local/sbin/claude-egress-guard").exists()):
        raise RuntimeError("Target must be a fresh, isolated staging seed")
    if os.getuid() or any(x["ifname"] != "lo" for x in json.loads(
            run("ip", "-j", "link", stdout=subprocess.PIPE).stdout)):
        raise RuntimeError("Offline root installation is required")
    # A pristine seed or a partially installed retry is acceptable.
    seed = lock["seedPackages"]
    goal = {p["name"]: p["version"] for p in lock["packages"]}
    if any(v not in {seed.get(n), goal.get(n)} for (n, a), v in installed().items()):
        raise ValueError("Target contains packages outside the seed/release")
    debs = [str(stage / (p["sha256"] + ".deb")) for p in lock["packages"] if p["media"]]
    checksums = "".join(p["sha256"] + "  " + p["sha256"] + ".deb\n" for p in lock["packages"] if p["media"])
    checksums += lock["toolsSha256"] + "  tools.tar.gz\n"
    run("sha256sum", "--check", "--status", "-", input=checksums, text=True, cwd=stage)
    if "claude" not in [u.pw_name for u in pwd.getpwall()]:
        if any(u.pw_uid == 1000 for u in pwd.getpwall()):
            raise ValueError("Target UID/GID 1000 already occupied")
        if not any(g.gr_name == "claude" and g.gr_gid == 1000 for g in grp.getgrall()):
            run("groupadd", "-g", "1000", "claude")
        run("useradd", "-m", "-u", "1000", "-g", "1000", "-s", "/bin/bash", "claude")
    if pwd.getpwnam("claude").pw_uid != 1000 or pwd.getpwnam("claude").pw_gid != 1000:
        raise ValueError("Unexpected owner of program paths")
    policy = Path("/usr/sbin/policy-rc.d")
    policy.write_text("#!/bin/sh\nexit 101\n")
    policy.chmod(0o755)
    if any(p.name.isdecimal() for p in Path("/var/lib/dpkg/updates").iterdir()):
        # Recover an interrupted journal. Apt below supplies all missing dependencies.
        subprocess.run(["dpkg", "--configure", "--pending"], env=env)
    # apt's --no-download disables its local file acquisition worker as well.
    # Only our explicit .deb paths are sources, and the process has no network.
    run("apt-get", "-y", "--fix-broken", "--no-install-recommends", *offline_sources(),
        "-o", "Dpkg::Options::=--force-confold", "install", *debs,
        *[p + "-" for p in lock["seedExtras"]])
    if lock["holds"]:
        run("apt-mark", "hold", *lock["holds"])
    for auto, action in ((False, "manual"), (True, "auto")):
        names = [p["name"] for p in lock["packages"] if p["auto"] == auto]
        if names:
            run("apt-mark", action, *names, stdout=subprocess.DEVNULL)
    run("tar", "--numeric-owner", "-xzpf", str(stage / "tools.tar.gz"), "-C", "/")
    for name in (".local", ".local/bin", ".local/lib", ".local/lib/node_modules",
                 ".local/lib/node_modules/@openai", ".local/lib/node_modules/@earendil-works",
                 ".local/share", ".local/share/claude", ".local/share/claude/versions",
                 ".local/opt", ".local/opt/devin-desktop", ".local/opt/devin-desktop/3.12.32",
                 ".local/opt/mysql", ".local/opt/minio", ".local/opt/pkgroot",
                 "Documents", "Documents/Codex", "Documents/Codex/tools",
                 "Documents/Codex/tools/computer-use-linux", "Documents/Codex/tools/computer-use-linux/0.7.35"):
        path = Path("/home/claude") / name
        if path.is_dir():
            os.chown(path, 1000, 1000)


if sys.argv[1] == "install":
    install()
verify()
