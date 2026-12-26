#!/bin/bash
# Build an unsigned device archive in fresh scratch space for local inspection.
set -euo pipefail
test -d "$MOTH_SCRATCH" && test -n "$MOTH_DERIVED_DATA" || exit 2
cd "$(dirname "$0")/.."
root="$PWD"
stage="$MOTH_SCRATCH/beta"
mkdir "$stage" "$stage/project"
cp -R Demo MothSSH.xcodeproj "$stage/project/"
ln -s "$root/../moth-app" "$stage/moth-app"
ln -s "$root/swift" "$stage/project/swift"
ln -s "$root/include" "$stage/project/include"
export IPHONEOS_DEPLOYMENT_TARGET=17.0
export CARGO_TARGET_DIR="$stage/target"
export RUSTFLAGS="--remap-path-prefix=$HOME=/build/home --remap-path-prefix=$MOTH_SCRATCH=/build/temp"
export CFLAGS_aarch64_apple_ios="-ffile-prefix-map=$HOME=/build/home -ffile-prefix-map=$MOTH_SCRATCH=/build/temp"
python3 -B scripts/notices.py --check
cargo build --locked --offline --release -j 4 --target aarch64-apple-ios >"$stage/cargo.log" 2>&1 || { tail -24 "$stage/cargo.log"; exit 1; }
echo "Device library rebuilt"
xcrun xcodebuild -create-xcframework -library "$CARGO_TARGET_DIR/aarch64-apple-ios/release/libmoth_ssh.a" -headers include -output "$stage/project/MothSSH.xcframework"
archive="$stage/Moth.xcarchive"
xcrun xcodebuild -project "$stage/project/MothSSH.xcodeproj" -scheme Moth -configuration Release \
  -destination "generic/platform=iOS" -archivePath "$archive" -derivedDataPath "$MOTH_DERIVED_DATA" \
  CODE_SIGNING_ALLOWED=NO DEBUG_INFORMATION_FORMAT=dwarf-with-dsym archive >"$stage/archive.log" 2>&1 || { grep -E "error:|failed" "$stage/archive.log" | tail -16; exit 1; }
app="$archive/Products/Applications/Moth.app"
python3 -B tests/locales.py --bundle "$app" --mac-resources ../moth-app/Moth/Resources --derived-data "$MOTH_DERIVED_DATA"
python3 -B tests/resources.py --bundle "$app" --mac-resources ../moth-app/Moth/Resources
python3 -B tests/archive.py "$archive"
du -sh "$app" "$MOTH_SCRATCH"
