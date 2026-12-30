#!/bin/bash
# Run the shared terminal regressions and UIKit checks on a disposable simulator.
set -euo pipefail
cd "$(dirname "$0")/.."
device=${1:?Pass the UDID of a booted test simulator}
src=../moth-app/Vendor/SwiftTerm
stage=$(mktemp -d "${MOTH_SCRATCH:?Pass a scratch directory}/terminal.XXXXXXXX")
suite="$stage/Tests/SwiftTermTests"
mkdir -p "$suite"
cp "$src/Package.swift" "$stage/"
cp -R "$src/Sources" "$stage/"
for test in TerminalTestHarness TerminalPrivacyTests SelectionTests HistoryTests MothSearchTests MothAlternateHistoryTests DecrqssLimitTests ImageAndKittySecurityTests ReflowNarrowerBoundsTests UntrustedInputLimitsTests; do
    cp "$src/Tests/SwiftTermTests/$test.swift" "$suite/"
done
cp tests/TerminalViewSecurityTests.swift "$suite/"
cd "$stage"
xcrun xcodebuild test -scheme SwiftTerm -destination "platform=iOS Simulator,id=$device" \
    -derivedDataPath "$stage/DerivedData" -parallel-testing-enabled NO \
    IPHONEOS_DEPLOYMENT_TARGET=17.0
