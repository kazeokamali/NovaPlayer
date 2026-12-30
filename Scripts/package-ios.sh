#!/bin/bash
# Build the device slice with no Apple account, provisioning profile or signing key.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
work=$(mktemp -d "$PWD/build/package.XXXXXX")
trap 'rm -rf "$work"' EXIT
out="$PWD/build/iphone"
mkdir -p "$out"

xcodebuild build -workspace NovaPlayer.xcworkspace -scheme NovaPlayer \
    -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
    -derivedDataPath "$work/DerivedData" \
    ARCHS=arm64 ONLY_ACTIVE_ARCH=NO CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO \
    CURRENT_PROJECT_VERSION="${GITHUB_RUN_NUMBER:-1}"

app="$work/DerivedData/Build/Products/Release-iphoneos/NovaPlayer.app"
xcrun lipo "$app/NovaPlayer" -verify_arch arm64
mkdir "$work/Payload"
ditto --norsrc --noextattr "$app" "$work/Payload/NovaPlayer.app"
ipa=NovaPlayer-unsigned.ipa
(cd "$work" && /usr/bin/zip -qry "$ipa" Payload)
python3 Scripts/verify_ipa.py "$work/$ipa"
(cd "$work" && shasum -a 256 "$ipa" > "$ipa.sha256" && cat "$ipa.sha256")
mv "$work/$ipa" "$work/$ipa.sha256" "$out/"
echo "Ready for local signing: $out/$ipa"
