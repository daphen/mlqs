#!/usr/bin/env bash
# Synthetic private inbox perf: fake accounts/mail, isolated HOME/runtime, offscreen
# window rendered by the real GPU through GL (needs DISPLAY for GLX; nothing is mapped).
# usage: test/inbox-perf.sh [runs]   (MLQS_UI_ROOT overrides the UI under test)
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d /tmp/mlqs-perf.XXXXXX)
trap 'rm -rf "$tmp"' EXIT
ui=${MLQS_UI_ROOT:-$repo/ui}
cp -R "$ui" "$tmp/ui"; chmod -R u+w "$tmp/ui"
cp "$ui/shell.qml" "$tmp/ui/MlqsWindow.qml"
cp "$repo/test/inbox-perf.qml" "$tmp/ui/shell.qml"
printf '\nMlqsWindow MlqsWindow.qml\n' >> "$tmp/ui/qmldir"
mkdir -m 700 "$tmp/runtime" "$tmp/home" "$tmp/bin"
printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/mlqs-daemon-ensure"; chmod +x "$tmp/bin/mlqs-daemon-ensure"
printf '#!/bin/sh\nexit 1\n' > "$tmp/bin/mlqs"; chmod +x "$tmp/bin/mlqs"
imports="$HOME/.local/share/qml:$tmp/ui/vendor${QML_IMPORT_PATH:+:$QML_IMPORT_PATH}"
for run in $(seq "${1:-1}"); do
    rm -rf "$tmp/home" && mkdir -m 700 "$tmp/home"
    env -u WAYLAND_DISPLAY HOME="$tmp/home" XDG_RUNTIME_DIR="$tmp/runtime" \
        PATH="$tmp/bin:$PATH" QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=rhi QSG_RHI_BACKEND=opengl QT_SCALE_FACTOR=${MLQS_PERF_SCALE:-1.75} \
        ${MLQS_PERF_TIMING:+QSG_RENDER_TIMING=1 QT_LOGGING_RULES=qt.scenegraph.time.renderloop=true} \
        QML_IMPORT_PATH="$imports" QML2_IMPORT_PATH="$imports" \
        timeout 120s dbus-run-session -- quickshell -p "$tmp/ui" > "$tmp/output.log" 2>&1 || { tail -30 "$tmp/output.log"; exit 1; }
    if grep -E 'FAIL|TypeError|ReferenceError|Error:' "$tmp/output.log"; then exit 1; fi
    grep -q 'PASS:' "$tmp/output.log" || { tail -30 "$tmp/output.log"; exit 1; }
    grep -o 'PERF.*' "$tmp/output.log" | sed "s/^/run$run /"
    cp "$tmp/output.log" "/tmp/mlqs-perf-last.log"
done
