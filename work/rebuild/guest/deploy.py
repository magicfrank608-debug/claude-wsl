#!/usr/bin/env python3
"""Install or verify the release's custom guest files. No network or service starts."""
import argparse
import grp
import hashlib
import ipaddress
import json
import os
from pathlib import Path
import pwd
import re
import secrets
import shutil
import stat
import subprocess
import sys
import tempfile


HERE = Path(__file__).resolve().parent
SOURCE = HERE.parent.parent / "linux"
MANIFEST = HERE / "files.json"
PIN = Path("/etc/claude-workspace/expected-egress-ip")
MARKER = Path("/var/lib/claude-workstation-rebuild/guest-mode")
GUARD = Path("/usr/local/sbin/claude-egress-guard")
WSLCONF = Path("/etc/wsl.conf")
TEMPLATE = b"@@EXPECTED_EGRESS_IPV4@@"
HOME = Path("/home/claude")
RDP = Path("/etc/claude-remote-desktop")
SSH = HOME / ".local/share/cursor-ssh"
LINKS = {
    "/usr/local/bin/cursor-linux": "/usr/local/bin/cursor-desktop-isolated",
    "/etc/localtime": "/usr/share/zoneinfo/America/Phoenix",
}


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def source_files():
    rows = json.loads(MANIFEST.read_text())
    paths = set()
    for row in rows:
        src = SOURCE / row["source"]
        path = Path(row["path"])
        require(src.parent == SOURCE and not src.is_symlink(), "Invalid source path")
        require(path.is_absolute() and ".." not in path.parts and path not in paths, "Invalid manifest path")
        paths.add(path)
        data = src.read_bytes()
        require(hashlib.sha256(data).hexdigest() == row["sha256"], f"Source digest mismatch: {src.name}")
        yield path, row, data


def read_pin(path):
    info = path.lstat()
    require(stat.S_ISREG(info.st_mode) and info.st_uid == 0 and info.st_mode & 0o077 == 0,
            "Expected root-owned private pin file (mode 0600 or 0400).")
    return str(ipaddress.IPv4Address(path.read_text().strip()))


def get_pin(args):
    if args.live:
        # Reference only. Keep the actual site address out of logs and release sources.
        match = re.search(rb"(?m)^EXPECTED\s*=\s*'([0-9.]+)'", GUARD.read_bytes())
        require(match, "Could not identify the live guard's site pin")
        return str(ipaddress.IPv4Address(match[1].decode()))
    if args.rehearsal:
        return "192.0.2.1"
    value = read_pin(args.expected_ip_file or PIN)
    ip = ipaddress.IPv4Address(value)
    require(ip.is_global and not ip.is_multicast, "The production pin must be a public unicast IPv4 address.")
    return value


def secure_parent(path):
    for parent in reversed(path.parents):
        require(not parent.is_symlink(), f"Unexpected symlink in target path: {parent}")
        if parent.exists():
            require(parent.is_dir(), f"Non-directory target parent: {parent}")
            continue
        private = parent == HOME or HOME in parent.parents
        parent.mkdir(mode=0o700 if private else 0o755)
        if private:
            os.chown(parent, pwd.getpwnam("claude").pw_uid, grp.getgrnam("claude").gr_gid)


def write(path, data, owner="root", group="root", mode=0o644):
    secure_parent(path)
    uid, gid = pwd.getpwnam(owner).pw_uid, grp.getgrnam(group).gr_gid
    fd, temp = tempfile.mkstemp(prefix=".rebuild-", dir=path.parent)
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
            os.fchown(f.fileno(), uid, gid)
            os.fchmod(f.fileno(), mode)
        os.replace(temp, path)
    finally:
        Path(temp).unlink(missing_ok=True)


def call(*command):
    return subprocess.run(command, check=True, stdout=subprocess.PIPE).stdout


def ensure_accounts():
    try:
        user = pwd.getpwnam("claude")
    except KeyError:
        call("useradd", "-m", "-U", "-u", "1000", "-s", "/usr/local/bin/workspace-login", "claude")
        call("passwd", "--lock", "claude")
        user = pwd.getpwnam("claude")
    require(user.pw_uid == 1000 and user.pw_gid == grp.getgrnam("claude").gr_gid == 1000
            and user.pw_dir == str(HOME), "Unexpected claude account identity")
    if user.pw_shell != "/usr/local/bin/workspace-login":
        call("usermod", "-s", "/usr/local/bin/workspace-login", "claude")
    try:
        pwd.getpwnam("claude-egress")
    except KeyError:
        call("useradd", "--system", "-U", "-M", "-d", "/nonexistent", "-s", "/usr/sbin/nologin", "claude-egress")


