#!/bin/bash
# Headless, isolated Apple Silicon simulator workloads. No app installation.
set -euo pipefail
cd "$(dirname "$0")/.."
device=${1:?Pass a booted test simulator UDID}
src=../moth-app/Vendor/SwiftTerm/Sources/SwiftTerm
stage=$(mktemp -d "${MOTH_SCRATCH:?Pass a scratch directory}/scrollback.XXXXXXXX")
xcrun --sdk iphonesimulator swiftc -parse-as-library -O -whole-module-optimization \
    -swift-version 5 -module-name SwiftTerm -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" \
    -target arm64-apple-ios17.0-simulator "$src"/*.swift "$src"/{Apple,iOS,Mac}/*.swift \
    tests/ScrollbackProfile.swift -o "$stage/profile"
for mode in wrapped bounded growing sessions; do
    xcrun simctl spawn "$device" "$stage/profile" "$mode"
done
