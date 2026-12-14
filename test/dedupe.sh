#!/usr/bin/env bash
# Real daemon + real UIs, isolated runtime with no accounts: a second launch
# re-shows the running UI and exits; launcher probes never count as a UI.
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
if [ -z "${MLQS_DEDUPE_INNER:-}" ]; then
    tmp=$(mktemp -d /tmp/mlqs-dedupe.XXXXXX)
    trap 'rm -rf "$tmp"' EXIT
    (cd "$repo" && go build -o "$tmp/mlqs" .)
    ui=${MLQS_UI_ROOT:-$repo/ui}
    cp -R "$ui" "$tmp/raw"; cp -R "$ui" "$tmp/h"; chmod -R u+w "$tmp/raw" "$tmp/h"
    cp "$ui/shell.qml" "$tmp/h/MlqsWindow.qml"
    cp "$repo/test/dedupe-ui1.qml" "$tmp/h/shell.qml"
    printf '\nMlqsWindow MlqsWindow.qml\n' >> "$tmp/h/qmldir"
    mkdir -m 700 "$tmp/runtime" "$tmp/home" "$tmp/bin"
    printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/mlqs-daemon-ensure"; chmod +x "$tmp/bin/mlqs-daemon-ensure"
    imports="$HOME/.local/share/qml:$tmp/raw/vendor${QML_IMPORT_PATH:+:$QML_IMPORT_PATH}"
    env -u WAYLAND_DISPLAY -u DISPLAY MLQS_DEDUPE_INNER="$tmp" HOME="$tmp/home" \
        XDG_CONFIG_HOME="$tmp/home/.config" XDG_DATA_HOME="$tmp/home/.local/share" XDG_CACHE_HOME="$tmp/home/.cache" \
        XDG_RUNTIME_DIR="$tmp/runtime" PATH="$tmp/bin:$PATH" QT_QPA_PLATFORM=offscreen \
        QML_IMPORT_PATH="$imports" QML2_IMPORT_PATH="$imports" \
        timeout 90s dbus-run-session -- bash "$0"
    exit
fi
tmp=$MLQS_DEDUPE_INNER
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true' EXIT
fail() { echo "FAIL: $*"; for f in "$tmp"/*.log; do echo "== $f"; tail -15 "$f"; done; exit 1; }
summon() {  # launcher-style probe: prints the ack's window count
    python3 - <<'PY'
import json, os, socket
s = socket.socket(socket.AF_UNIX); s.settimeout(3)
s.connect(os.environ["XDG_RUNTIME_DIR"] + "/mlqs.sock")
s.sendall(b'{"type":"summonui"}\n')
buf = b""
while True:
    buf += s.recv(65536)
    for line in buf.splitlines():
        try: e = json.loads(line)
        except ValueError: continue
        if e.get("type") == "summonack": print(e["clients"]); raise SystemExit
PY
}
hold_probe() {  # an open launcher connection while a UI starts
    python3 -c 'import os,socket,time; s=socket.socket(socket.AF_UNIX); s.connect(os.environ["XDG_RUNTIME_DIR"]+"/mlqs.sock"); s.sendall(b"{\"type\":\"ping\"}\n"); time.sleep(4)' &
    pids+=($!)
}
raw() { exec quickshell -p "$tmp/raw" > "$tmp/$1.log" 2>&1; }
alive() { kill -0 "$1" 2>/dev/null; }

"$tmp/mlqs" > "$tmp/daemon.log" 2>&1 & pids+=($!)
for _ in $(seq 50); do [ -S "$XDG_RUNTIME_DIR/mlqs.sock" ] && break; sleep 0.1; done

# 1. warm UI with a draft is hidden; a second manual launch (with a probe open) re-shows it and exits
quickshell -p "$tmp/h" > "$tmp/warm.log" 2>&1 & warm=$!; pids+=($warm)
for _ in $(seq 100); do grep -q READY "$tmp/warm.log" && break; sleep 0.1; done
grep -q READY "$tmp/warm.log" || fail "warm UI never got ready"
hold_probe
timeout 10s bash -c "$(declare -f raw); tmp=$tmp; raw second" || fail "second launch did not exit (rc $?)"
for _ in $(seq 40); do alive $warm || break; sleep 0.1; done
grep -q 'PASS:' "$tmp/warm.log" || fail "warm UI was not re-shown with its draft"

# 2. cold start while a launcher probe is connected: the UI stays and is counted
hold_probe
raw cold & cold=$!; pids+=($cold)
sleep 3
alive $cold || fail "cold UI quit because of a launcher probe"
[ "$(summon)" = 1 ] || fail "launcher does not see the zero-account cold UI"
kill $cold; wait $cold 2>/dev/null || true

# 3. two manual launches at once: exactly one survives
raw a & a=$!; raw b & b=$!; pids+=($a $b)
sleep 4
n=0; alive $a && n=$((n+1)); alive $b && n=$((n+1))
[ $n = 1 ] || fail "$n UIs survived simultaneous launch"
[ "$(summon)" = 1 ] || fail "launcher count wrong after simultaneous launch"
if grep -E 'TypeError|ReferenceError|Error:' "$tmp"/*.log; then fail "QML errors"; fi
echo "PASS: second launch re-shows warm UI with draft, probes not counted, cold fallback kept, one of two simultaneous launches survives"