def identities():
    # New installations get fresh host identities. Retries keep their existing identity.
    key = SSH / "host_ed25519"
    if not key.exists():
        call("runuser", "-u", "claude", "--", "ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", str(key))
    authorized = SSH / "authorized_keys"
    if not authorized.exists():
        write(authorized, b"", "claude", "claude", 0o600)
    key, cert = RDP / "key.pem", RDP / "cert.pem"
    require(key.exists() or not cert.exists(), "The RDP certificate has no key; supply its matching identity before retrying.")
    if not key.exists():
        with tempfile.TemporaryDirectory(dir=RDP) as temp:
            t = Path(temp)
            call("openssl", "req", "-x509", "-newkey", "rsa:3072", "-nodes", "-days", "825",
                 "-subj", "/CN=Claude-WSL", "-keyout", str(t / "key"), "-out", str(t / "cert"))
            write(key, (t / "key").read_bytes(), group="xrdp", mode=0o640)
            write(cert, (t / "cert").read_bytes())
    elif not cert.exists():
        # Recovery from interruption between publishing the new key and its certificate.
        certificate = call("openssl", "req", "-x509", "-key", str(key), "-days", "825", "-subj", "/CN=Claude-WSL")
        write(cert, certificate)
    der = call("openssl", "x509", "-in", str(cert), "-outform", "DER")
    fingerprint = hashlib.sha256(der).hexdigest().upper()
    write(RDP / "certificate-sha256.txt", (":".join(fingerprint[i:i+2] for i in range(0, 64, 2))+"\n").encode())


def site_inputs(directory):
    """Accept only the optional access features explicitly supplied by the target owner."""
    if directory is None:
        return {}
    st = directory.lstat()
    require(stat.S_ISDIR(st.st_mode) and st.st_uid == 0 and not st.st_mode & 0o077,
            "Site input directory must be a root-owned private directory.")
    known = {"cursor-authorized-keys", "android-server.conf", "android-bridge.enabled"}
    blobs = {}
    for path in directory.iterdir():
        if path.name not in known:
            continue
        st = path.lstat()
        require(stat.S_ISREG(st.st_mode) and st.st_uid == 0 and not st.st_mode & 0o077
                and st.st_size <= 1048576, f"Unsafe site input: {path.name}")
        blobs[path.name] = path.read_bytes()
    if "android-server.conf" in blobs:
        require(b"[Interface]" in blobs["android-server.conf"] and b"PrivateKey" in blobs["android-server.conf"]
                and b"[Peer]" in blobs["android-server.conf"], "Incomplete WireGuard server configuration.")
    return blobs


def apply_site(blobs):
    if "cursor-authorized-keys" in blobs:
        write(SSH / "authorized_keys", blobs["cursor-authorized-keys"], "claude", "claude", 0o600)
    config = PIN.parent
    if "android-server.conf" in blobs:
        dest = config / "android-vpn/server.conf"
        secure_parent(dest)
        os.chmod(dest.parent, 0o700)
        write(dest, blobs["android-server.conf"], mode=0o600)
        write(config / "android-vpn.enabled", b"", mode=0o600)
    if "android-bridge.enabled" in blobs or "android-server.conf" in blobs:
        write(config / "android-bridge.enabled", b"")


def initialize_dev_data():
    local = HOME / ".local"
    mysql = local / "var/mysql"
    secure_parent(mysql / "log/.keep")
    data = mysql / "data"
    if not data.exists():
        # Initialize a new data directory without listening or touching a restored database.
        staging = Path(tempfile.mkdtemp(prefix=".initialize-", dir=mysql))
        try:
            os.chown(staging, pwd.getpwnam("claude").pw_uid, grp.getgrnam("claude").gr_gid)
            call("runuser", "-u", "claude", "--", "env",
                 f"LD_LIBRARY_PATH={local}/opt/pkgroot/usr/lib/x86_64-linux-gnu",
                 str(local / "opt/mysql/bin/mysqld"), f"--defaults-file={local}/etc/my.cnf",
                 "--initialize", "--skip-networking", f"--datadir={staging}")
            staging.rename(data)
        finally:
            if staging.exists():
                shutil.rmtree(staging)
    require(not data.is_symlink() and (data / "mysql").is_dir(), "Existing MySQL data directory is incomplete.")
    env = local / "etc/devservices.env"
    if not env.exists():
        content = ("export MINIO_ENDPOINT=http://127.0.0.1:9000\n"
                   "export MINIO_PUBLIC_BASE_URL=http://127.0.0.1:9000\n"
                   "export MINIO_BUCKET=workspace\n"
                   f"export MINIO_ACCESS_KEY={secrets.token_hex(12)}\n"
                   f"export MINIO_SECRET_KEY={secrets.token_hex(24)}\n")
        write(env, content.encode(), "claude", "claude", 0o600)


