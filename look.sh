#!/bin/bash
# Runs the app in the iPhone simulator, with a painted room and a pretended finger, and takes pictures of it.
set -uo pipefail
cd "$(dirname "$0")"
app=build/simulator/VRVision.app
rm -rf build/simulator
stamp() { echo "== $(date +%H:%M:%S) $1"; }
stamp compile
mkdir -p "$app" look
sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
xcrun --sdk iphonesimulator swiftc -swift-version 5 -O -parse-as-library -module-name VRVision \
  -target "$(uname -m)-apple-ios17.0-simulator" -sdk "$sdk" Sources/Core/*.swift Sources/App/*.swift -o "$app/VRVision" || exit 1
cp Resources/*.png Resources/Info.plist "$app/"
/usr/libexec/PlistBuddy -c "Set :CFBundleSupportedPlatforms:0 iPhoneSimulator" -c "Set :DTPlatformName iphonesimulator" \
  -c "Delete :UIRequiredDeviceCapabilities" "$app/Info.plist"
codesign --force --sign - "$app"
phone=$(xcrun simctl list devices available | grep -E 'iPhone [0-9]+ Pro \(' | tail -1 | grep -oE '[0-9A-F-]{36}')
echo "simulator $phone"
stamp boot; xcrun simctl boot "$phone"
xcrun simctl bootstatus "$phone" -b
stamp install; xcrun simctl install "$phone" "$app" || exit 1
for name in warm hold keyboard menu settings dark voice cinema game camera; do
  stamp $name; SIMCTL_CHILD_LOOK=$name xcrun simctl launch --terminate-running-process "$phone" app.vrvision.goggles
  case $name in warm) sleep 20;; page|walk|cinema|voice|keyboard) sleep 13;; *) sleep 8;; esac
  xcrun simctl io "$phone" screenshot "look/app-$name.png"
done
xcrun simctl spawn "$phone" log show --last 3m --predicate 'process == "VRVision" AND messageType >= 16' --style compact | tail -40
ls -l look