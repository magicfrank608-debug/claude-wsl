#!/bin/bash
# claude-install-tools node|firefox [--update]
set -euo pipefail
source /etc/claude-workspace/profile.sh
[[ "$EUID" == 0 ]] || exit 1
tool=${1:?Expected node or firefox}
update=${2:-}
download_dir=/var/cache/claude-workspace
install -d -m 0700 "$download_dir"
fetch() { curl --fail --location --silent --show-error --connect-timeout 15 "$@"; }

# Unpack next to the running version, test it, then swap, so a failure keeps the old one.
replace() { # DIRECTORY ARCHIVE PROGRAM
    local next=$1.new
    rm -rf -- "$next"
    install -d -m 0755 "$next"
    tar -xf "$2" --strip-components=1 -C "$next"
    "$next/$3" --version
    rm -rf -- "$1.old"
    if [[ -e "$1" ]]; then mv -T -- "$1" "$1.old"; fi
    mv -T -- "$next" "$1"
    rm -rf -- "$1.old" "$2"
}

case "$tool" in
node)
    if [[ -x /opt/node/bin/node && "$update" != --update ]]; then /opt/node/bin/node --version; exit 0; fi
    base=https://nodejs.org/dist/latest-v22.x
    fetch --retry 3 --retry-all-errors --max-time 180 "$base/SHASUMS256.txt" -o "$download_dir/SHASUMS256.txt"
    read -r digest file < <(awk '$2 ~ /^node-v22\.[0-9]+\.[0-9]+-linux-x64\.tar\.xz$/ {print $1, $2; exit}' "$download_dir/SHASUMS256.txt")
    [[ "$digest" =~ ^[0-9a-f]{64}$ ]]
    if [[ -x /opt/node/bin/node && "node-$(/opt/node/bin/node --version)-linux-x64.tar.xz" == "$file" ]]; then
        printf 'Node.js is current: %s\n' "$(/opt/node/bin/node --version)"
        exit 0
    fi
    fetch --retry 3 --retry-all-errors --max-time 600 "$base/$file" -o "$download_dir/node.tar.xz"
    printf '%s  %s\n' "$digest" "$download_dir/node.tar.xz" | sha256sum --check --status
    replace /opt/node "$download_dir/node.tar.xz" bin/node
    ;;
firefox)
    if [[ -x /opt/firefox/firefox && "$update" != --update ]]; then exit 0; fi
    url='https://download.mozilla.org/?product=firefox-latest-ssl&os=linux64&lang=en-US'
    if [[ -x /opt/firefox/firefox ]]; then
        latest=$(curl --silent --show-error --connect-timeout 15 --max-time 60 -o /dev/null -w '%{redirect_url}' "$url" |
            sed -n 's#.*/releases/\([0-9.]*\)/.*#\1#p')
        [[ -n "$latest" ]] || { printf 'Could not read the latest Firefox version.\n' >&2; exit 1; }
        if [[ "$(/opt/firefox/firefox --version)" == "Mozilla Firefox $latest" ]]; then
            printf 'Firefox is current: %s\n' "$latest"
            exit 0
        fi
        if pgrep -f '^/opt/firefox/firefox' >/dev/null; then printf 'Close Firefox before updating it.\n' >&2; exit 1; fi
    fi
    downloaded=false
    for attempt in {1..4}; do
        if fetch --continue-at - --max-time 900 "$url" -o "$download_dir/firefox.tar"; then downloaded=true; break; fi
        printf 'Firefox transfer interrupted; retrying from the last received byte.\n' >&2
        sleep 3
    done
    [[ "$downloaded" == true ]] || exit 1
    tar -tf "$download_dir/firefox.tar" >/dev/null || { rm -f -- "$download_dir/firefox.tar"; exit 1; }
    replace /opt/firefox "$download_dir/firefox.tar" firefox
    ;;
*) printf 'Expected node or firefox.\n' >&2; exit 2 ;;
esac
