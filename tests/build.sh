#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out=${1:?Pass a fresh absolute output directory}
[[ "$out" == /* ]]
export CARGO_TARGET_DIR="$out/target" IPHONEOS_DEPLOYMENT_TARGET=17.0
# Keep the host probe target separate from Cargo's build scripts and proc macros.
host_version="$(sw_vers -productVersion | cut -d. -f1,2)"
export CFLAGS_aarch64_apple_darwin="${CFLAGS_aarch64_apple_darwin:-} -mmacosx-version-min=$host_version"
cargo build --locked --target aarch64-apple-ios --target aarch64-apple-ios-sim --target aarch64-apple-darwin
lib() { printf '%s/aarch64-apple-%s/debug/libmoth_ssh.a' "$CARGO_TARGET_DIR" "$1"; }
cargo test --locked --lib --target aarch64-apple-darwin
xcodebuild -create-xcframework -library "$(lib ios)" -headers include \
    -library "$(lib ios-sim)" -headers include -output "$out/MothSSH.xcframework"
for sdk in iphoneos iphonesimulator; do
    suffix=''
    slice=ios-arm64
    if [[ "$sdk" == iphonesimulator ]]; then
        suffix=-simulator
        slice=ios-arm64-simulator
    fi
    dir="$out/MothSSH.xcframework/$slice"
    xcrun --sdk "$sdk" swiftc -sdk "$(xcrun --sdk "$sdk" --show-sdk-path)" \
        -target "arm64-apple-ios17.0$suffix" -I "$dir/Headers" \
        swift/Probe.swift tests/main.swift "$dir/libmoth_ssh.a" -o "$out/$sdk"
    xcrun --sdk "$sdk" swiftc -parse-as-library -sdk "$(xcrun --sdk "$sdk" --show-sdk-path)" \
        -target "arm64-apple-ios17.0$suffix" -I "$dir/Headers" \
        tests/IdentityTests.swift "$dir/libmoth_ssh.a" -o "$out/identities-$sdk"
done
xcrun swiftc -target "arm64-apple-macos$host_version" -I include swift/Probe.swift tests/main.swift "$(lib darwin)" -o "$out/probe"
xcrun swiftc -parse-as-library -target "arm64-apple-macos$host_version" -I include \
    tests/IdentityTests.swift "$(lib darwin)" -o "$out/identities-host"
