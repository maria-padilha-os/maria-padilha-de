#!/usr/bin/env python3
"""Scripted JSON-lines backend for the offscreen chat UI test."""
from __future__ import annotations

import json
import sys
import time

SESSION = "fake-session"


def emit(payload: dict) -> None:
    sys.stdout.write(json.dumps(payload) + "\n")
    sys.stdout.flush()


def ready() -> None:
    emit({
        "type": "ready",
        "backend": "fake",
        "models": [{"id": "fake", "name": "Fake model"}],
        "roots": [],
        "history": [],
        "historyBefore": 0,
        "historyTotal": 0,
        "sessionId": SESSION,
        "sessionTitle": "Fake session",
        "sessionOwned": False,
        "sessions": [{"id": SESSION, "title": "Fake session", "updated": int(time.time() * 1000), "owned": False}],
        "defaultSessionId": SESSION,
        "context": {"tokens": 0, "window": 8000, "usage": {}},
        "reasoningEffort": "",
    })


ready()
for raw in sys.stdin:
    try:
        request = json.loads(raw)
    except ValueError:
        continue
    if not isinstance(request, dict):
        continue
    command = request.get("cmd")
    if command == "subagents":
        emit({"type": "subagents", "parent": request.get("parent", ""), "agents": []})
    elif command == "list":
        emit({"type": "sessions", "sessions": [{"id": SESSION, "title": "Fake session", "updated": int(time.time() * 1000), "owned": False}]})
    elif command == "load":
        emit({
            "type": "history",
            "sessionId": SESSION,
            "sessionTitle": "Fake session",
            "sessionOwned": False,
            "history": [],
            "historyBefore": 0,
            "historyTotal": 0,
            "context": {"tokens": 0, "window": 8000, "usage": {}},
            "reasoningEffort": "",
        })
    elif command == "new_chat":
        emit({"type": "new", "sessionId": SESSION, "sessionTitle": "", "sessionOwned": False})
    elif command == "chat":
        text = str(request.get("text") or "")
        request_id = request.get("id")
        if "stall" in text.lower():
            continue
        time.sleep(0.15)
        emit({"type": "activity", "id": request_id, "text": "Thinking…"})
        time.sleep(0.15)
        emit({"type": "assistant", "id": request_id, "text": "Resposta falsa: " + text})
        emit({"type": "done", "id": request_id, "text": "Resposta falsa: " + text, "stop": "complete"})
    elif command == "cancel":
        emit({"type": "done", "id": request.get("id"), "text": "", "stop": "cancelled"})
    elif command in ("shutdown", "quit"):
        break
