#!/bin/bash
# Runs the GUI tests in a headless mutter on a private D-Bus session, so nothing opens on (or
# touches the clipboard of) the live desktop. Usage: tools/test-headless.sh [meson test args]
# Run it where meson and mutter are installed (the toolbox). BUILD defaults to /tmp/qbuild.
set -u
BUILD=${BUILD:-/tmp/qbuild}
SOCKET=quill-test-$$
# A runtime directory of its own, exported before the bus starts so the services it activates inherit it. With the
# live one, a second document portal mounts over /run/user/UID/doc and takes the live mount with it when it exits,
# and Flatpak apps stop opening.
XDG_RUNTIME_DIR=$(mktemp -d) || exit
export XDG_RUNTIME_DIR
trap 'rm -rf --one-file-system "$XDG_RUNTIME_DIR"' EXIT
dbus-run-session -- bash -c '
    unset DISPLAY WAYLAND_DISPLAY
    mutter --headless --wayland --no-x11 --virtual-monitor 1280x800 --wayland-display='"$SOCKET"' \
        >/tmp/'"$SOCKET"'.log 2>&1 &
    mutter_pid=$!
    for _ in $(seq 50); do [ -S "$XDG_RUNTIME_DIR/'"$SOCKET"'" ] && break; sleep 0.2; done
    export WAYLAND_DISPLAY='"$SOCKET"' GDK_BACKEND=wayland QUILL_HEADLESS=1 GTK_A11Y=none NO_AT_BRIDGE=1
    meson test -C '"$BUILD"' "$@"
    status=$?
    kill $mutter_pid 2>/dev/null
    exit $status
' _ "$@"