def target(path, rehearsal):
    return Path("/etc/wsl.conf.release") if rehearsal and path == WSLCONF else path


def install(rows, pin, args):
    mode = "rehearsal" if args.rehearsal else "production"
    require(not args.rehearsal or args.site_dir is None, "Do not import site inputs in a rehearsal.")
    blobs = site_inputs(args.site_dir)
    if MARKER.exists():
        require(MARKER.read_text().strip() == mode, "Installation mode differs from the existing build")
    else:
        require(not GUARD.exists() and not Path("/usr/local/sbin/claude-workspace").exists(),
                "Refusing to overwrite an unmanaged deployed workstation")
        write(MARKER, (mode+"\n").encode(), mode=0o600)
    ensure_accounts()
    write(PIN, (pin+"\n").encode(), mode=0o600)
    for path, row, data in rows:
        # Commit the boot configuration only after the whole customization and key setup succeeded.
        if path != WSLCONF:
            write(path, data.replace(TEMPLATE, pin.encode()), row["owner"], row["group"], int(row["mode"], 8))
    for name, destination in LINKS.items():
        path = Path(name)
        if path.is_symlink() and str(path.readlink()) == destination:
            continue
        require(not path.exists() or path.is_symlink(), f"Expected a symlink at {path}")
        path.unlink(missing_ok=True)
        path.symlink_to(destination)
    for directory in ("projects", "Downloads"):
        secure_parent(HOME / directory / ".unused")
    gitconfig = HOME / ".gitconfig"
    if not gitconfig.exists():
        write(gitconfig, b'[http]\n\tproxy = http://127.0.0.1:3128\n[url "https://github.com/"]\n'
              b'\tinsteadOf = git@github.com:\n\tinsteadOf = ssh://git@github.com/\n', "claude", "claude", 0o600)
    identities()
    apply_site(blobs)
    if args.fresh_dev_data:
        initialize_dev_data()
    if Path("/usr/bin/update-desktop-database").is_file():
        call("runuser", "-u", "claude", "--", "update-desktop-database", str(HOME / ".local/share/applications"))
    if args.rehearsal:
        data = next(data for path, _, data in rows if path == WSLCONF)
        safe = b"\n".join(line for line in data.split(b"\n") if not line.startswith(b"command="))
        write(WSLCONF, safe)
    write(target(WSLCONF, args.rehearsal), next(data for path, _, data in rows if path == WSLCONF))


