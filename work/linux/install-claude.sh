#!/bin/bash
set -euo pipefail
source /etc/claude-workspace/profile.sh
[[ "$EUID" != 0 ]] || { printf 'Claude must be installed as the workspace user.\n' >&2; exit 1; }
installer=$(mktemp /tmp/claude-install.XXXXXX)
retry_dir=$(mktemp -d /tmp/claude-download.XXXXXX)
trap 'rm -f -- "$installer" "$retry_dir/curl"; rmdir "$retry_dir"' EXIT
curl --fail --location --silent --show-error --retry 3 --retry-all-errors --connect-timeout 15 --max-time 180 \
    https://claude.ai/install.sh -o "$installer"
ln -s /usr/local/bin/claude-retry-curl "$retry_dir/curl"
PATH="$retry_dir:$PATH" bash "$installer" stable
"$HOME/.local/bin/claude" --version
