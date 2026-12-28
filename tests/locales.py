"""Validate catalogues and compare compiled strings with the source tables."""
import argparse
import json
import plistlib
import re
import subprocess
from pathlib import Path

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser()
parser.add_argument("--bundle", type=Path)
parser.add_argument("--notices", type=Path, help="Generated software notices for this build")
parser.add_argument("--derived-data", type=Path, help="Fresh Xcode build with Swift string extraction enabled")
parser.add_argument("--mac-resources", type=Path)
args = parser.parse_args()
languages = set()
tables = {}
def variables(text):
    return re.findall(r"\$\{\w+\}|%(?:lld|ld|d|@|(?:\.\d+)?f)", text)

def check(condition, message):
    if not condition:
        raise SystemExit(message)

for name in ["Localizable", "InfoPlist", "AppShortcuts"]:
    doc = json.loads((root / "Demo" / f"{name}.xcstrings").read_text())
    check(doc["sourceLanguage"] == "en", "Unexpected source language")
    expected = {}
    for key, entry in doc["strings"].items():
        translations = entry["localizations"]
        if not languages:
            languages = set(translations)
        check(languages == set(translations), f"Incomplete locale coverage for {key}")
        source = translations["en"]["stringUnit"]["value"]
        for locale, translation in translations.items():
            unit = translation["stringUnit"]
            value = unit["value"]
            check(unit["state"] == "translated" and value.strip() and "\x00" not in value,
                  f"Missing {locale} translation for {key}")
            check(variables(source) == variables(value), f"Placeholder mismatch for {locale} / {key}")
            expected.setdefault(locale, {})[key] = value
    tables[name] = expected

if args.derived_data:
    # Preview commands, format-only values, protocol examples and numeric placeholders.
    literals = {" A  Tests/Input.swift", " M  Sources/Main.swift", "$ git status --short",
                "$ ls -la", "$ ssh dev@host  0O 1Il  {a_b}", "%.1f×", "%@", "2022", "SHA256:…"}
    extracted = {
        item["key"] for path in args.derived_data.rglob("*.stringsdata")
        if "Moth.build" in path.parts
        for item in json.loads(path.read_text()).get("tables", {}).get("Localizable", [])
    }
    check("Restore tabs on launch" in extracted, "No usable Moth Swift string extraction")
    missing = extracted - set(tables["Localizable"]["en"]) - literals
    check(not missing, f"Uncatalogued interface strings: {sorted(missing)}")
    print(len(extracted), "extracted keys checked")

if args.mac_resources:
    reference = {p.parent.stem for p in args.mac_resources.glob("*.lproj/Localizable.strings")}
    check(reference == languages, f"Locales differ from Mac: {reference ^ languages}")
if args.bundle:
    check({p.stem for p in args.bundle.glob("*.lproj")} == languages, "Unexpected bundle locales")
    for resource in ["Privacy.txt","SoftwareNotices.json","PrivacyInfo.xcprivacy","Themes.json","Symbols.txt","Theme-Notices.txt"]:
        path = args.bundle / resource
        source = args.notices if resource == "SoftwareNotices.json" and args.notices else root / "Demo" / resource
        check(path.is_file() and path.read_bytes() == source.read_bytes(),
              f"Missing or changed resource {resource}")
    check((args.bundle / "Assets.car").is_file(), "Missing app assets")
    for name, table in tables.items():
        for lang, expected in table.items():
            path = args.bundle / f"{lang}.lproj" / f"{name}.strings"
            actual = plistlib.loads(subprocess.check_output(["plutil","-convert","xml1","-o","-",path]))
            check(actual == expected, f"Compiled strings differ in {lang} / {name}")
print(len(languages), "locales,", sum(len(t["en"]) for t in tables.values()), "entries per locale")
