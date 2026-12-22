#!/usr/bin/env python3
"""Writes the overlay pass's shader: the template with the game's own functions put in from the installed game.

usage: overlay_shader.py <template> <Vintage Story.app> <output>

A template line "//@game <file under assets/game> <first line> <last line> <hash>" is replaced by those lines of that file.
The hash (first 16 digits of the SHA-256 of the text) is of game 1.22.7: a game whose shader differs there stops the
build, because the pass has to match the game's final shader exactly.
"""
import hashlib, os, sys

template, app, output = sys.argv[1:4]
out = []
for line in open(template, encoding="utf-8").read().split("\n"):
    if not line.startswith("//@game "):
        out.append(line)
        continue
    name, first, last, want = line.split()[1:]
    path = os.path.join(app, "assets", "game", name)
    try:
        lines = open(path, encoding="utf-8-sig").read().replace("\r\n", "\n").split("\n")
    except OSError as e:
        sys.exit(f"overlay_shader: can't read the game's shader ({e}); set VSPath to Vintage Story.app")
    text = "\n".join(lines[int(first) - 1:int(last)])
    if hashlib.sha256(text.encode()).hexdigest()[:16] != want:
        sys.exit(f"overlay_shader: {name} lines {first}-{last} are not those of game 1.22.7; update the template")
    out.append(text)
os.makedirs(os.path.dirname(output) or ".", exist_ok=True)
with open(output, "w", encoding="utf-8") as f:
    f.write("\n".join(out))
