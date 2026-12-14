#!/bin/bash
# Package the signed release bundle. The manual updater reads the build from this filename.
set -euo pipefail
cd "$(dirname "$0")/../../.."
app=build/mac/LightningText.app
codesign --verify --deep --strict "$app"
info="$app/Contents/Info.plist"
version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$info")"
build="$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$info")"
architecture="$(lipo -archs "$app/Contents/MacOS/LightningText")"
[[ "$architecture" == arm64 || "$architecture" == x86_64 ]]
output="build/mac/LightningText-$version-build$build-macOS-$architecture.dmg"
stage="$(mktemp -d "$TMPDIR/LightningText-Package.XXXXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
ditto "$app" "$stage/LightningText.app"
ln -s /Applications "$stage/Applications"
python3 src/mac/tools/pack_plugin.py plugins/examples/markdown_polish "$stage/markdown_polish.zip"
hdiutil create -quiet -ov -format UDZO -fs HFS+ -volname LightningText -srcfolder "$stage" "$output"
shasum -a 256 "$output"
