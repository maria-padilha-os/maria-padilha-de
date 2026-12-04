#!/usr/bin/env bash
# Offscreen UI contract for the chat: a scripted fake backend drives a real
# Quickshell instance through success, scroll, queue, message actions,
# questions, timeout, accessibility and reconnect paths.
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
export PADILHA_CHAT_TEST=1
export PADILHA_DSH_BIN="$root/tests/chat/fake_backend.py"
export PADILHA_DSH_FIRST_REPLY_MS=700
export PADILHA_DSH_TURN_TIMEOUT_MS=4000
export PADILHA_FAKE_HISTORY=20
cp -a "$root/tests/performance/stubs" "$tmp/stubs"
python3 - "$tmp/stubs/Shadow/Wayland/StubPanelWindow.qml" <<'PY_STUB'
from pathlib import Path
import sys
p = Path(sys.argv[1])
text = p.read_text(encoding="utf-8")
text = text.replace("    id: window\n", "    id: window\n\n    width: 1920\n    height: 1080\n", 1)
p.write_text(text, encoding="utf-8")
PY_STUB
import_paths="$tmp/stubs"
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
state() { "$qs_bin" -c chat-ui ipc call chatTest state 2>/dev/null; }
json_get() {
    /usr/bin/python3 -c 'import json,sys; d=json.load(sys.stdin); print(eval(sys.argv[1], {"d": d, "len": len}, {}))' "$1"
}
wait_for() {
    local filter=$1
    for _ in $(seq 1 80); do
        state | grep -Fq -- "$filter" && return 0
        sleep 0.1
    done
    return 1
}

if state | grep -q '"ready":true' && [ "$(state | json_get 'd["messages"]')" = "20" ]; then
    ok "fake history reaches the UI"
else
    bad "fake history reaches the UI" "$(state)"
fi

if [ "$(state | json_get 'd["accessibility"]["conversation"]')" != "" ] && [ "$(state | json_get 'd["accessibility"]["composer"]')" != "" ] && [ "$(state | json_get 'd["accessibility"]["status"]')" != "" ]; then
    ok "conversation, composer and status expose accessible names"
else
    bad "conversation, composer and status expose accessible names" "$(state)"
fi

"$qs_bin" -c chat-ui ipc call chatTest top >/dev/null 2>&1
sleep 0.4
if [ "$(state | json_get 'd["transcript"]["viewport"]')" -le 0 ]; then
    ok "scroll checks skipped (offscreen viewport is zero)"
else
    if [ "$(state | json_get 'd["transcript"]["atTop"]')" = "True" ]; then
        ok "the transcript can be pinned to the top"
    else
        bad "the transcript can be pinned to the top" "$(state)"
    fi
    "$qs_bin" -c chat-ui ipc call chatTest jump >/dev/null 2>&1
    sleep 0.7
    if [ "$(state | json_get 'd["transcript"]["atTop"]')" = "False" ]; then
        ok "jump-to-end leaves the top"
    else
        bad "jump-to-end leaves the top" "$(state)"
    fi
fi

"$qs_bin" -c chat-ui ipc call assistant send "hello fake" >/dev/null 2>&1
if wait_for '"phase":"idle"' && [ "$(state | json_get 'd["messages"]')" = "22" ]; then
    ok "a normal turn reaches idle with two new messages"
else
    bad "a normal turn reaches idle with two new messages" "$(state)"
fi

"$qs_bin" -c chat-ui ipc call chatTest actionOpen 20 >/dev/null 2>&1
"$qs_bin" -c chat-ui ipc call chatTest action edit >/dev/null 2>&1
sleep 0.2
if [ "$(state | json_get 'd["composer"]')" = "hello fake" ]; then
    ok "a user message can be loaded back into the composer"
else
    bad "a user message can be loaded back into the composer" "$(state)"
fi
"$qs_bin" -c chat-ui ipc call chatTest composerText "" >/dev/null 2>&1
"$qs_bin" -c chat-ui ipc call chatTest actionOpen 21 >/dev/null 2>&1
"$qs_bin" -c chat-ui ipc call chatTest action delete >/dev/null 2>&1
sleep 0.2
if [ "$(state | json_get 'd["messages"]')" = "21" ]; then
    ok "a message can be deleted from the view"
