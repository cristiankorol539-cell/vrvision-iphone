#!/bin/bash
# Pictures of every window in a few seconds, without the simulator: see Look/main.swift.
set -uo pipefail
cd "$(dirname "$0")"
mkdir -p look build
sdk=$(xcrun --sdk macosx --show-sdk-path)
xcrun swiftc -swift-version 5 -module-name VRVisionLook -target "$(uname -m)-apple-ios17.0-macabi" -sdk "$sdk" \
  -Fsystem "$sdk/System/iOSSupport/System/Library/Frameworks" -I "$sdk/System/iOSSupport/usr/lib/swift" -L "$sdk/System/iOSSupport/usr/lib/swift" \
  Sources/Core/*.swift $(ls Sources/App/*.swift | grep -v VRVisionApp) Look/main.swift -o build/draw && build/draw look
ls -l look