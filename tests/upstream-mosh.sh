#!/bin/bash
# Local upstream interoperability build for an Apple Silicon host and booted simulator.
set -euo pipefail
cd "$(dirname "$0")/.."
export MOTH_MOSH_DIR=${1:?Pass an absolute scratch directory}
device=${2:?Pass the simulator UDID}
[[ "$MOTH_MOSH_DIR" == /* && -d "$MOTH_MOSH_DIR" ]]
export CARGO_TARGET_DIR="$MOTH_MOSH_DIR/target" IPHONEOS_DEPLOYMENT_TARGET=17.0
host_version="$(sw_vers -productVersion | cut -d. -f1,2)"
export CFLAGS_aarch64_apple_darwin="${CFLAGS_aarch64_apple_darwin:-} -mmacosx-version-min=$host_version"
options=(--locked --no-default-features --features upstream-mosh)
[[ $# -eq 2 || ( $# -eq 3 && "${3:-}" == --interop ) ]] || {
    echo "Usage: $0 absolute-scratch-directory simulator-udid [--interop]" >&2
    exit 2
}
for target in aarch64-apple-darwin aarch64-apple-ios aarch64-apple-ios-sim; do
    bash scripts/mosh-core.sh "$target"
    cargo build "${options[@]}" --target "$target"
done
core="$MOTH_MOSH_DIR/mosh-1.4.0/src"
xcrun --sdk macosx clang++ -std=c++17 -target arm64-apple-macos13 -include atomic \
    -I"$core" -I"$core"/{crypto,frontend,network,terminal,util,statesync,protobufs,include} \
    -I"$MOTH_MOSH_DIR/protobuf-37.1/src" -I"$MOTH_MOSH_DIR/protobuf-37.1/third_party/utf8_range" \
    -I"$MOTH_MOSH_DIR/abseil-cpp-20250814.1" tests/MoshStateTests.cc \
    "$MOTH_MOSH_DIR/aarch64-apple-darwin/libmosh_core.a" -lz -framework CoreFoundation -o "$MOTH_MOSH_DIR/state-tests"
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
        "$CARGO_TARGET_DIR/$target/debug/libmoth_ssh.a" -lc++ -lz -framework CoreFoundation -o "$MOTH_MOSH_DIR/$sdk"
done
python3 -B tests/protocols.py "$device" "$MOTH_MOSH_DIR/iphonesimulator" "" Mosh
if [[ "${3:-}" == --interop ]]; then
    # Exercise the SSH paths linked to the same native client as the Mosh probe.
    libs=(-lc++ -lz -framework CoreFoundation)
    xcrun swiftc -target "arm64-apple-macos$host_version" -I include swift/Probe.swift tests/main.swift \
        "$CARGO_TARGET_DIR/aarch64-apple-darwin/debug/libmoth_ssh.a" "${libs[@]}" \
        -o "$MOTH_MOSH_DIR/host-probe"
    xcrun --sdk iphonesimulator swiftc -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" \
        -target arm64-apple-ios17.0-simulator -I include swift/Probe.swift tests/main.swift \
        "$CARGO_TARGET_DIR/aarch64-apple-ios-sim/debug/libmoth_ssh.a" "${libs[@]}" \
        -o "$MOTH_MOSH_DIR/simulator-probe"
    python3 -B tests/interop.py "$MOTH_MOSH_DIR/host-probe"
    python3 -B tests/interop.py xcrun simctl spawn "$device" "$MOTH_MOSH_DIR/simulator-probe"
    python3 -B tests/jumps.py "$device" "$MOTH_MOSH_DIR/iphonesimulator"
fi
