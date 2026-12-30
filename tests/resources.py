"""Check artwork declarations, fonts and notices in a compiled iOS app."""
import argparse
import json
from pathlib import Path
import plistlib

parser = argparse.ArgumentParser()
parser.add_argument("--bundle", type=Path, required=True)
parser.add_argument("--mac-resources", type=Path, required=True)
args = parser.parse_args()
demo = Path(__file__).resolve().parents[1] / "Demo"
bundle = args.bundle
fonts = args.mac_resources / "Fonts"


def check(condition, message):
    if not condition:
        raise SystemExit(message)


sounds = args.mac_resources / "Bell Sounds"
packaged = bundle / "Bell Sounds"
expected = {f.name for f in sounds.glob("*.wav")}
check(len(expected) == 54 and expected == {f.name for f in packaged.glob("*.wav")}, "Bell sound inventory mismatch")
for name in expected:
    check((sounds / name).read_bytes() == (packaged / name).read_bytes(), f"Changed bell sound {name}")


def compare(source, relative):
    dest = bundle / relative
    check(source.is_file() and dest.is_file() and source.read_bytes() == dest.read_bytes(),
          f"Missing or changed resource {relative}")


info = plistlib.loads((bundle / "Info.plist").read_bytes())
for child, suffix in [("PlugIns/MothFiles.appex", ".files"), ("PlugIns/MothWidgets.appex", ".widgets")]:
    path = bundle / child
    metadata = plistlib.loads((path / "Info.plist").read_bytes())
    check(metadata["CFBundleIdentifier"] == info["CFBundleIdentifier"] + suffix, f"Wrong identifier for {child}")
    check((path / metadata["CFBundleExecutable"]).is_file(), f"Missing executable for {child}")
    check(metadata["CFBundleVersion"] == info["CFBundleVersion"], f"Build number mismatch for {child}")
    if suffix == ".files":
        extension = metadata["NSExtension"]
        check(extension["NSExtensionPointIdentifier"] == "com.apple.fileprovider-nonui", "Wrong Files extension point")
        check(extension["NSExtensionFileProviderDocumentGroup"] == "group." + info["CFBundleIdentifier"] + ".files",
              "Files group mismatch")
    elif suffix == ".widgets":
        check(metadata["NSExtension"]["NSExtensionPointIdentifier"] == "com.apple.widgetkit-extension",
              "Wrong widget extension point")
print("Files and Widget executables and identifiers passed")
# Check what Shortcuts actually receives from the build, including actions
# that must bring a confirmation sheet to the foreground.
actions = json.loads((bundle / "Metadata.appintents/extract.actionsdata").read_bytes())["actions"]
for name, parameters in {
    "OpenServerIntent": {"host"},
    "OpenWorkspaceIntent": {"workspace"},
    "QuickConnectIntent": set(),
    "RunSSHCommandIntent": {"host", "command"},
    "RunSavedMacroIntent": {"macro"},
    "ServerStatusIntent": {"host"},
    "TransferFileIntent": {"host", "path", "upload"},
}.items():
    action = actions.get(name)
    check(action, f"Missing shortcut {name}")
    check({p["name"] for p in action.get("parameters", [])} == parameters, f"Unexpected parameters for {name}")
    if name != "QuickConnectIntent":
        check(action.get("authenticationPolicy") == 1, f"Missing authentication for {name}")
    if name != "ServerStatusIntent":
        check(action.get("openAppWhenRun") is True, f"Expected foreground shortcut {name}")
print("Seven Shortcuts, parameters, authentication and foreground requirements passed")

check(info.get("CFBundleDisplayName") == "Moth", "Unexpected app display name")
for key, expected in plistlib.loads((demo / "Background.plist").read_bytes()).items():
    check(info.get(key) == expected, f"Unexpected discovery or background setting {key}")

