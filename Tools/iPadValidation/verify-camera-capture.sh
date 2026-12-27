#!/usr/bin/env bash
set -euo pipefail

repo_root="${1:-$(pwd -P)}"
work_dir="$(mktemp -d "${TMPDIR:-/tmp}/gmod-camera.XXXXXXXX")"
trap 'rm -rf -- "$work_dir"' EXIT

xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library \
  -target "$(uname -m)-apple-macosx13.0" \
  -framework Foundation -framework Metal -framework ImageIO \
  -framework CoreGraphics -framework UniformTypeIdentifiers \
  "$repo_root/Sources/GModMetal/GModCameraCapture.swift" \
  "$repo_root/Tools/iPadValidation/CameraCaptureSmoke.swift" \
  -o "$work_dir/CameraCaptureSmoke"

status=0
"$work_dir/CameraCaptureSmoke" "$work_dir" || status=$?
if [[ "$status" == 78 ]]; then
  echo "::notice::No Metal device on this runner. Camera compiled, but JPEG capture remains unverified."
else
  exit "$status"
fi
