#!/bin/bash
set -euo pipefail
[[ "$EUID" == 0 ]] || exit 1
source_dir=${1:?Source files directory required}
proxy_url=${2:?Dedicated proxy URL required}
expected_ip_file=${3:-/etc/claude-workspace/expected-egress-ip}
# The public release uses the same guard template as the offline installer.
# Validate the site input before changing packages or system files.
expected_ip=$(python3 - "$expected_ip_file" <<'PY'
import ipaddress, pathlib, sys
path = pathlib.Path(sys.argv[1])
if not path.is_file():
    sys.exit("Supply the expected public egress IPv4 in the third argument (a private file).")
value = ipaddress.IPv4Address(path.read_text().strip())
if not value.is_global:
    sys.exit("Expected a public IPv4.")
print(value)
PY
)
install -m 0755 "$source_dir/policy-rc.d" /usr/sbin/policy-rc.d
install -m 0644 "$source_dir/ubuntu.sources" /etc/apt/sources.list.d/ubuntu.sources
export DEBIAN_FRONTEND=noninteractive
apt_options=(-o "Acquire::http::Proxy=$proxy_url" -o "Acquire::https::Proxy=$proxy_url"
             -o 'Acquire::Languages=none' -o 'Acquire::Retries=3'
             -o 'Acquire::http::Timeout=20' -o 'Acquire::https::Timeout=20')
apt-get "${apt_options[@]}" update
apt-get "${apt_options[@]}" install -y --no-install-recommends \
    nftables socat dnscrypt-proxy curl ca-certificates git python3 python3-venv \
    xz-utils bzip2 jq procps libgtk-3-0t64 libdbus-glib-1-2 libasound2t64 \
    libxt6 libx11-xcb1 libxcb-shm0 libxcb1 libxcomposite1 libxdamage1 \
    libxrandr2 libgbm1 libdrm2 libnss3 libxss1 libxtst6 fonts-noto-core fonts-noto-cjk \
    dbus-x11 fcitx5 fcitx5-pinyin fcitx5-frontend-gtk3 fcitx5-config-qt \
    ffmpeg libavcodec-extra60 thunar evince ristretto mousepad mpv \
    xdg-utils desktop-file-utils file
if ! id claude >/dev/null 2>&1; then
    useradd --create-home --shell /usr/local/bin/workspace-login claude
fi
if ! id claude-egress >/dev/null 2>&1; then
    useradd --system --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin claude-egress
fi
passwd --lock claude >/dev/null
install -d -m 0755 /etc/claude-workspace /etc/netns/claude-work
for file in profile.sh dnscrypt-proxy.toml network.nft; do
    install -m 0644 "$source_dir/$file" "/etc/claude-workspace/$file"
done
install -m 0755 "$source_dir/workspace-manager" /usr/local/sbin/claude-workspace
install -m 0600 /dev/null /etc/claude-workspace/expected-egress-ip
printf '%s\n' "$expected_ip" > /etc/claude-workspace/expected-egress-ip
guard_stage=$(mktemp /usr/local/sbin/.guard.XXXXXXXX)
sed "s/@@EXPECTED_EGRESS_IPV4@@/$expected_ip/g" "$source_dir/claude-egress-guard" > "$guard_stage"
chmod 0755 "$guard_stage"
mv -fT "$guard_stage" /usr/local/sbin/claude-egress-guard
install -m 0755 "$source_dir/workspace-login" /usr/local/bin/workspace-login
install -m 0755 "$source_dir/claude-browser" /usr/local/bin/claude-browser
install -m 0755 "$source_dir/claude-input-method" /usr/local/bin/claude-input-method
install -m 0755 "$source_dir/claude-input-method-settings" /usr/local/bin/claude-input-method-settings
install -m 0755 "$source_dir/xdg-open" /usr/local/bin/xdg-open
install -m 0755 "$source_dir/claude-open-file" /usr/local/bin/claude-open-file
install -m 0755 "$source_dir/claude-files" /usr/local/bin/claude-files
install -m 0755 "$source_dir/register-file-handlers" /usr/local/bin/claude-register-file-handlers
install -m 0755 "$source_dir/install-tools.sh" /usr/local/sbin/claude-install-tools
install -m 0755 "$source_dir/install-claude.sh" /usr/local/bin/claude-install-user
install -m 0755 "$source_dir/retry-curl" /usr/local/bin/claude-retry-curl
install -m 0755 "$source_dir/verify-network.py" /usr/local/bin/claude-verify-network
install -m 0644 "$source_dir/wsl.conf" /etc/wsl.conf
if [[ -L /etc/resolv.conf ]]; then unlink /etc/resolv.conf; fi
install -m 0644 "$source_dir/resolv.conf" /etc/resolv.conf
install -m 0644 "$source_dir/resolv.conf" /etc/netns/claude-work/resolv.conf
install -m 0644 "$source_dir/nsswitch.conf" /etc/nsswitch.conf
install -m 0644 "$source_dir/apt-proxy.conf" /etc/apt/apt.conf.d/99claude-workspace-proxy
install -d -o claude -g claude -m 0700 /home/claude/.claude /home/claude/.mozilla \
    /home/claude/.mozilla/claude-workspace /home/claude/projects
install -o claude -g claude -m 0644 "$source_dir/bashrc" /home/claude/.bashrc
install -o claude -g claude -m 0644 "$source_dir/bash-profile" /home/claude/.bash_profile
install -o claude -g claude -m 0600 "$source_dir/settings.json" /home/claude/.claude/settings.json
install -o claude -g claude -m 0600 "$source_dir/firefox-prefs.js" /home/claude/.mozilla/claude-workspace/user.js
install -d -o claude -g claude -m 0700 /home/claude/.config/fcitx5
install -o claude -g claude -m 0600 "$source_dir/fcitx5-profile" /home/claude/.config/fcitx5/profile
install -o claude -g claude -m 0600 "$source_dir/fcitx5-config" /home/claude/.config/fcitx5/config
install -d -o claude -g claude -m 0700 /home/claude/.local/share/applications /home/claude/.local/share/dbus-1/services /home/claude/.config/mpv /home/claude/Downloads
for file in claude-local-viewer.desktop claude-files.desktop claude-firefox.desktop; do
    install -o claude -g claude -m 0644 "$source_dir/$file" "/home/claude/.local/share/applications/$file"
done
install -o claude -g claude -m 0644 "$source_dir/workspace-filemanager.service" /home/claude/.local/share/dbus-1/services/org.freedesktop.FileManager1.service
install -o claude -g claude -m 0644 "$source_dir/mpv.conf" /home/claude/.config/mpv/mpv.conf
runuser -u claude -- /usr/local/bin/claude-register-file-handlers
git config --file /home/claude/.gitconfig http.proxy http://127.0.0.1:3128
git config --file /home/claude/.gitconfig url.https://github.com/.insteadOf git@github.com:
git config --file /home/claude/.gitconfig --add url.https://github.com/.insteadOf ssh://git@github.com/
chown claude:claude /home/claude/.gitconfig
printf 'Base packages and dedicated distro configuration installed.\n'
