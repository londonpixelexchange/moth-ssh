#!/bin/bash
# Local upstream interoperability build for an Apple Silicon host and booted simulator.
set -euo pipefail
cd "$(dirname "$0")/.."
export MOTH_MOSH_DIR=${1:?Pass an absolute scratch directory}
device=${2:?Pass the simulator UDID}
[[ "$MOTH_MOSH_DIR" == /* && -d "$MOTH_MOSH_DIR" ]]
export CARGO_TARGET_DIR="$MOTH_MOSH_DIR/target" IPHONEOS_DEPLOYMENT_TARGET=17.0
options=(--locked --no-default-features --features upstream-mosh)
for target in aarch64-apple-darwin aarch64-apple-ios aarch64-apple-ios-sim; do
    bash scripts/mosh-core.sh "$target"
    cargo build "${options[@]}" --target "$target"
done
core="$MOTH_MOSH_DIR/mosh-1.4.0/src"
xcrun --sdk macosx clang++ -std=c++17 -target arm64-apple-macos13 -include atomic \
    -I"$core" -I"$core"/{crypto,frontend,network,terminal,util,statesync,protobufs,include} \
    -I"$MOTH_MOSH_DIR/protobuf-3.21.12/src" tests/MoshStateTests.cc \
    "$MOTH_MOSH_DIR/aarch64-apple-darwin/libmosh_core.a" -lz -o "$MOTH_MOSH_DIR/state-tests"
"$MOTH_MOSH_DIR/state-tests"
cargo test --lib "${options[@]}" --target aarch64-apple-darwin -- --include-ignored
python3 -B scripts/notices.py --upstream-mosh "$MOTH_MOSH_DIR" --output "$MOTH_MOSH_DIR/SoftwareNotices.json"
for sdk in iphoneos iphonesimulator; do
    target=aarch64-apple-ios
    triple=arm64-apple-ios17.0
    if [[ "$sdk" == iphonesimulator ]]; then
        target+=-sim
        triple+=-simulator
    fi
    xcrun --sdk "$sdk" swiftc -sdk "$(xcrun --sdk "$sdk" --show-sdk-path)" \
        -target "$triple" -I include Demo/Servers.swift Demo/Route.swift tests/RouteTests.swift \
        "$CARGO_TARGET_DIR/$target/debug/libmoth_ssh.a" -lc++ -lz -o "$MOTH_MOSH_DIR/$sdk"
done
python3 -B tests/protocols.py "$device" "$MOTH_MOSH_DIR/iphonesimulator" "" Mosh
