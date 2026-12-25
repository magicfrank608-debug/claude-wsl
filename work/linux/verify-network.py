#!/usr/bin/env python3
import json
import os
import socket
import subprocess
import sys
import time


def command(argv, timeout=30, env=None):
    try:
        result = subprocess.run(argv, text=True, capture_output=True, timeout=timeout, env=env)
    except subprocess.TimeoutExpired:
        return 124, "", "Timed out"
    return result.returncode, result.stdout.strip(), result.stderr.strip()


def direct_blocked(address, port, family=socket.AF_INET, udp=False):
    try:
        sock = socket.socket(family, socket.SOCK_DGRAM if udp else socket.SOCK_STREAM)
    except OSError:
        return True  # The kernel does not provide this address family.
    sock.settimeout(2)
    try:
        if udp:
            sock.sendto(b"workspace-network-test", (address, port))
        else:
            sock.connect((address, port))
        return False
    except OSError:
        return True
    finally:
        sock.close()


def availability_check(argv, timeout=30):
    errors = []
    for attempt in range(1, 4):
        code, _, error = command(argv, timeout=timeout)
        if code == 0:
            return True, {"attempts": attempt, "earlier_errors": errors}
        errors.append({"code": code, "error": error[:600]})
        if attempt < 3:
            time.sleep(2)
    return False, {"attempts": 3, "errors": errors}


offline = "--offline" in sys.argv
diagnostics = {}
links = json.loads(command(["ip", "-j", "link"])[1])
routes = json.loads(command(["ip", "-j", "route"])[1])
with open("/proc/self/status", encoding="utf-8") as stream:
    status = dict(line.strip().split(":", 1) for line in stream if ":" in line)
checks = {
    "ordinary_user": os.geteuid() != 0,
    "loopback_only": len(links) == 1 and links[0]["ifname"] == "lo",
    "no_external_route": routes == [],
    "no_capabilities": int(status["CapBnd"].strip(), 16) == 0,
    "no_new_privileges": status["NoNewPrivs"].strip() == "1",
    "direct_ipv4_blocked": direct_blocked("1.1.1.1", 443),
    "direct_ipv6_blocked": direct_blocked("2606:4700:4700::1111", 443, socket.AF_INET6),
    "direct_dns_udp_blocked": direct_blocked("8.8.8.8", 53, udp=True),
    "direct_dns_tcp_blocked": direct_blocked("8.8.8.8", 53),
    "windows_drives_unmounted": not any(
        os.path.ismount(entry.path)
        for entry in os.scandir("/mnt")
        if len(entry.name) == 1 and entry.name.isalpha()
    ),
    "shared_wsl_mount_hidden": not os.access("/mnt/wsl", os.R_OK),
    "firewall_modification_denied": command(["/usr/sbin/nft", "list", "ruleset"])[0] != 0,
    "cannot_enter_parent_network": command(["nsenter", "-t", "1", "-n", "true"])[0] != 0,
}
clean_env = {"PATH": "/usr/bin:/bin", "HOME": os.environ["HOME"]}
code, _, _ = command(["curl", "--silent", "--show-error", "--noproxy", "*",
                       "--connect-timeout", "2", "--max-time", "4", "https://1.1.1.1"], env=clean_env)
checks["cleared_proxy_cannot_connect"] = code != 0
try:
    code, output, _ = command(["curl", "--fail", "--silent", "--show-error",
                              "--connect-timeout", "5", "--max-time", "20",
                              "https://api.ipify.org"], timeout=25)
    checks["proxy_fails_when_unavailable" if offline else "proxy_connects"] = code != 0 if offline else code == 0
    egress = output if code == 0 else None
except subprocess.TimeoutExpired:
    checks["proxy_fails_when_unavailable" if offline else "proxy_connects"] = offline
    egress = None
if not offline:
    try:
        socket.getaddrinfo("github.com", 443)
        checks["local_proxied_dns_resolves"] = True
    except OSError:
        checks["local_proxied_dns_resolves"] = False
    checks["git_https_connects"], diagnostics["git"] = availability_check(
        ["git", "ls-remote", "https://github.com/octocat/Hello-World.git", "HEAD"]
    )
    checks["npm_registry_connects"], diagnostics["npm"] = availability_check(
        ["/opt/node/bin/npm", "view", "is-number", "version"]
    )
print(json.dumps({"mode": "offline" if offline else "online", "checks": checks,
                  "egress_ipv4": egress, "diagnostics": diagnostics,
                  "passed": all(checks.values())}, indent=2))
sys.exit(0 if all(checks.values()) else 1)
