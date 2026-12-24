#!/bin/bash
set -euo pipefail
pattern='^/opt/firefox/firefox --profile /home/claude/\.mozilla/claude-workspace( |$)'
mapfile -t pids < <(pgrep -u claude -f "$pattern" || true)
if ((${#pids[@]})); then
    kill -TERM "${pids[@]}"
    for attempt in {1..100}; do
        if ! pgrep -u claude -f "$pattern" >/dev/null; then exit 0; fi
        sleep 0.1
    done
    printf 'Firefox did not close cleanly; restart cancelled.\n' >&2
    exit 1
fi
