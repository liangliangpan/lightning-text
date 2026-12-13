#!/bin/bash
# Build the native app for this host, optionally opening files after the build.
set -euo pipefail

usage() {
    echo "Usage: $0 [release|debug] [--run [file or folder ...]]"
    echo "Builds the release app by default. Add --run to launch it."
}

config=release
case "${1:-}" in
    -h|--help) usage; exit 0 ;;
    release|debug) config="$1"; shift ;;
esac
if [[ $# -gt 0 && "$1" != --run ]]; then
    usage >&2
    exit 2
fi

src="$(cd "$(dirname "$0")" && pwd)"
case "$(uname -s)" in
    Darwin)
        "$src/mac/tools/build.sh" "$config"
        if [[ $# -gt 0 ]]; then
            shift
            exec "$src/mac/tools/lt" "$@"
        fi
        ;;
    *)
        echo "LightningText currently builds only on macOS." >&2
        exit 1
        ;;
esac
