#!/bin/bash
# Some in-place Command Line Tools upgrades leave Swift 5 files beside Swift 6.
# Isolate those conflicts in this checkout without changing the installed SDK.
set -euo pipefail

tool="$1"
shift
usr=/Library/Developer/CommandLineTools/usr
probe="$tool"
if [[ "$tool" == build ]]; then probe=swift; fi

# Prefer an explicitly selected standalone toolchain. Also fall back to a
# user-installed toolchain when the Command Line Tools installation has no
# SwiftPM manifest module, which makes `swift build` impossible with CLT alone.
toolchain="${LT_SWIFT_TOOLCHAIN:-}"
if [[ -z "$toolchain" && "$(xcrun --find swiftc)" == "$usr/bin/swiftc" && ! -d "$usr/lib/swift/pm/ManifestAPI/PackageDescription.swiftmodule" ]]; then
    for candidate in "$HOME"/Library/Developer/Toolchains/swift-*.xctoolchain; do
        if [[ -x "$candidate/usr/bin/$probe" ]]; then
            toolchain="$candidate"
        fi
    done
fi
if [[ -n "$toolchain" ]]; then
    if [[ ! -x "$toolchain/usr/bin/$probe" ]]; then
        echo "LT_SWIFT_TOOLCHAIN has no $probe: $toolchain" >&2
        exit 1
    fi
    if [[ -z "${SDKROOT:-}" ]]; then
        sdk="$(xcrun --show-sdk-path 2>/dev/null || true)"
        if [[ -n "$sdk" && -d "$sdk" ]]; then
            export SDKROOT="$sdk"
        fi
    fi
    if [[ "$tool" == build ]]; then
        exec "$toolchain/usr/bin/swift" build "$@"
    fi
    exec "$toolchain/usr/bin/$probe" "$@"
fi

if [[ "$(xcrun --find swiftc)" == "$usr/bin/swiftc" ]]; then
    cache="$(cd "$(dirname "$0")/../../.." && pwd)/.build/mac/toolchain"
    api="$usr/lib/swift/pm/ManifestAPI"
    module="PackageDescription.swiftmodule"
    interface="$api/$module/$(uname -m)-apple-macos"
    if [[ "$tool" == build && -z "${SWIFTPM_CUSTOM_LIBS_DIR:-}" && -f "$interface.private.swiftinterface" ]] &&
        grep -q 'Apple Swift version 5\.' "$interface.private.swiftinterface" &&
        grep -q 'Apple Swift version 6\.' "$interface.swiftinterface"; then
        # Let SwiftPM use the public interface matching libPackageDescription.
        mkdir -p "$cache/ManifestAPI/$module"
        ln -sf "$api/libPackageDescription.dylib" "$cache/ManifestAPI/"
        ln -sf "$interface.swiftinterface" "$cache/ManifestAPI/$module/"
        export SWIFTPM_CUSTOM_LIBS_DIR="$cache"
    fi

    include="$usr/include/swift"
    if [[ -f "$include/module.modulemap" && -f "$include/bridging.modulemap" ]] &&
        grep -q '^module SwiftBridging ' "$include/module.modulemap" &&
        grep -q '^module SwiftBridging ' "$include/bridging.modulemap"; then
        # Hide only the obsolete duplicate module map from the compiler.
        mkdir -p "$cache"
        overlay="$cache/bridging.json"
        if [[ ! -f "$overlay" ]]; then
            cat > "$overlay" <<EOF
{"version":0,"roots":[{"type":"file","name":"$include/module.modulemap","external-contents":"/dev/null"}]}
EOF
        fi
        if [[ "$tool" == build ]]; then
            set -- -Xswiftc -vfsoverlay -Xswiftc "$overlay" "$@"
        else
            set -- -vfsoverlay "$overlay" "$@"
        fi
    fi
fi

if [[ "$tool" == build ]]; then
    exec xcrun swift build "$@"
fi
exec xcrun "$tool" "$@"
