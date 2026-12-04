#!/usr/bin/env python3
"""Copy the shell and replace Wayland layer surfaces with inert QML stubs."""
from __future__ import annotations

import shutil
import sys
from pathlib import Path

source = Path(sys.argv[1])
destination = Path(sys.argv[2])
shutil.copytree(source, destination)
for path in destination.rglob("*.qml"):
    text = path.read_text(encoding="utf-8")
    text = text.replace("import Quickshell.Wayland", "import Shadow.Wayland")
    text = text.replace("PanelWindow {", "StubPanelWindow {")
    lines = []
    for line in text.splitlines():
        stripped = line.strip()
        if stripped.startswith("WlrLayershell.") or stripped.startswith("WlrLayer."):
            continue
        if stripped in ("anchors.top: true", "anchors.bottom: true", "anchors.left: true", "anchors.right: true"):
            continue
        lines.append(line)
    text = "\n".join(lines) + "\n"
    if "StubPanelWindow" in text and "import Shadow.Wayland" not in text:
        lines = text.splitlines()
        for index, line in enumerate(lines):
            if line.startswith("import "):
                lines.insert(index, "import Shadow.Wayland")
                break
        text = "\n".join(lines) + "\n"
    path.write_text(text, encoding="utf-8")
(destination / "services" / "IdleInhibitor.qml").write_text(
    "pragma Singleton\n\nimport QtQuick\nimport Quickshell\n\nSingleton {\n    id: root\n    property bool enabled: false\n    property var enabledSince: null\n}\n",
    encoding="utf-8",
)
