#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
device=$(xcrun simctl list devices available -j | python3 -c '
import json, sys
devices = json.load(sys.stdin)["devices"]
print(next(device["udid"] for runtime, group in sorted(devices.items(), reverse=True)
           if "iOS-" in runtime for device in group if device["name"].startswith("iPhone")))
')
xcodebuild test -workspace NovaPlayer.xcworkspace -scheme NovaPlayer \
  -destination "platform=iOS Simulator,id=$device" \
  -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO
