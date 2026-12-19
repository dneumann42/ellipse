#!/bin/sh
# Run a desktop test on an isolated, software-rendered Wayland compositor.
set -eu
command -v weston >/dev/null 2>&1 || {
    echo "Headless desktop tests require Weston" >&2
    exit 1
}
runtime=$(mktemp -d)
weston_pid=
cleanup() {
    if [ -n "$weston_pid" ]; then
        kill "$weston_pid" 2>/dev/null || true
        wait "$weston_pid" 2>/dev/null || true
    fi
    rm -rf "$runtime"
}
trap cleanup EXIT
trap 'exit 1' INT TERM

unset DISPLAY WAYLAND_DISPLAY WAYLAND_SOCKET SWAYSOCK
export XDG_RUNTIME_DIR="$runtime" XDG_SESSION_TYPE=wayland
weston --backend=headless --renderer=pixman --no-config --idle-time=0 \
    --socket=ellipse-test --width=1280 --height=720 >"$runtime/weston.log" 2>&1 &
weston_pid=$!
attempt=0
while [ ! -S "$runtime/ellipse-test" ]; do
    if ! kill -0 "$weston_pid" 2>/dev/null || [ "$attempt" -ge 100 ]; then
        cat "$runtime/weston.log" >&2
        exit 1
    fi
    attempt=$((attempt + 1))
    sleep 0.05
done
export WAYLAND_DISPLAY=ellipse-test
"$@"
