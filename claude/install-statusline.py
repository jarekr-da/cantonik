#!/usr/bin/env python3
"""Point ~/.claude/settings.json's statusLine at ~/.claude/statusline.sh, keeping every other setting."""
import json, os

path = os.path.expanduser("~/.claude/settings.json")
try:
    with open(path) as f:
        settings = json.load(f)
except FileNotFoundError:
    settings = {}
settings["statusLine"] = {"type": "command", "command": os.path.expanduser("~/.claude/statusline.sh")}
os.makedirs(os.path.dirname(path), exist_ok=True)
with open(path, "w") as f:
    json.dump(settings, f, indent=2)
    f.write("\n")
