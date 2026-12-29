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
xcrun simctl privacy "$phone" grant microphone app.vrvision.goggles
# "call" is a real call with Chrome as the friend. The free Macs are too slow for both at once: add it by hand on a fast one.
# LOOKS and WAIT: only some of them, and how many seconds each one gets.
for name in ${LOOKS:-warm back login pull marks accounts menu hold sites keyboard chat lumix camera settings paint dark voice cinema game}; do
  if [ $name = call ]; then # a real call: Chrome plays the friend
    stamp call
    inbox=$(openssl rand -hex 16); secret=$(openssl rand -hex 16)
    id=$(printf 'vrvision-id:%s' "$inbox" | shasum -a 256 | cut -c1-32)
    SIMCTL_CHILD_LOOK=call SIMCTL_CHILD_INBOX=$inbox SIMCTL_CHILD_FRIEND=$secret xcrun simctl launch --terminate-running-process "$phone" app.vrvision.goggles
    node Tests/call.mjs "https://cristiankorol539-cell.github.io/vrvision-iphone/call.html#$id$secret" look/app-friend.png > look/friend.log 2>&1 &
    friend=$!
    for _ in $(seq 175); do sleep 1; grep -q 'CALL OK\|CALL FAILED\|too long' look/friend.log && break; done
    xcrun simctl io "$phone" screenshot look/app-call.png
    cat look/friend.log
    wait $friend
    continue
  fi
  if [ $name = lumix ]; then # a pretended camera that shows an older picture, once upside down
    for turn in 90 270; do sips -r $turn -z 360 640 -s format jpeg look/app-warm.png --out "build/warm$turn.jpg" > /dev/null; done
    node Tests/lumix.mjs 18080 build/warm270.jpg build/warm90.jpg > look/lumix.log 2>&1 &
    export SIMCTL_CHILD_LUMIX=127.0.0.1:18080
  fi
  stamp $name; SIMCTL_CHILD_LOOK=$name xcrun simctl launch --terminate-running-process "$phone" app.vrvision.goggles
  if [ -n "${WAIT:-}" ]; then sleep "$WAIT"; else case $name in warm) sleep 20;; page|walk|cinema|voice|keyboard|login|back) sleep 13;; *) sleep 8;; esac; fi
  for _ in $(seq 10); do # a slow Mac has not drawn anything yet: the picture is white and small
    xcrun simctl io "$phone" screenshot "look/app-$name.png"
    [ "$(stat -f %z "look/app-$name.png")" -gt 200000 ] && break
    sleep 5
  done
done
xcrun simctl spawn "$phone" log show --last 3m --predicate 'process == "VRVision" AND messageType >= 16' --style compact | tail -40
xcrun simctl spawn "$phone" log show --last 6m --predicate 'process == "VRVision" AND eventMessage CONTAINS "soften:"' --style compact | tail -20
ls -l look