def verify(rows, pin, args):
    errors = []
    mutable_differences = []
    for path, row, data in rows:
        path = target(path, args.rehearsal)
        try:
            st = path.lstat()
            metadata_matches = (stat.S_ISREG(st.st_mode) and stat.S_IMODE(st.st_mode) == int(row["mode"], 8)
                    and st.st_uid == pwd.getpwnam(row["owner"]).pw_uid
                    and st.st_gid == grp.getgrnam(row["group"]).gr_gid)
            expected = data.replace(TEMPLATE, pin.encode())
            actual = path.read_bytes() if metadata_matches else None
            good = metadata_matches and actual == expected
            if not good and metadata_matches and args.live and path == HOME / ".claude/settings.json":
                # The CLI updates this preference as models and effort levels are selected.
                current, baseline = json.loads(actual), json.loads(expected)
                current.pop("modelSettings", None)
                baseline.pop("modelSettings", None)
                if current == baseline:
                    mutable_differences.append("Claude per-model preferences")
                    good = True
        except (OSError, KeyError):
            good = False
        if not good:
            errors.append(str(path))
    for name, dest in LINKS.items():
        path = Path(name)
        if not path.is_symlink() or str(path.readlink()) != dest:
            errors.append(name)
    if args.rehearsal:
        safe = b"\n".join(line for line in target(WSLCONF, True).read_bytes().split(b"\n") if not line.startswith(b"command="))
        require(WSLCONF.read_bytes() == safe, "Unexpected boot configuration for side-by-side rehearsal")
    require(not errors, "File verification failed: "+"; ".join(errors))
    user = pwd.getpwnam("claude")
    probe = pwd.getpwnam("claude-egress")
    require(user.pw_uid == user.pw_gid == 1000 and user.pw_shell == "/usr/local/bin/workspace-login"
            and set(os.getgrouplist("claude", user.pw_gid)) == {user.pw_gid}
            and probe.pw_uid not in (0, user.pw_uid) and probe.pw_shell == "/usr/sbin/nologin",
            "Guest account verification failed")
    if not args.live:
        require(read_pin(PIN) == pin, "Installed site pin mismatch")
        require(MARKER.read_text().strip() == ("rehearsal" if args.rehearsal else "production"), "Deployment marker mismatch")
        require((SSH / "authorized_keys").is_file(), "Missing SSH authorization file")
        key_info = (SSH / "host_ed25519").lstat()
        require(stat.S_ISREG(key_info.st_mode) and key_info.st_uid == user.pw_uid and not key_info.st_mode & 0o077,
                "SSH host identity permissions differ")
        pub = call("ssh-keygen", "-y", "-P", "", "-f", str(SSH / "host_ed25519")).split()[:2]
        require(pub == (SSH / "host_ed25519.pub").read_bytes().split()[:2], "SSH host identity pair differs")
        key_info = (RDP / "key.pem").lstat()
        require(stat.S_ISREG(key_info.st_mode) and stat.S_IMODE(key_info.st_mode) == 0o640
                and key_info.st_uid == 0 and key_info.st_gid == grp.getgrnam("xrdp").gr_gid,
                "RDP private identity permissions differ")
        cert_pub = call("openssl", "x509", "-in", str(RDP / "cert.pem"), "-pubkey", "-noout")
        key_pub = call("openssl", "pkey", "-in", str(RDP / "key.pem"), "-pubout")
        require(cert_pub == key_pub, "RDP certificate/key mismatch")
        expected = hashlib.sha256(call("openssl", "x509", "-in", str(RDP / "cert.pem"), "-outform", "DER")).hexdigest()
        require((RDP / "certificate-sha256.txt").read_text().strip().replace(":", "").lower() == expected,
                "RDP certificate fingerprint mismatch")
        if args.site_dir is not None:
            blobs = site_inputs(args.site_dir)
            for name, destination in (("android-server.conf", PIN.parent / "android-vpn/server.conf"),
                                      ("cursor-authorized-keys", SSH / "authorized_keys")):
                if name in blobs:
                    require(destination.read_bytes() == blobs[name], f"Site input differs: {name}")
            if blobs.keys() & {"android-bridge.enabled", "android-server.conf"}:
                require((PIN.parent / "android-bridge.enabled").is_file(), "Android bridge not enabled")
            if "android-server.conf" in blobs:
                require((PIN.parent / "android-vpn.enabled").is_file(), "Android VPN not enabled")
        if args.fresh_dev_data:
            require((HOME / ".local/var/mysql/data/mysql").is_dir(), "Missing initialized MySQL system directory")
            env_stat = (HOME / ".local/etc/devservices.env").lstat()
            require(stat.S_ISREG(env_stat.st_mode) and env_stat.st_uid == user.pw_uid and env_stat.st_mode & 0o077 == 0,
                    "Missing private service environment")
    print(f"Verified {len(rows)} managed files, {len(LINKS)} links and both workspace accounts.")
    for item in mutable_differences:
        print("Live preference differs from installation default: " + item)


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("operation", choices=["install", "verify", "check-sources"])
    group = p.add_mutually_exclusive_group()
    group.add_argument("--rehearsal", action="store_true", help="Use a documentation-only pin and leave the boot guard dormant")
    group.add_argument("--live", action="store_true", help="Read-only comparison against the original deployed workstation")
    group.add_argument("--expected-ip-file", type=Path, help="Root-owned private file containing the expected public egress IPv4")
    p.add_argument("--site-dir", type=Path, help="Root-owned private directory for optional SSH client authorization and Android sharing")
    p.add_argument("--fresh-dev-data", action="store_true", help="Initialize an empty local MySQL data directory and fresh MinIO credentials")
    args = p.parse_args()
    rows = list(source_files())
    if args.operation == "check-sources":
        print(f"Verified release hashes for {len(rows)} guest destinations.")
        sys.exit(0)
    require(os.geteuid() == 0, "Run inside the target guest as root.")
    if args.operation == "install":
        require(not args.live, "--live is strictly read-only")
    require(not (args.live or args.rehearsal) or args.site_dir is None, "Private site data applies to new production installations only.")
    pin = get_pin(args)
    if args.operation == "install":
        install(rows, pin, args)
    verify(rows, pin, args)
