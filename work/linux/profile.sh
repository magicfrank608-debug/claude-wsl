export HTTP_PROXY=http://127.0.0.1:3128
export HTTPS_PROXY=http://127.0.0.1:3128
export http_proxy="$HTTP_PROXY"
export https_proxy="$HTTPS_PROXY"
export NO_PROXY=localhost,127.0.0.1
export no_proxy="$NO_PROXY"
unset ALL_PROXY all_proxy ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN
export PATH="$HOME/.local/bin:/opt/node/bin:/usr/local/bin:/usr/bin:/bin"
if [ -x /usr/local/bin/claude-browser ]; then export BROWSER=/usr/local/bin/claude-browser; fi
export DISPLAY=:0
export GALLIUM_DRIVER=d3d12
export WAYLAND_DISPLAY=wayland-0
export XDG_RUNTIME_DIR=/mnt/wslg/runtime-dir
export PULSE_SERVER=unix:/mnt/wslg/PulseServer
export LANG=C.UTF-8
export XMODIFIERS=@im=fcitx
export GTK_IM_MODULE=fcitx
export QT_IM_MODULE=fcitx
export DBUS_SESSION_BUS_ADDRESS=unix:path=/run/claude-workspace/input-method/bus
# UTC unless the owner chose a zone: echo Asia/Tokyo > /etc/claude-workspace/timezone
export TZ=Etc/UTC
if [ -r /etc/claude-workspace/timezone ]; then TZ=$(cat /etc/claude-workspace/timezone); fi
# fetch() ignores the proxy variables without this.
export NODE_USE_ENV_PROXY=1
export npm_config_proxy="$HTTP_PROXY"
export npm_config_https_proxy="$HTTPS_PROXY"
export npm_config_prefix="$HOME/.local"
export npm_config_cache="$HOME/.cache/npm"
