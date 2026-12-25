#!/bin/bash
# Plays wsl.exe for setup-resume.sh. The distribution is a privileged container of the real Ubuntu
# WSL image, so Setup.ps1 and the guest scripts run unchanged. FAKE_WSL is the state directory.
set -uo pipefail
box=${FAKE_WSL##*/}
exists() { docker container inspect "$box" >/dev/null 2>&1; }
boot() {
    docker start "$box" >/dev/null || return
    # Docker mounts this file. WSL writes it at every start, unless wsl.conf forbids that.
    docker exec "$box" bash -c 'cp /etc/resolv.conf /tmp/r; umount /etc/resolv.conf 2>/dev/null
        grep -qs "^generateResolvConf=false" /etc/wsl.conf || { rm -f /etc/resolv.conf; cat /tmp/r >/etc/resolv.conf; }'
}
running() { [[ "$(docker container inspect -f '{{.State.Running}}' "$box" 2>/dev/null)" == true ]]; }
echo "$*" >>"$FAKE_WSL/calls"
case "$1" in
    --version) echo 'WSL version: 2.6.1.0' ;;
    --list) if [[ " $* " == *' --running '* ]]; then running; else exists; fi && echo Claude-WSL; exit 0 ;;
    --import) # NAME DIRECTORY IMAGE --version 2. FAKE_WSL/break-import plays an interrupted import.
        [[ "$2" == Claude-WSL ]] && ! exists || exit 1
        mkdir -p "$3"; echo disk >"$3/ext4.vhdx"
        [[ ! -e "$FAKE_WSL/break-import" ]] || exit 1
        docker create --name "$box" --privileged "$FAKE_WSL_IMAGE" sleep infinity >/dev/null && echo "$3" >"$FAKE_WSL/directory" ;;
    --terminate) docker stop -t 0 "$box" >/dev/null ;;
    --shutdown) if exists; then docker stop -t 0 "$box" >/dev/null; fi ;;
    --unregister) docker rm -f "$box" >/dev/null && rm -f "$(cat "$FAKE_WSL/directory")/ext4.vhdx" ;;
    -d) # NAME -u USER --exec COMMAND...
        [[ "$2 $3 $5" == 'Claude-WSL -u --exec' ]] || exit 1
        [[ ! -e "$FAKE_WSL/break-start" ]] || { echo 'Wsl/Service/CreateInstance/E_FAIL' >&2; exit 255; }
        running || boot || exit 255
        exec docker exec -i -u "$4" "$box" "${@:6}" ;;
    *) exit 1 ;;
esac
