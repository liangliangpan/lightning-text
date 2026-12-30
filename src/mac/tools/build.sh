#!/bin/bash
# Build LightningText and assemble a signed .app bundle.
# Called by src/build.sh. Keep build outputs outside the source tree.
set -euo pipefail

cd "$(dirname "$0")/.."

ROOT="$(cd ../.. && pwd)"
BUILD_DIR="$ROOT/build/mac"
CONFIG="${1:-release}"
if ! command -v cargo >/dev/null 2>&1; then
    echo "Building the AI Hub helper requires Rust and Cargo. See the development guide." >&2
    exit 1
fi
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$ROOT/.build/aihub}"
echo "==> building the native AI Hub helper"
AI_PROFILE=dev
if [[ "$CONFIG" == release ]]; then AI_PROFILE=release; fi
MACOSX_DEPLOYMENT_TARGET=12.0 cargo build --locked --manifest-path aihub/Cargo.toml --profile "$AI_PROFILE"
APP_NAME="LightningText"
BUNDLE_ID="com.local.lightningtext"
OUT="$BUILD_DIR/${APP_NAME}.app"

echo "==> swift build -c ${CONFIG}"
SWIFT_BUILD=(tools/swift_tool.sh build --scratch-path "${LT_SWIFT_SCRATCH:-$ROOT/.build/mac}" -c "$CONFIG")
"${SWIFT_BUILD[@]}"
BIN="$("${SWIFT_BUILD[@]}" --show-bin-path)"

echo "==> assembling ${OUT}"
rm -rf "${OUT}"
mkdir -p "${OUT}/Contents/MacOS" "${OUT}/Contents/Resources"

cp "${BIN}/LightningText" "${OUT}/Contents/MacOS/LightningText"
cp -R "${BIN}/LightningText_LightningText.bundle" "${OUT}/Contents/Resources/"

if [ ! -f "$BUILD_DIR/AppIcon.icns" ] || [ tools/make_icon.swift -nt "$BUILD_DIR/AppIcon.icns" ]; then
    echo "==> rendering icon"
    tools/swift_tool.sh swift tools/make_icon.swift "$BUILD_DIR/AppIcon.iconset"
    iconutil -c icns -o "$BUILD_DIR/AppIcon.icns" "$BUILD_DIR/AppIcon.iconset"
fi
cp "$BUILD_DIR/AppIcon.icns" "${OUT}/Contents/Resources/AppIcon.icns"
cp aihub/dsh-events.cjs "$OUT/Contents/Resources/"
cp "$ROOT/LICENSE" "$OUT/Contents/Resources/LICENSE"

echo "==> packaging offline help and SVG charts"
python3 tools/bundle_help.py "$ROOT" "$OUT/Contents/Resources/help"

