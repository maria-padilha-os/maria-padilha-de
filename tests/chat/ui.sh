#!/usr/bin/env bash
# Offscreen UI contract for the chat: a scripted fake backend drives a real
# Quickshell instance through success, timeout, queue and reconnect paths.
set -uo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
pass=0
fail=0
ok() { pass=$((pass + 1)); printf '  ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf '  FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '       %s\n' "$2"; }

qs_bin=$(command -v qs || true)
if [ -z "$qs_bin" ] || [ ! -d /usr/lib/qt6/qml/Quickshell ] || [ ! -d /usr/lib/qt6/qml/Caelestia ]; then
    printf '  skip %s\n' "Quickshell or the Caelestia plugin is not installed"
    printf '\n%d checks, %d failed\n' "$pass" "$fail"
    [ "$fail" -eq 0 ]
    exit
fi

tmp=$(mktemp -d)
shell_pid=""
cleanup() {
    "$qs_bin" -c chat-ui kill >/dev/null 2>&1 || true
    [ -n "$shell_pid" ] && kill "$shell_pid" >/dev/null 2>&1 || true
    chmod -R u+rwX "$tmp" 2>/dev/null || true
    rm -rf "$tmp"
}
trap cleanup EXIT

mkdir -p "$tmp/home" "$tmp/config" "$tmp/data" "$tmp/state" "$tmp/cache" "$tmp/runtime" "$tmp/config/quickshell"
chmod 700 "$tmp/runtime"
python3 "$root/tests/chat/prepare_shell.py" "$root/shell" "$tmp/shell"
ln -s "$tmp/shell" "$tmp/config/quickshell/chat-ui"
export HOME="$tmp/home"
export XDG_CONFIG_HOME="$tmp/config"
export XDG_DATA_HOME="$tmp/data"
export XDG_STATE_HOME="$tmp/state"
export XDG_CACHE_HOME="$tmp/cache"
export XDG_RUNTIME_DIR="$tmp/runtime"
export QT_QPA_PLATFORM=offscreen
export NO_COLOR=1
export PADILHA_DSH_BIN="$root/tests/chat/fake_backend.py"
export PADILHA_DSH_FIRST_REPLY_MS=700
export PADILHA_DSH_TURN_TIMEOUT_MS=4000
import_paths="$root/tests/performance/stubs"
if [ -d "$root/build/qml" ]; then import_paths="$root/build/qml:$import_paths"; fi
export QML2_IMPORT_PATH="$import_paths${QML2_IMPORT_PATH:+:$QML2_IMPORT_PATH}"

if [ -x "$root/bin/padilha-config" ]; then
    "$root/bin/padilha-config" compile --config "$root/share/init.lua" --out "$tmp/config/padilha/shell.json" --no-schema >/dev/null 2>&1 || true
fi

"$qs_bin" -c chat-ui -n >"$tmp/shell.log" 2>&1 &
shell_pid=$!
for _ in $(seq 1 200); do
    if "$qs_bin" -c chat-ui ipc show >/dev/null 2>&1; then break; fi
    if ! kill -0 "$shell_pid" 2>/dev/null; then
        bad "offscreen shell starts" "$(tail -20 "$tmp/shell.log")"
        exit 1
    fi
    sleep 0.1
done
if ! "$qs_bin" -c chat-ui ipc show >/dev/null 2>&1; then
    bad "offscreen shell starts" "$(tail -20 "$tmp/shell.log")"
    exit 1
fi
ok "offscreen shell starts"

"$qs_bin" -c chat-ui ipc call drawers open assistant >/dev/null 2>&1
sleep 1.5
state() { "$qs_bin" -c chat-ui ipc call assistant state 2>/dev/null; }
if state | grep -q '"ready":true'; then
    ok "fake backend reaches ready"
else
    bad "fake backend reaches ready" "$(state)"
fi

"$qs_bin" -c chat-ui ipc call assistant send "hello fake" >/dev/null 2>&1
for _ in $(seq 1 60); do
    sleep 0.1
    state | grep -q '"phase":"idle"' && break
done
if state | grep -q '"phase":"idle"' && state | grep -q '"messages":2'; then
    ok "a normal turn reaches idle with two messages"
else
    bad "a normal turn reaches idle with two messages" "$(state)"
fi

"$qs_bin" -c chat-ui ipc call assistant send "Please stall" >/dev/null 2>&1
for _ in $(seq 1 30); do
    sleep 0.1
    state | grep -q '"phase":"error"' && break
done
if state | grep -q '"phase":"error"' && state | grep -q 'did not start answering'; then
    ok "first-reply timeout produces a visible error"
else
    bad "first-reply timeout produces a visible error" "$(state)"
fi

"$qs_bin" -c chat-ui ipc call assistant queue "queued fake" >/dev/null 2>&1
if state | grep -q '"queue":1'; then
    ok "the queue accepts a message"
else
    bad "the queue accepts a message" "$(state)"
fi
"$qs_bin" -c chat-ui ipc call assistant send "drain queue" >/dev/null 2>&1
for _ in $(seq 1 60); do
    sleep 0.1
    state | grep -q '"queue":0' && state | grep -q '"phase":"idle"' && break
done
if state | grep -q '"queue":0'; then
    ok "the queued message drains after a turn"
else
    bad "the queued message drains after a turn" "$(state)"
fi

backend_pid=$(pgrep -f "$root/tests/chat/fake_backend.py" | head -1 || true)
if [ -n "$backend_pid" ]; then
    kill -9 "$backend_pid" 2>/dev/null || true
    sleep 0.5
    if state | grep -q '"phase":"reconnecting"'; then
        ok "a backend crash enters reconnecting"
    else
        bad "a backend crash enters reconnecting" "$(state)"
    fi
    for _ in $(seq 1 60); do
        sleep 0.1
        state | grep -q '"phase":"idle"' && break
    done
    if state | grep -q '"phase":"idle"' && state | grep -q '"ready":true'; then
        ok "the backend reconnects automatically"
    else
        bad "the backend reconnects automatically" "$(state)"
    fi
else
    bad "the fake backend process is visible"
fi

printf '\n%d checks, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
