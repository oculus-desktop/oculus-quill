#!/bin/bash
# Starts Quill in a headless mutter on a private D-Bus session with the accessibility bus running,
# opens a document, and inspects the accessibility tree (tools/a11y-check.py).
# Usage: tools/a11y-check.sh [document]   (run in the toolbox; BUILD defaults to /tmp/qbuild)
set -u
BUILD=${BUILD:-/tmp/qbuild}
HERE=$(cd "$(dirname "$0")" && pwd)
DOC=${1:-$HERE/../engine/tests/corpus/footnotes-links.docx}
SOCKET=quill-a11y-$$
exec dbus-run-session -- bash -c '
    unset DISPLAY WAYLAND_DISPLAY GTK_A11Y NO_AT_BRIDGE
    mutter --headless --wayland --no-x11 --virtual-monitor 1280x800 --wayland-display='"$SOCKET"' \
        >/tmp/'"$SOCKET"'.log 2>&1 &
    mutter_pid=$!
    for _ in $(seq 50); do [ -S "$XDG_RUNTIME_DIR/'"$SOCKET"'" ] && break; sleep 0.2; done
    /usr/libexec/at-spi-bus-launcher --launch-immediately >/tmp/'"$SOCKET"'-atspi.log 2>&1 &
    /usr/libexec/at-spi2-registryd >/tmp/'"$SOCKET"'-registry.log 2>&1 &
    sleep 1
    export WAYLAND_DISPLAY='"$SOCKET"' GDK_BACKEND=wayland QUILL_HEADLESS=1 GSETTINGS_SCHEMA_DIR='"$BUILD"'/data
    '"$BUILD"'/com.oculusdesktop.quill "'"$DOC"'" >/tmp/'"$SOCKET"'-quill.log 2>&1 &
    quill_pid=$!
    python3 '"$HERE"'/a11y-check.py ${A11Y_ARGS:-}
    status=$?
    kill $quill_pid $mutter_pid 2>/dev/null
    exit $status
'
