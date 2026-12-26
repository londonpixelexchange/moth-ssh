"""Extract desktop Moth palettes without importing AppKit."""
from pathlib import Path
import re
import json

root = Path(__file__).resolve().parents[1]
desktop = root.parent / "moth-app"
source = (desktop / "Moth/Configuration.swift").read_text()
names = dict(re.findall(r'"([a-z-]+)":\s*"([^"]+)"', source.split("static func themeTitle")[1].split("??")[0]))
palettes = []
for line in source.split("static let themes: [Theme] = [")[1].split("static func themeTitle")[0].splitlines():
    line = line.replace(" ", "")
    if "Theme(name:" not in line or '"system"' in line:
        continue
    name = line.split('"')[1]
    bg, fg, accent = [int(v, 16) for v in re.findall(r"0x([0-9A-Fa-f]{6})", line)]
    ansi = line.split("ansiColors:")[1].split(")")[0]
    if not ansi.startswith("["):
        ansi = source.split("static let " + ansi + " = ")[1].splitlines()[0]
    colours = [int(v,16) for v in json.loads(ansi)]
    assert len(colours) == 16
    palettes.append(dict(id=name, title=names.get(name, name.capitalize()), background=bg,
                         foreground=fg, accent=accent, light="light:true" in line, ansi=colours))
assert len(palettes) == len(set(p["id"] for p in palettes)) >= 20
(root / "Demo/Themes.json").write_text(json.dumps(palettes, indent=2) + "\n")
print(len(palettes), "palettes")
