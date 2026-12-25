#!/bin/bash
set -euo pipefail
source /etc/claude-workspace/profile.sh
[[ "$EUID" == 0 ]] || exit 1
install -d -m 0755 /opt/node
install -d -m 0700 /var/cache/claude-workspace
download_dir=/var/cache/claude-workspace
if [[ ! -x /opt/node/bin/node ]]; then
curl --fail --location --silent --show-error --retry 3 --retry-all-errors --connect-timeout 15 --max-time 180 \
    https://nodejs.org/dist/latest-v22.x/SHASUMS256.txt -o "$download_dir/SHASUMS256.txt"
node_file=$(awk '$2 ~ /^node-v22\..*-linux-x64\.tar\.xz$/ {print $2}' "$download_dir/SHASUMS256.txt")
[[ "$node_file" =~ ^node-v22\.[0-9]+\.[0-9]+-linux-x64\.tar\.xz$ ]]
curl --fail --location --silent --show-error --retry 3 --retry-all-errors --connect-timeout 15 --max-time 600 \
    "https://nodejs.org/dist/latest-v22.x/$node_file" -o "$download_dir/node.tar.xz"
node_digest=$(awk -v filename="$node_file" '$2 == filename {print $1}' "$download_dir/SHASUMS256.txt")
printf '%s  %s\n' "$node_digest" "$download_dir/node.tar.xz" | sha256sum --check --status
tar -xJf "$download_dir/node.tar.xz" --strip-components=1 -C /opt/node
rm -f -- "$download_dir/SHASUMS256.txt" "$download_dir/node.tar.xz"
fi
/opt/node/bin/node --version
# Firefox belongs to the gui component.
[[ -x /usr/local/bin/claude-browser && ! -x /opt/firefox/firefox ]] || exit 0
install -d -m 0755 /opt/firefox
downloaded=false
for attempt in {1..4}; do
    if curl --fail --location --silent --show-error --continue-at - --connect-timeout 15 --max-time 900 \
        'https://download.mozilla.org/?product=firefox-latest-ssl&os=linux64&lang=en-US' \
        -o "$download_dir/firefox.tar"; then
        downloaded=true
        break
    fi
    printf 'Firefox transfer interrupted; retrying from the last received byte.\n' >&2
    sleep 3
done
[[ "$downloaded" == true ]] || exit 1
tar -tf "$download_dir/firefox.tar" >/dev/null
tar -xf "$download_dir/firefox.tar" --strip-components=1 -C /opt/firefox
rm -f -- "$download_dir/firefox.tar"
/opt/firefox/firefox --version
