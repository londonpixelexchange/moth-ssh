"""Sanity checks for a local iPhone/iPad archive before signing."""
from pathlib import Path
import json
import os
import plistlib
import stat
import subprocess
import sys

archive = Path(sys.argv[1])
app = archive / "Products/Applications/Moth.app"
binary = app / "Moth"
symbols = archive / "dSYMs/Moth.app.dSYM/Contents/Resources/DWARF/Moth"


def read(path):
    return plistlib.loads(path.read_bytes())


def check(condition, message):
    if not condition:
        raise SystemExit(message)


def uuids(path):
    lines = subprocess.check_output(["xcrun", "dwarfdump", "--uuid", path], text=True)
    return {line.split()[2]: line.split()[1] for line in lines.splitlines() if line.startswith("UUID:")}


markers = (b"/Users/", b"/var/folders/", b"dev.getmoth.ssh.localdemo",
           b"MOTH_TEST_", b"MOTH_LOCAL_", b"MOTH_MODE_PREVIEW", b"MOTH_NORMAL_PIN")

patterns = tuple(marker.decode().encode(encoding) for marker in markers
                 for encoding in ("ascii", "utf-16-le", "utf-16-be"))


def inspect_bundle(directory):
    for path in directory.iterdir():
        mode = path.lstat().st_mode
        check(not path.name.startswith("."), "Unexpected hidden bundle entry")
        check(not any(marker.lower() in os.fsencode(path.name).lower() for marker in markers),
              "Development marker in bundle filename")
        if stat.S_ISDIR(mode):
            inspect_bundle(path)
        else:
            check(stat.S_ISREG(mode), "Unexpected link or special file in bundle")
            data = path.read_bytes()
            check(not any(pattern in data for pattern in patterns),
                  f"Review development or local path markers in {path.relative_to(app)}")


for required in (app, binary, symbols, archive / "Info.plist"):
    component = archive
    check(not component.is_symlink(), "Unexpected symlink in archive")
    for part in required.relative_to(archive).parts:
        component /= part
        check(not component.is_symlink(), "Unexpected symlink in archive")
check((archive / "Info.plist").is_file(), "Missing archive metadata")
check(set(app.parent.iterdir()) == {app}, "Expected only Moth.app in Applications")
check(binary.is_file() and symbols.is_file(), "Missing executable or symbols")
inspect_bundle(app)
print("App file types, filenames and development marker checks passed")

notices = json.loads((app / "SoftwareNotices.json").read_text())
components = {label for item in notices for label in item["components"].split(", ")}
for label in ("Mosh 1.4.0", "Mosh 1.4.0 · OCB", "Protobuf Lite 37.1", "Abseil 20250814.1",
              "utf8_range", "SwiftTerm", "Moth SSH · Source and assets"):
    check(label in components, f"Missing distribution notice for {label}")
check(not any(label.startswith("mosh-rs ") for label in components), "Unexpected mosh-rs notice")
check(any("Apple App Store" in item["text"] and item["components"] == "Mosh 1.4.0"
          for item in notices), "Missing Mosh App Store pledge")
check(any(item["components"] == "Mosh 1.4.0 · OCB" and
          item["text"].endswith("OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.")
          for item in notices), "Incomplete OCB disclaimer")
if len(sys.argv) > 2:
    maps = list(Path(sys.argv[2]).rglob("Moth-arm64.map"))
    check(len(maps) == 1, "Expected a single release link map")
    linked = maps[0].read_text().split("# Dead Stripped Symbols:")[0]
    for name in ("new", "pump", "free"):
        check(any(line.endswith(" _moth_mosh_" + name) or line.endswith("\t_moth_mosh_" + name)
                  for line in linked.splitlines()), f"Missing native Mosh symbol {name}")
    check("mosh_rs" not in linked and "mosh-rs" not in linked, "Unexpected Rust Mosh linkage")
    print("Native Mosh linkage and distribution notices passed")

info = read(app / "Info.plist")
for key, expected in {
    "CFBundleIdentifier": "dev.getmoth.ssh",
    "CFBundleShortVersionString": "1.1.0",
    "CFBundleVersion": "3",
    "CFBundleDisplayName": "Moth",
    "CFBundleSupportedPlatforms": ["iPhoneOS"],
    "MinimumOSVersion": "17.0",
    "UIDeviceFamily": [1, 2],
}.items():
    check(info.get(key) == expected, f"Unexpected {key}: {info.get(key)}")
check(read(archive / "Info.plist")["ApplicationProperties"]["ApplicationPath"] == "Applications/Moth.app",
      "Expected a single installable app")
check(not (app / "Watch").exists(), "Unexpected Watch payload")
check({p.name for p in (app / "PlugIns").iterdir()} == {"MothFiles.appex", "MothWidgets.appex"}, "Unexpected extension set")
ids = uuids(binary)
check(set(ids) == {"(arm64)"} and ids == uuids(symbols), "Device executable and symbols differ")
# The deployment target in the plist can differ from the linked executable.
build = subprocess.check_output(["xcrun", "vtool", "-show-build", binary], text=True)
fields = [line.split() for line in build.splitlines()]
check(["platform", "IOS"] in fields, "Expected a physical iOS build")
check(["minos", info["MinimumOSVersion"]] in fields, "Executable and plist deployment targets differ")
print("Device archive metadata and matching arm64 symbols passed")
for path, platform in [("PlugIns/MothFiles.appex", "IOS"), ("PlugIns/MothWidgets.appex", "IOS")]:
    child = app / path
    meta = read(child / "Info.plist")
    executable = child / meta["CFBundleExecutable"]
    symbol_file = archive / "dSYMs" / (child.name + ".dSYM") / "Contents/Resources/DWARF" / executable.name
    check(meta["CFBundleShortVersionString"] == info["CFBundleShortVersionString"],
          f"Version mismatch in {path}")
    check(executable.is_file() and symbol_file.is_file(), f"Missing executable or symbols for {path}")
    identifiers = uuids(executable)
    check(identifiers and identifiers == uuids(symbol_file), f"Unmatched symbols for {path}")
    version = subprocess.check_output(["xcrun", "vtool", "-show-build", executable], text=True)
    check(["platform", platform] in [line.split() for line in version.splitlines()],
          f"Unexpected platform in {path}")
print("Files and Widget device platforms, versions and debug symbols passed")
privacy = read(app / "PrivacyInfo.xcprivacy")
check(privacy["NSPrivacyTracking"] is False and not privacy["NSPrivacyTrackingDomains"], "Review tracking declaration")
for key in ("NSFaceIDUsageDescription", "NSLocalNetworkUsageDescription",
            "NSLocationWhenInUseUsageDescription",):
    check(info.get(key, "").strip(), f"Missing {key}")
check("NSLocationAlwaysAndWhenInUseUsageDescription" not in info, "Unexpected Always permission")
check(info.get("NSLocationDefaultAccuracyReduced") is True, "Expected approximate location by default")
check(info.get("UIBackgroundModes") == ["location"], "Unexpected background modes")
check("BGTaskSchedulerPermittedIdentifiers" not in info, "Unexpected background scheduler")
print("Privacy manifest and permission descriptions present")
