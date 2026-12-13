#!/bin/bash
# Separately sandboxed, on-demand services. Only HTTP gets network access.
set -euo pipefail
build_dir="$(dirname "$1")"
for kind in Commands HTTP; do
    name="Plugin$kind"
    out="$1/Contents/XPCServices/$name.xpc"
    mkdir -p "$out/Contents/MacOS"
    ats=""
    net=""
    if [[ "$kind" == HTTP ]]; then
        ats='<key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoads</key><true/></dict>'
        net='<key>com.apple.security.network.client</key><true/>'
    fi
    cat > "$out/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.local.lightningtext.$name</string>
<key>CFBundleExecutable</key><string>$name</string>
<key>CFBundlePackageType</key><string>XPC!</string>
<key>CFBundleVersion</key><string>1</string>
<key>XPCService</key><dict><key>ServiceType</key><string>Application</string></dict>
$ats
</dict></plist>
PLIST
    cat > "$build_dir/$name.entitlements" <<PLIST
<plist version="1.0"><dict>
<key>com.apple.security.app-sandbox</key><true/>
$net
</dict></plist>
PLIST
    sources=("sources/lightning_text/core/plugin_service.swift" "plugin_services/main.swift")
    if [[ "$kind" == Commands ]]; then
        sources+=(plugin_services/commands.swift sources/lightning_text/core/plugin_command.swift
                  sources/lightning_text/core/plugin_process.swift)
    else
        sources+=(plugin_services/http.swift)
    fi
    tools/swift_tool.sh swiftc -swift-version 5 -Osize -whole-module-optimization -target "$(uname -m)-apple-macosx13.0" \
        "${sources[@]}" -o "$out/Contents/MacOS/$name"
    codesign -f -s - --entitlements "$build_dir/$name.entitlements" "$out"
done

# Text commands get their own disposable process so even a runaway script
# can be stopped without interrupting the host or another plug-in.
helper="$1/Contents/Helpers/PluginText"
mkdir -p "$(dirname "$helper")"
tools/swift_tool.sh swiftc -swift-version 5 -Osize -whole-module-optimization -target "$(uname -m)-apple-macosx13.0" \
    -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker plugin_services/text_commands.plist \
    plugin_services/text_commands.swift -o "$helper"
codesign -f -s - -i com.local.lightningtext.PluginText --entitlements "$build_dir/PluginCommands.entitlements" "$helper"
