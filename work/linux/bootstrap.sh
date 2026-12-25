#!/bin/bash
# Online installation into a fresh Ubuntu 24.04 WSL distribution, straight from a git clone.
set -euo pipefail
usage='Usage: bootstrap.sh EXPECTED_EGRESS_IP_FILE [HTTP_PROXY_URL]'
[[ "$EUID" == 0 ]] || { printf 'Run as root.\n' >&2; exit 1; }
pin_file=${1:?$usage}
proxy_url=${2:-}
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
rebuild=$here/../rebuild
[[ "$(. /etc/os-release; printf '%s' "$ID-$VERSION_ID")" == ubuntu-24.04 ]] ||
    { printf 'Ubuntu 24.04 is required.\n' >&2; exit 1; }
[[ -f "$pin_file" ]] || { printf '%s\n' "$usage" >&2; exit 1; }

# deploy.py accepts only a root-owned private file. A Windows drive cannot provide one.
private_pin=$(mktemp)
trap 'rm -f -- "$private_pin"' EXIT
tr -d '\r' <"$pin_file" >"$private_pin"

# Packages must not start services during installation.
install -m 0755 "$here/policy-rc.d" /usr/sbin/policy-rc.d
export DEBIAN_FRONTEND=noninteractive
apt_options=(-o Acquire::Languages=none -o Acquire::Retries=3)
if [[ -n "$proxy_url" ]]; then
    apt_options+=(-o "Acquire::http::Proxy=$proxy_url" -o "Acquire::https::Proxy=$proxy_url")
fi
apt-get "${apt_options[@]}" update
command -v python3 >/dev/null || apt-get "${apt_options[@]}" install -y --no-install-recommends python3
# The offline lock is the single package list. Vendor applications have their own installers.
mapfile -t packages < <(python3 - "$rebuild/base/base-lock.json" <<'PY'
import json, sys
for p in json.load(open(sys.argv[1]))['packages']:
    if p['media'] and not p['auto'] and p['url'].startswith('https://archive.ubuntu.com/'):
        print(p['name'])
PY
)
((${#packages[@]})) || { printf 'Could not read the package list.\n' >&2; exit 1; }
# These are present in the WSL seed or arrive as recommendations there.
packages+=(curl dbus-x11 file iproute2 procps)
apt-get "${apt_options[@]}" install -y --no-install-recommends "${packages[@]}"
python3 "$rebuild/guest/deploy.py" install --expected-ip-file "$private_pin"
printf 'Installed. Run "wsl --terminate" for this distribution, then start it with Claude-WSL.cmd.\n'
