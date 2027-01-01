#!/bin/bash
set -euo pipefail
manifest="$(cd "$(dirname "$0")/../ReadyURL" && pwd)/manifest.py"
python3 "$manifest" check
trap 'python3 "$manifest" public' EXIT
python3 "$manifest" developer
sdk="$1"
dir="$2"
case "$sdk" in
    iphoneos) target=arm64-apple-ios16.0; dest="generic/platform=iOS" ;;
    iphonesimulator) target=arm64-apple-ios16.0-simulator; dest="generic/platform=iOS Simulator" ;;
    *) exit 2 ;;
esac
derived="$dir/derived-$sdk"
products="$derived/Build/Products/Release-$sdk"
here="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$dir/$sdk"
settings=()
if [[ "${PAD_QUICK:-0}" == 1 ]]; then
    # Link through the public umbrella frameworks supported by Playgrounds.
    settings+=('OTHER_SWIFT_FLAGS=$(inherited) -Xfrontend -disable-autolink-framework -Xfrontend UIUtilities -Xfrontend -disable-autolink-framework -Xfrontend CoreAudioTypes -Xfrontend -disable-autolink-framework -Xfrontend SwiftUICore')
fi
xcodebuild build -quiet -project Apps/GarrysPAD/GarrysPAD.xcodeproj \
  "${settings[@]+"${settings[@]}"}" \
  -scheme GarrysPAD -configuration Release -destination "$dest" \
  -derivedDataPath "$derived" ARCHS=arm64 ONLY_ACTIVE_ARCH=YES \
  IPHONEOS_DEPLOYMENT_TARGET=16.0 CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO DEVELOPMENT_TEAM="" COPY_PHASE_STRIP=NO \
  SWIFT_STRICT_CONCURRENCY=complete

# Reuse the six optimized, relocatable module objects from the actual app link.
out="$dir/$sdk"
extra=()
if [[ "${PAD_QUICK:-0}" == 1 ]]; then extra+=("-DPAD_QUICK"); fi
swiftc -O ${extra[@]+"${extra[@]}"} -parse-as-library -emit-object -module-name PADAdapter \
    -sdk "$(xcrun --sdk "$sdk" --show-sdk-path)" -target "$target" \
    -I "$products" "$here/Adapter.swift" -o "$out/Adapter.o"
objects=("$out/Adapter.o")
for mod in GModApp GModGameAssets GModGameSession GModLua GModEngine GModMetal; do
    test -s "$products/$mod.o"
    objects+=("$products/$mod.o")
done
xcrun libtool -static -o "$out/libPADRuntime.a" "${objects[@]}"
xcrun strip -S "$out/libPADRuntime.a"
xcrun lipo "$out/libPADRuntime.a" -verify_arch arm64
xcrun ar -t "$out/libPADRuntime.a"
if [[ "${READY_LIBRARY_ONLY:-0}" == 1 ]]; then exit 0; fi
cp -R "$products/GarrysPAD.app"/GModCore_*.bundle "$out/"
if [[ "$sdk" == iphoneos ]]; then
    # Keep the standard Xcode app as a separate unsigned development artifact.
    mkdir -p "$dir/Payload"
    ditto "$products/GarrysPAD.app" "$dir/Payload/GarrysPAD.app"
    (cd "$dir" && zip -q -r GarrysPAD-0.2.0-Unsigned.ipa Payload)
fi
