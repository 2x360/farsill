#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift test -c release
swiftc -parse Farsill/Core/*.swift Farsill/*.swift
plutil -lint -- Farsill/Info.plist Farsill.xcodeproj/project.pbxproj
if command -v xcodebuild >/dev/null; then
    xcodebuild -project Farsill.xcodeproj -scheme Farsill -configuration Debug \
        -destination 'generic/platform=iOS Simulator' \
        -derivedDataPath "$PWD/.build/Xcode" CODE_SIGNING_ALLOWED=NO build
else
    echo 'Skipped iOS build. Install Xcode 16 or later on macOS for the simulator build.'
fi
