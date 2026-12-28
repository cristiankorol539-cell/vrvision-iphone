#!/bin/bash
# Builds an unsigned VRVision.ipa. Runs on a Mac (GitHub gives one for free).
# The app is signed later, by AltStore or SideStore, with your own Apple ID.
set -euo pipefail
cd "$(dirname "$0")"
rm -rf build
app=build/Payload/VRVision.app
mkdir -p "$app"

# On the older machines the newer Xcode is there too, but not chosen. Bayra needs it to fetch the Russian language.
newer=$(ls -d /Applications/Xcode_26*.app 2>/dev/null | sort -V | tail -1 || true)
if [ -n "$newer" ] && [ "$(xcodebuild -version | awk 'NR==1 { print int($2) }')" -lt 26 ]; then export DEVELOPER_DIR="$newer/Contents/Developer"; fi
xcodebuild -version
echo "== Maths tests"
xcrun swiftc -swift-version 5 -O Sources/Core/*.swift Tests/main.swift -o build/tests
# A failed test still lets the app compile, so that one run shows every mistake.
node Tests/lumix.mjs 18080 > build/lumix.log 2>&1 & camera=$! # a pretended Lumix
sleep 2
tests=ok; LUMIX=127.0.0.1:18080 build/tests || tests=failed
kill $camera || true
[ $tests = ok ] || cat build/lumix.log

echo "== App"
sdk=$(xcrun --sdk iphoneos --show-sdk-path)
xcrun --sdk iphoneos swiftc -swift-version 5 -O -parse-as-library -module-name VRVision \
  -target arm64-apple-ios17.0 -sdk "$sdk" Sources/Core/*.swift Sources/App/*.swift -o "$app/VRVision"

cp Resources/*.png Resources/Info.plist "$app/"
/usr/libexec/PlistBuddy -c "Add :DTSDKName string iphoneos$(xcrun --sdk iphoneos --show-sdk-version)" "$app/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${GITHUB_RUN_NUMBER:-1}" "$app/Info.plist"
plutil -convert binary1 "$app/Info.plist"
plutil -lint "$app/Info.plist"
codesign --force --sign - "$app" # an empty signature, only to be replaced
if [ $tests != ok ]; then echo "The app compiles, but the maths tests failed"; exit 1; fi
(cd build && zip -qry VRVision.ipa Payload)
ls -l build/VRVision.ipa
echo "BUILD OK"