#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
: "${CARGO_TARGET_DIR:?Use an absolute scratch target directory}"
export IPHONEOS_DEPLOYMENT_TARGET=17.0
cargo build --release --locked --target aarch64-apple-ios --target aarch64-apple-ios-sim
xcodebuild -create-xcframework \
    -library "$CARGO_TARGET_DIR/aarch64-apple-ios/release/libmoth_ssh.a" -headers include \
    -library "$CARGO_TARGET_DIR/aarch64-apple-ios-sim/release/libmoth_ssh.a" -headers include \
    -output "${1:?Provide a fresh absolute XCFramework path}"