else
    bad "a message can be deleted from the view" "$(state)"
fi

"$qs_bin" -c chat-ui ipc call chatTest queuePush "A" >/dev/null 2>&1
"$qs_bin" -c chat-ui ipc call chatTest queuePush "B" >/dev/null 2>&1
"$qs_bin" -c chat-ui ipc call chatTest queuePush "C" >/dev/null 2>&1
"$qs_bin" -c chat-ui ipc call chatTest queueMove 0 1 >/dev/null 2>&1
"$qs_bin" -c chat-ui ipc call chatTest queueEdit 1 "A2" >/dev/null 2>&1
"$qs_bin" -c chat-ui ipc call chatTest queueRemove 0 >/dev/null 2>&1
if [ "$(state | json_get 'd["queue"]')" = "['A2', 'C']" ]; then
    ok "queue reorder, edit and remove keep the expected order"
else
    bad "queue reorder, edit and remove keep the expected order" "$(state)"
fi
"$qs_bin" -c chat-ui ipc call chatTest queueSend 0 >/dev/null 2>&1
if wait_for '"queue":[]' && wait_for '"phase":"idle"'; then
    ok "a selected queued message sends and drains the rest"
else
    bad "a selected queued message sends and drains the rest" "$(state)"
fi

"$qs_bin" -c chat-ui ipc call chatTest send "ask me" >/dev/null 2>&1
if wait_for '"phase":"awaiting"'; then
    if [ "$(state | json_get 'd["question"]')" = "Qual opção?" ] && [ "$(state | json_get 'len(d["options"])')" = "2" ]; then
        ok "a question exposes its text and options"
    else
        bad "a question exposes its text and options" "$(state)"
    fi
else
    bad "a question exposes its text and options" "$(state)"
fi
"$qs_bin" -c chat-ui ipc call chatTest send "1" >/dev/null 2>&1
if wait_for '"phase":"idle"' && [ "$(state | json_get 'd["question"]')" = "" ]; then
    ok "answering clears the pending question"
else
    bad "answering clears the pending question" "$(state)"
fi

"$qs_bin" -c chat-ui ipc call chatTest top >/dev/null 2>&1
sleep 0.3
"$qs_bin" -c chat-ui ipc call chatTest send "slow answer" >/dev/null 2>&1
sleep 0.35
if [ "$(state | json_get 'd["transcript"]["viewport"]')" -le 0 ]; then
    ok "stream-scroll checks skipped (offscreen viewport is zero)"
    wait_for '"phase":"idle"'
else
    if [ "$(state | json_get 'd["transcript"]["follow"]')" = "False" ] && [ "$(state | json_get 'd["transcript"]["atTop"]')" = "True" ]; then
        ok "streamed text does not pull the viewport down"
    else
        bad "streamed text does not pull the viewport down" "$(state)"
    fi
    wait_for '"phase":"idle"'
    if [ "$(state | json_get 'd["transcript"]["atTop"]')" = "True" ]; then
        ok "the transcript stays put after streaming"
    else
        bad "the transcript stays put after streaming" "$(state)"
    fi
fi

"$qs_bin" -c chat-ui ipc call chatTest send "Please stall" >/dev/null 2>&1
if wait_for '"phase":"error"'; then
    if [ "$(state | json_get 'd["error"]')" != "" ]; then
        ok "first-reply timeout produces a visible error"
    else
        bad "first-reply timeout produces a visible error" "$(state)"
    fi
else
    bad "first-reply timeout produces a visible error" "$(state)"
fi

backend_pid=$(pgrep -f "$root/tests/chat/fake_backend.py" | head -1 || true)
if [ -n "$backend_pid" ]; then
    kill -9 "$backend_pid" 2>/dev/null || true
    if wait_for '"phase":"reconnecting"'; then
        ok "a backend crash enters reconnecting"
    else
        bad "a backend crash enters reconnecting" "$(state)"
    fi
    if wait_for '"phase":"idle"' && state | grep -q '"ready":true'; then
        ok "the backend reconnects automatically"
    else
        bad "the backend reconnects automatically" "$(state)"
    fi
else
    bad "the fake backend process is visible"
fi

printf '\n%d checks, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
