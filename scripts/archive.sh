#!/bin/bash
# Archive the iOS app with the upstream Mosh client, without uploading it.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
work=${1:?Pass a fresh absolute output directory}
[[ "$work" == /* && ! -e "$work" ]] || { echo "Expected a new absolute output path" >&2; exit 2; }
mkdir "$work"
work=$(cd -P "$work" && pwd -P)
stage="$work/project"
mkdir "$stage"
export MOTH_MOSH_DIR="$work/native" CARGO_TARGET_DIR="$work/target" IPHONEOS_DEPLOYMENT_TARGET=17.0
mkdir "$MOTH_MOSH_DIR"
if [[ -d "$root/../sources/native" ]]; then
    cp "$root/../sources/native/"{m,p37,absl}.tgz "$MOTH_MOSH_DIR/"
fi
export CARGO_INCREMENTAL=0
export CARGO_ENCODED_RUSTFLAGS="--remap-path-prefix=$HOME=/build/home"$'\x1f'"--remap-path-prefix=$work=/build/output"$'\x1f'"--remap-path-prefix=$root=/build/src"
export CFLAGS_aarch64_apple_ios="-ffile-prefix-map=$HOME=/build/home"
target=aarch64-apple-ios
features=(--locked --offline --no-default-features --features upstream-mosh)
cargo tree "${features[@]}" --target "$target" --prefix none > "$work/dependencies.txt"
if grep -q '^mosh-rs ' "$work/dependencies.txt"; then echo "Unexpected Rust Mosh dependency" >&2; exit 1; fi
bash scripts/mosh-core.sh "$target"
cargo build "${features[@]}" --release -j 4 --target "$target"
cp -R Demo MothSSH.xcodeproj "$stage/"
ln -s "$root/../moth-app" "$work/moth-app"
ln -s "$root/swift" "$stage/swift"
ln -s "$root/include" "$stage/include"
python3 -B scripts/notices.py --upstream-mosh "$MOTH_MOSH_DIR" --output "$stage/Demo/SoftwareNotices.json"
xcrun xcodebuild -create-xcframework -library "$CARGO_TARGET_DIR/$target/release/libmoth_ssh.a" \
    -headers include -output "$stage/MothSSH.xcframework"
archive="$work/Moth.xcarchive"
signing=(CODE_SIGNING_ALLOWED=NO)
if [[ -n "${DEVELOPMENT_TEAM:-}" ]]; then
    signing=(CODE_SIGNING_ALLOWED=YES "DEVELOPMENT_TEAM=$DEVELOPMENT_TEAM")
fi
xcrun xcodebuild -project "$stage/MothSSH.xcodeproj" -scheme Moth -configuration Release \
    -destination "generic/platform=iOS" -archivePath "$archive" -derivedDataPath "$work/DerivedData" \
    "${signing[@]}" DEBUG_INFORMATION_FORMAT=dwarf-with-dsym LD_GENERATE_MAP_FILE=YES \
    'LD_MAP_FILE_PATH=$(TARGET_TEMP_DIR)/$(PRODUCT_NAME)-$(CURRENT_ARCH).map' archive
app="$archive/Products/Applications/Moth.app"
python3 -B tests/archive.py "$archive" "$work/DerivedData"
python3 -B scripts/notices.py --upstream-mosh "$MOTH_MOSH_DIR" --check --output "$app/SoftwareNotices.json"
python3 -B tests/locales.py --bundle "$app" --derived-data "$work/DerivedData" --notices "$stage/Demo/SoftwareNotices.json"
python3 -B tests/resources.py --bundle "$app" --mac-resources ../moth-app/Moth/Resources
if [[ -n "${DEVELOPMENT_TEAM:-}" ]]; then
    /usr/bin/codesign --verify --strict --deep "$app"
fi
echo "Verified $archive"