compare(demo / "Themes.json", "Themes.json")
themes = json.loads((bundle / "Themes.json").read_text())
check(isinstance(themes, list) and themes, "Missing terminal themes")
by_id = {}
for theme in themes:
    check(isinstance(theme, dict), "Invalid theme record")
    for field in ("id", "title"):
        check(isinstance(theme.get(field), str) and theme[field].strip(), f"Invalid theme {field}")
    key = theme["id"]
    check(key != "system" and key not in by_id, f"Duplicate or reserved theme {key}")
    check(type(theme.get("light")) is bool, f"Missing light/dark choice for {key}")
    ansi = theme.get("ansi")
    check(isinstance(ansi, list) and len(ansi) == 16, f"Invalid ANSI palette for {key}")
    colours = [theme.get(field) for field in ("background", "foreground", "accent")] + ansi
    check(all(type(c) is int and 0 <= c <= 0xffffff for c in colours), f"Invalid RGB value for {key}")
    check(theme["background"] != theme["foreground"], f"Invisible terminal text for {key}")
    by_id[key] = theme["light"]
for key, light in (("moth-dark", False), ("moth-light", True)):
    check(by_id.get(key) is light, f"Missing or incorrect system theme {key}")

compare(demo / "Symbols.txt", "Symbols.txt")
symbols = (bundle / "Symbols.txt").read_text().splitlines()
check(symbols and len(set(symbols)) == len(symbols), "Missing or duplicate server symbols")
check(all(name and not any(c.isspace() for c in name) for name in symbols), "Invalid server symbol name")
# Check local SDK metadata at build time only. The app uses its bundled allowlist.
glyphs = Path("/System/Library/CoreServices/CoreGlyphs.bundle/Contents/Resources")
if (glyphs / "symbol_restrictions.strings").exists():
    restricted = set(plistlib.loads((glyphs / "symbol_restrictions.strings").read_bytes()))
    aliases = plistlib.loads((glyphs / "name_aliases.strings").read_bytes())
    check(not restricted.intersection(symbols + [aliases.get(name) for name in symbols]), "Restricted server symbol")
check(not set(symbols).intersection({"apple.logo","faceid","touchid","airpods"}), "Reserved server symbol")
print(f"{len(themes)} terminal themes, {len(symbols)} symbol names and discovery settings passed")

for preview in ("moth-night.png", "moth-frost.png", "moth-mono.png"):
    path = bundle / preview
    check(path.is_file() and path.stat().st_size > 0, f"Missing icon preview {preview}")

alternates = {p.stem for p in demo.glob("Moth*.icon")} - {"Moth"}
check(alternates, "No alternate icon sources")
for platform in ("CFBundleIcons", "CFBundleIcons~ipad"):
    icons = info.get(platform, {})
    check(icons.get("CFBundlePrimaryIcon", {}).get("CFBundleIconName") == "Moth",
          f"Unexpected primary icon for {platform}")
    declared = icons.get("CFBundleAlternateIcons", {})
    check(set(declared) == alternates, f"Alternate icon mismatch for {platform}: {set(declared) ^ alternates}")
    for name, metadata in declared.items():
        check(metadata.get("CFBundleIconName") == name, f"Incorrect icon mapping for {name}")

families = ["JetBrainsMono", "IBMPlexMono"] + [
    "Monaspace" + style for style in ("Neon", "Argon", "Xenon", "Radon", "Krypton")]
for weight in ("Regular", "Bold", "Italic", "BoldItalic"):
    wumpus = f"WumpusMonoPro-{weight}.ttf"
    compare(fonts / wumpus, wumpus)
    for family in families:
        ext = "otf" if family.startswith("Monaspace") else "ttf"
        face = Path("Fonts") / f"{family}-{weight}.{ext}"
        compare(demo / face, face)

for name in ("JetBrainsMono", "IBM-Plex-Mono", "Monaspace"):
    licence = Path("Fonts") / f"{name}-LICENSE.txt"
    compare(demo / licence, licence)
for name in ("Wumpus-Licence.txt", "MothNerdSymbolsMono-Regular.ttf"):
    compare(fonts / name, name)
notices = fonts / "Nerd-Fonts-Licences"
check((notices / "Nerd-Fonts-LICENSE.txt").is_file(), "Missing symbol notices")
for source in notices.rglob("*"):
    if source.is_file() and not source.name.startswith("."):
        compare(source, source.relative_to(fonts))
print(f"{len(alternates)} alternate icons on iPhone and iPad, 32 text faces, symbols and font notices passed")
