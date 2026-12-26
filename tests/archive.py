"""Sanity checks for a local iPhone/iPad archive before signing."""
from pathlib import Path
import plistlib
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


info = read(app / "Info.plist")
for key, expected in {
    "CFBundleIdentifier": "dev.getmoth.ssh",
    "CFBundleShortVersionString": "0.1.0",
    "CFBundleVersion": "1",
    "CFBundleDisplayName": "Moth",
    "CFBundleSupportedPlatforms": ["iPhoneOS"],
    "MinimumOSVersion": "17.0",
    "UIDeviceFamily": [1, 2],
}.items():
    check(info.get(key) == expected, f"Unexpected {key}: {info.get(key)}")
check(read(archive / "Info.plist")["ApplicationProperties"]["ApplicationPath"] == "Applications/Moth.app",
      "Expected a single installable app")
ids = uuids(binary)
check(set(ids) == {"(arm64)"} and ids == uuids(symbols), "Device executable and symbols differ")
print("Device archive metadata and matching arm64 symbols passed")
privacy = read(app / "PrivacyInfo.xcprivacy")
check(privacy["NSPrivacyTracking"] is False and not privacy["NSPrivacyTrackingDomains"], "Review tracking declaration")
for key in ("NSFaceIDUsageDescription", "NSLocalNetworkUsageDescription",
            "NSLocationWhenInUseUsageDescription", "NSLocationAlwaysAndWhenInUseUsageDescription"):
    check(info.get(key, "").strip(), f"Missing {key}")
print("Privacy manifest and permission descriptions present")
markers = (b"/Users/", b"/private/var/folders/", b"dev.getmoth.ssh.localdemo",
           b"MOTH_TEST_ID", b"MOTH_LOCAL_PIN", b"MOTH_MODE_PREVIEW", b"MOTH_TEST_TMUX")
problems = []
for path in app.rglob("*"):
    if path.is_file():
        data = path.read_bytes()
        for marker in markers:
            if marker in data:
                problems.append((str(path.relative_to(app)), marker.decode(), data.count(marker)))
check(not problems, f"Review bundle markers: {problems}")
print("No development identifiers, fixture flags or local path markers detected in app files")
