#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export MOTH_MOSH_DIR="${MOTH_SCRATCH:?}" CARGO_TARGET_DIR="$MOTH_SCRATCH/target" IPHONEOS_DEPLOYMENT_TARGET=17.0
stage="$MOTH_SCRATCH/project"
mkdir "$stage"
cp -R Demo MothSSH.xcodeproj "$stage/"
if [[ ! "$PWD/../moth-app" -ef "$MOTH_SCRATCH/moth-app" ]]; then
    [[ ! -e "$MOTH_SCRATCH/moth-app" && ! -L "$MOTH_SCRATCH/moth-app" ]] || exit 1
    ln -s "$PWD/../moth-app" "$MOTH_SCRATCH/moth-app"
fi
ln -s "$PWD/swift" "$stage/swift"
ln -s "$PWD/include" "$stage/include"
target=aarch64-apple-ios-sim
bash scripts/mosh-core.sh "$target" >"$stage/core.log" 2>&1 || { tail -20 "$stage/core.log"; exit 1; }
cargo build --offline --locked --no-default-features --features upstream-mosh --target "$target" >"$stage/rust.log" 2>&1 || { tail -20 "$stage/rust.log"; exit 1; }
python3 -B scripts/notices.py --upstream-mosh "$MOTH_SCRATCH" --output "$stage/Demo/SoftwareNotices.json"
xcrun xcodebuild -create-xcframework -library "$CARGO_TARGET_DIR/$target/debug/libmoth_ssh.a" -headers include -output "$stage/MothSSH.xcframework"
xcrun xcodebuild -project "$stage/MothSSH.xcodeproj" -scheme Moth -configuration Debug -destination 'generic/platform=iOS Simulator' -derivedDataPath "$MOTH_DERIVED_DATA" ARCHS=arm64 OTHER_LDFLAGS='$(inherited) -lc++ -lz -framework CoreFoundation' CODE_SIGN_IDENTITY=- CODE_SIGNING_ALLOWED=YES build >"$stage/build.log" 2>&1 || { grep -E 'error:|failed|undefined symbol' "$stage/build.log" | tail -12; exit 1; }
app="$MOTH_DERIVED_DATA/Build/Products/Debug-iphonesimulator/Moth.app"
# Validate against the staged notices. The default app uses a different dependency graph.
python3 -B tests/locales.py --notices "$stage/Demo/SoftwareNotices.json" --bundle "$app" --mac-resources ../moth-app/Moth/Resources --derived-data "$MOTH_DERIVED_DATA"
python3 -B tests/resources.py --bundle "$app" --mac-resources ../moth-app/Moth/Resources
python3 -B - "$app" <<'PY'
import json, sys, subprocess
from pathlib import Path
app = Path(sys.argv[1])
components = [row["components"] for row in json.loads((app/"SoftwareNotices.json").read_text())]
for name in ("Mosh 1.4.0", "Protobuf Lite 37.1", "Abseil 20250814.1", "utf8_range", "OCB"):
    if not any(name in entry for entry in components):
        raise SystemExit("Missing notice for " + name)
if any("mosh-rs" in entry for entry in components):
    raise SystemExit("Unexpected mosh-rs notice")
binary = app/"Moth.debug.dylib"
symbols = subprocess.check_output(["xcrun", "nm", "-gU", binary if binary.exists() else app/"Moth"], text=True)
for function in ("new", "pump", "free"):
    if "_moth_mosh_" + function not in symbols:
        raise SystemExit("Missing upstream Mosh function " + function)
print("Upstream Mosh linkage and packaged notices passed")
PY

