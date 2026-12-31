#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
device=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
devices = json.load(sys.stdin)["devices"]
print(next(device["udid"] for runtime, group in sorted(devices.items(), reverse=True)
           if "iOS-" in runtime for device in group if device["name"].startswith("iPhone")))
')
log=$(mktemp)
trap 'rm -f "$log"' EXIT
xcodebuild test -workspace NovaPlayer.xcworkspace -scheme NovaPlayer \
  -destination "platform=iOS Simulator,id=$device" \
  -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO 2>&1 | tee "$log"
if grep -F "Modifying properties of a view's layer off the main thread" "$log" | grep -F 'VLCOpenGLES2VideoView'; then
    echo "::error::VLC modified its UIKit video layer outside the main thread"
    exit 1
fi
