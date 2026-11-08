#!/bin/sh
# Builds a universal (Apple Silicon + Intel) release app and packs it into a DMG with an
# Applications link.
# The app gets an ad-hoc signature (no Apple notarization).
#
#   tools/build-dmg.sh [output directory, default .build/dmg]
set -e
cd "$(dirname "$0")/.."
out=${1:-.build/dmg}
MAD_BUILD_ONLY=1 tools/run-app.sh release
version=$(sed -n 's/.*current = "\(.*\)".*/\1/p' Sources/VazCore/Version.swift)
name=$(sed -n 's/.*name = "\(.*\)".*/\1/p' Sources/VazCore/Edition.swift)
dmg="$out/$(printf %s "$name" | tr ' ' '-')-$version-universal.dmg"

stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
ditto .build/release/MacAutoDiag.app "$stage/$name.app"
# run-app.sh builds for this Mac only. Resources are the same, so only the executable is replaced.
for arch in arm64 x86_64; do swift build -c release --product MacAutoDiag --arch "$arch"; done
lipo -create .build/arm64-apple-macosx/release/MacAutoDiag .build/x86_64-apple-macosx/release/MacAutoDiag \
  -output "$stage/$name.app/Contents/MacOS/MacAutoDiag"
codesign --force --sign - "$stage/$name.app"
codesign --verify --deep --strict "$stage/$name.app"
ln -s /Applications "$stage/Applications"

mkdir -p "$out"
# hdiutil sometimes fails with "Resource busy" on CI runners; a repeat clears it.
tries=0
until hdiutil create -volname "$name $version" -srcfolder "$stage" -ov -format UDZO "$dmg"; do
  tries=$((tries + 1))
  [ "$tries" -lt 4 ] || exit 1
  sleep 5
done
echo "$dmg"