echo "==> building on-demand Git history plug-in"
GIT_PANEL="$OUT/Contents/PlugIns/GitHistory.bundle"
mkdir -p "$GIT_PANEL/Contents/MacOS"
cp git_history/info.plist "$GIT_PANEL/Contents/Info.plist"
tools/swift_tool.sh swiftc -swift-version 5 -target "$(uname -m)-apple-macosx12.0" -O -emit-library \
    -module-name GitHistory git_history/*.swift -o "$GIT_PANEL/Contents/MacOS/GitHistory"
codesign -f -s - "$GIT_PANEL"

echo "==> building on-demand document preview"
PREVIEW="$OUT/Contents/PlugIns/DocumentPreview.bundle"
mkdir -p "$PREVIEW/Contents/MacOS" "$PREVIEW/Contents/Resources"
cp preview/info.plist "$PREVIEW/Contents/Info.plist"
xcrun clang -fobjc-arc -Wall -Os -bundle -mmacosx-version-min=12.0 \
    -framework AppKit -framework WebKit -lz -Wl,-dead_strip -Wl,-x \
    preview/document_preview.m -o "$PREVIEW/Contents/MacOS/DocumentPreview"
python3 preview/resources.py "$PREVIEW/Contents/Resources"
cp preview/diagram_blocks.js preview/vendor/mermaid/mermaid.min.js.xz "$OUT/Contents/Resources/"
codesign -f -s - "$PREVIEW"

echo "==> building on-demand plug-in runtime"
DIAGRAM="$OUT/Contents/PlugIns/DiagramEditor.bundle"
mkdir -p "$DIAGRAM/Contents/MacOS" "$DIAGRAM/Contents/Resources"
cp diagram/info.plist "$DIAGRAM/Contents/Info.plist"
python3 tools/bundle_plugins.py "$ROOT/plugins" "$OUT/Contents/Resources"
bash tools/build_plugin_services.sh "$OUT"
AI="$OUT/Contents/Helpers/LightningTextAI"
cp "$CARGO_TARGET_DIR/$CONFIG/lightning-text-ai" "$AI"
strip -x "$AI"
codesign -f -s - "$AI"
ln -s LightningTextAI "$OUT/Contents/Helpers/aihub"
tools/swift_tool.sh swiftc -swift-version 5 -Osize -target "$(uname -m)-apple-macosx12.0" \
    updater/main.swift -o "$OUT/Contents/Helpers/LightningTextUpdate"
codesign -f -s - "$OUT/Contents/Helpers/LightningTextUpdate"
cp diagram/plugin_sdk.js "$DIAGRAM/Contents/Resources/"
xcrun clang -fobjc-arc -Wall -Os -bundle -mmacosx-version-min=12.0 \
    -framework AppKit -framework WebKit -Wl,-dead_strip -Wl,-x \
    diagram/diagram_editor.m -o "$DIAGRAM/Contents/MacOS/DiagramEditor"
codesign -f -s - "$DIAGRAM"

cat > "${OUT}/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>${APP_NAME}</string>
    <key>CFBundleDisplayName</key><string>${APP_NAME}</string>
    <key>CFBundleExecutable</key><string>LightningText</string>
    <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.0</string>
    <key>CFBundleVersion</key><string>71</string>
    <key>LSMinimumSystemVersion</key><string>12.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSAllowsArbitraryLoadsInWebContent</key><true/>
    </dict>
    <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>UTImportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key><string>com.local.lightningtext.mindmap</string>
            <key>UTTypeDescription</key><string>LightningText Mind Map</string>
            <key>UTTypeConformsTo</key><array><string>public.json</string></array>
            <key>UTTypeTagSpecification</key>
            <dict><key>public.filename-extension</key><array><string>mindmap</string></array></dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key><string>com.local.lightningtext.drawio</string>
            <key>UTTypeDescription</key><string>Draw.io Diagram</string>
            <key>UTTypeConformsTo</key><array><string>public.xml</string></array>
            <key>UTTypeTagSpecification</key>
            <dict><key>public.filename-extension</key><array><string>drawio</string></array></dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key><string>com.local.lightningtext.gitignore</string>
            <key>UTTypeDescription</key><string>Git Ignore Rules</string>
            <key>UTTypeConformsTo</key><array><string>public.plain-text</string></array>
            <key>UTTypeTagSpecification</key>
            <dict><key>public.filename-extension</key><array><string>gitignore</string></array></dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key><string>com.local.lightningtext.jsonl</string>
            <key>UTTypeDescription</key><string>JSON Lines</string>
            <key>UTTypeConformsTo</key><array><string>public.plain-text</string></array>
            <key>UTTypeTagSpecification</key>
            <dict><key>public.filename-extension</key><array><string>jsonl</string></array></dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key><string>com.local.lightningtext.tsx</string>
            <key>UTTypeDescription</key><string>TypeScript JSX Source</string>
            <key>UTTypeConformsTo</key><array><string>public.source-code</string></array>
            <key>UTTypeTagSpecification</key>
            <dict><key>public.filename-extension</key><array><string>tsx</string></array></dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key><string>com.local.lightningtext.jsx</string>
            <key>UTTypeDescription</key><string>JavaScript JSX Source</string>
            <key>UTTypeConformsTo</key><array><string>public.source-code</string></array>
            <key>UTTypeTagSpecification</key>
            <dict><key>public.filename-extension</key><array><string>jsx</string></array></dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key><string>net.daringfireball.markdown</string>
            <key>UTTypeDescription</key><string>Markdown</string>
            <key>UTTypeConformsTo</key><array><string>public.plain-text</string></array>
            <key>UTTypeTagSpecification</key>
            <dict><key>public.filename-extension</key><array><string>md</string><string>markdown</string></array></dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key><string>com.local.lightningtext.mermaid</string>
            <key>UTTypeDescription</key><string>Mermaid Diagram</string>
            <key>UTTypeConformsTo</key><array><string>public.plain-text</string></array>
            <key>UTTypeTagSpecification</key>
            <dict><key>public.filename-extension</key><array><string>mmd</string><string>mermaid</string></array></dict>
        </dict>
    </array>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>Project Folder</string>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array><string>public.folder</string></array>
        </dict>
        <dict>
            <key>CFBundleTypeName</key><string>LightningText Mind Map</string>
            <key>CFBundleTypeRole</key><string>Editor</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array><string>com.local.lightningtext.mindmap</string></array>
        </dict>
        <dict>
            <key>CFBundleTypeName</key><string>Draw.io Diagram</string>
            <key>CFBundleTypeRole</key><string>Editor</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array><string>com.local.lightningtext.drawio</string></array>
        </dict>
        <dict>
            <key>CFBundleTypeName</key><string>Scalable Vector Graphics</string>
            <key>CFBundleTypeRole</key><string>Editor</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array><string>public.svg-image</string></array>
        </dict>
        <dict>
            <key>CFBundleTypeName</key><string>Text File</string>
            <key>CFBundleTypeRole</key><string>Editor</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>public.text</string><string>public.source-code</string>
                <string>public.plain-text</string><string>com.apple.log</string>
                <string>net.daringfireball.markdown</string><string>public.json</string>
                <string>com.local.lightningtext.mermaid</string>
                <string>com.local.lightningtext.jsonl</string><string>public.ndjson</string>
                <string>public.yaml</string><string>public.xml</string>
                <string>public.shell-script</string><string>com.local.lightningtext.gitignore</string>
                <string>com.sun.java-source</string><string>public.python-script</string>
                <string>public.swift-source</string><string>public.c-source</string>
                <string>public.c-header</string><string>public.c-plus-plus-source</string>
                <string>public.c-plus-plus-header</string><string>com.netscape.javascript-source</string>
                <string>com.local.lightningtext.jsx</string><string>com.local.lightningtext.tsx</string>
                <string>public.css</string>
            </array>
        </dict>
        <dict>
            <key>CFBundleTypeName</key><string>Binary File</string>
            <key>CFBundleTypeRole</key><string>Editor</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array><string>public.data</string></array>
        </dict>
    </array>
</dict>
</plist>
PLIST

echo "==> codesign (ad-hoc)"
codesign -f -s - "${OUT}" 2>/dev/null

echo "built ${OUT}"
