#!/bin/bash
set -euo pipefail
temp="$1"
project="Apps/GarrysPAD/GarrysPAD.xcodeproj"
if [[ "$2" == iphoneos ]]; then
  cd "$temp/probe-iphoneos"
  xcodebuild build -quiet -project "$project" -scheme GarrysPAD \
    -configuration Release -destination 'generic/platform=iOS' \
    -derivedDataPath "$temp/link-device" ARCHS=arm64 ONLY_ACTIVE_ARCH=YES \
    IPHONEOS_DEPLOYMENT_TARGET=16.0 CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO
  app="$temp/link-device/Build/Products/Release-iphoneos/GarrysPAD.app"
  test -x "$app/GarrysPAD"
  test -f "$app/GModCore_GModGameAssets.bundle/GModGameAssetManifest.json"
  test -f "$app/GModCore_GModApp.bundle/GModFonts.manifest.json"
  test -d "$app/GModCore_GModEngine.bundle/Lua51Tests"
  exit 0
fi
cd "$temp/probe-iphonesimulator"
udid="$(xcrun simctl list devices available -j | python3 -c '
import json, sys
by_runtime = json.load(sys.stdin)["devices"]
devices = [(tuple(map(int, rt.split("iOS-")[-1].split("-"))), d["udid"])
           for rt, group in by_runtime.items() if "iOS-" in rt
           for d in group if d["name"].startswith("iPad")]
print(max(devices)[1])
')"
xcrun simctl bootstatus "$udid" -b
xcodebuild test -project "$project" -scheme GarrysPAD \
    -configuration Debug -destination "platform=iOS Simulator,id=$udid" \
    -derivedDataPath "$temp/link-simulator" ARCHS=arm64 ONLY_ACTIVE_ARCH=YES \
    IPHONEOS_DEPLOYMENT_TARGET=16.0 -parallel-testing-enabled NO
