#!/bin/bash
# End-to-end test of the Linux side in a DISPOSABLE Ubuntu 24.04, as root:
#   docker run --rm --privileged -v "$PWD:/src:ro" ubuntu:24.04 bash /src/work/tests/guest-e2e.sh
# It installs packages, users and a test certificate, and simulates the Windows proxy.
set -euo pipefail
src=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
guard=/usr/local/sbin/claude-egress-guard
gateway=172.31.9.1
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

if [[ "${1:-}" != inside ]]; then
    [[ "$EUID" == 0 && ! -e "$guard" ]] || { echo 'Use a fresh disposable Ubuntu 24.04 as root.' >&2; exit 1; }
    work=$(mktemp -d); chmod 0755 "$work"
    # Containers mount this file; a distribution owns it.
    cp /etc/resolv.conf "$work/resolv.conf"
    umount /etc/resolv.conf 2>/dev/null || true
    cat "$work/resolv.conf" >/etc/resolv.conf
    userdel -r ubuntu 2>/dev/null || true  # Container images ship this user; WSL images do not.
    echo '== install core only'
    bash "$src/work/linux/bootstrap.sh" --ip 8.8.8.8 >"$work/apt.log" 2>&1 --with core || { tail -40 "$work/apt.log"; exit 1; }
    tail -2 "$work/apt.log"
    grep -q claude-workspace /home/claude/.bashrc
    [[ -x "$guard" && ! -e /usr/local/bin/claude-browser && ! -e /etc/claude-remote-desktop ]]
    ! dpkg -s xrdp >/dev/null 2>&1

    echo '== add components, keep user edits'
    echo '# mine' >>/home/claude/.bashrc
    cat "$work/resolv.conf" >/etc/resolv.conf  # Outside the workspace only for this test.
    bash "$src/work/linux/bootstrap.sh" --packages-only --proxy DIRECT --with desktop,ssh >"$work/apt.log" 2>&1 || { tail -40 "$work/apt.log"; exit 1; }
    python3 "$src/work/rebuild/guest/deploy.py" install --with desktop,ssh 2>/dev/null
    grep -q '^# mine' /home/claude/.bashrc
    python3 "$src/work/rebuild/guest/deploy.py" verify

    openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=test-ca -keyout "$work/ca.key" -out "$work/ca.crt" 2>/dev/null
    openssl req -newkey rsa:2048 -nodes -subj /CN=test -keyout "$work/tls.key" -out "$work/tls.csr" 2>/dev/null
    openssl x509 -req -in "$work/tls.csr" -CA "$work/ca.crt" -CAkey "$work/ca.key" -CAcreateserial -days 2 -out "$work/tls.crt" \
        -extfile <(echo 'subjectAltName=DNS:api.ipify.org,DNS:ipv4.icanhazip.com') 2>/dev/null
    cp "$work/ca.crt" /usr/local/share/ca-certificates/claude-e2e.crt
    update-ca-certificates >/dev/null 2>&1

    # The outer namespace plays Windows, the inner one plays the distribution.
    ip netns add e2e
    ip link add e2e-host type veth peer name eth0 netns e2e
    ip address add "$gateway/24" dev e2e-host
    ip link set e2e-host up
    ip -n e2e address add 172.31.9.2/24 dev eth0
    ip -n e2e link set eth0 up
    ip -n e2e link set lo up
    ip -n e2e route add default via "$gateway"
    echo 8.8.8.8 >"$work/reply"
    python3 "$src/work/tests/fake-proxy.py" "$gateway" "$work" &
    trap 'kill %1; ip netns delete e2e' EXIT
    sleep 1
    ip netns exec e2e bash "$0" inside "$work"
    exit
fi

work=$2
reply() { echo "$1" >"$work/reply"; }
expect() { # LABEL OPEN REASON LEASE
    local actual
    actual=$($guard status | python3 -c 'import json,sys; s=json.load(sys.stdin); print(s.get("open"), s.get("reason"), "elements" in s["kernel_lease"])')
    if [[ "$actual" == "$2 $3 $4" ]]; then echo "ok   $1"; else echo "FAIL $1: got '$actual', expected '$2 $3 $4'"; exit 1; fi
}
workspace() { claude-workspace "$1" "$gateway" "${@:2}"; }

echo '== guard'
$guard boot
expect 'closed after boot' False boot_or_policy_change False
workspace init >/dev/null
expect 'opens after verification' True verified True
workspace run claude-verify-network --offline >"$work/network.json" || true
python3 - "$work/network.json" <<'PY'
import json, sys
checks = json.load(open(sys.argv[1]))['checks']
checks.pop('proxy_fails_when_unavailable')  # The simulated proxy is available.
failed = [name for name, ok in checks.items() if not ok]
print('FAIL' if failed else 'ok  ', len(checks), 'isolation checks', failed or '')
sys.exit(bool(failed))
PY
ip netns exec claude-work python3 - <<'PY' &
import socket, time
s = socket.create_connection(('127.0.0.1', 3128)); s.settimeout(1); end = time.time() + 11
while time.time() < end:
    try:
        if s.recv(1) == b'': raise SystemExit('FAIL a single missed check closed the connection')
    except socket.timeout: pass
print('ok   connection survives a single missed check', flush=True)
PY
held=$!
sleep 1; reply hang
for _ in {1..60}; do sleep 0.2; if $guard status | grep -q check_unanswered; then break; fi; done
expect 'one missed check' True check_unanswered True
reply 8.8.8.8; sleep 6
expect 'recovers after one missed check' True verified True
wait "$held"
reply hang; sleep 16
expect 'closes on an outage' False egress_check_failed False
reply 8.8.8.8; sleep 18
expect 'reopens after three good checks' True verified True
reply 9.9.9.9; sleep 6
expect 'closes on a wrong address' False egress_check_failed False
reply 8.8.8.8
$guard close manual_close; sleep 12
expect 'stays closed after a manual close' False manual_close False
workspace init >/dev/null
expect 'resumes on request' True verified True

echo '== change the exit'
$guard set-exit 9.9.9.9
expect 'closed while unverified' False exit_changed False
if workspace init >/dev/null 2>&1; then echo 'FAIL the old address was accepted'; exit 1; fi
reply 9.9.9.9
workspace init >/dev/null
sleep 11
expect 'monitor follows the new address' True verified True
if $guard set-exit 10.0.0.1 2>/dev/null; then echo 'FAIL a private address was accepted'; exit 1; fi

echo '== remote desktop'
workspace run claude-remote-session >"$work/session.log" 2>&1 &
sleep 9
password=$(claude-remote-control credential)
runuser -u claude -- env HOME=/home/claude python3 "$src/work/tests/vnc-auth.py" "$password"
claude-remote-control ensure >/dev/null
claude-remote-control status | grep -q '"rdp": true' && echo 'ok   RDP transport starts'
claude-remote-control stop >/dev/null
runuser -u claude -- python3 -c 'import gi; gi.require_version("Gtk", "3.0"); print("ok   clipboard bridge dependencies")'

echo '== remove'
$guard remove
if nft list table inet claude_egress >/dev/null 2>&1; then echo 'FAIL the rules are still loaded'; exit 1; fi
sleep 6
if nft list table inet claude_egress >/dev/null 2>&1; then echo 'FAIL the monitor restored the rules'; exit 1; fi
echo 'ok   rules are gone before the distribution stops'

echo '== a broken pin keeps the network closed'
echo broken >/etc/claude-workspace/expected-egress-ip
$guard boot; sleep 6
expect 'unreadable pin' False boot_or_policy_change False
echo 'All guest tests passed.'
