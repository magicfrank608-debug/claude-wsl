#!/bin/bash
set -euo pipefail
[[ "$EUID" != 0 ]] || exit 1
[[ "$(readlink /proc/self/ns/net)" == "$(cat /run/claude-workspace/netns-id)" ]] || exit 1
profile="$HOME/.mozilla/claude-headless-check"
url=${1:-https://api.ipify.org?format=json}
output=${2:-$HOME/browser-egress.png}
install -d -m 0700 "$profile"
cp "$HOME/.mozilla/claude-workspace/user.js" "$profile/user.js"
timeout 90 /opt/firefox/firefox --headless --profile "$profile" \
    --window-size 1280,800 --screenshot "$output" "$url"
test -s "$output"
printf 'Isolated Firefox egress screenshot saved.\n'
