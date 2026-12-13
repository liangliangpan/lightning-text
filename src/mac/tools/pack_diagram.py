#!/usr/bin/env python3
"""Refresh the bundled offline editor from the upstream release, without running it."""
import hashlib
from pathlib import Path
import sys
import zipfile
import zlib

# https://github.com/jgraph/drawio/releases/download/v32.8.3/draw.war
SHA256 = "2aaaa5f736f2db4ab25c24ded49869d00a631856bc7f54bb23a22478fbf65470"
FILES = (
    "index.html", "js/bootstrap.js", "js/main.js", "js/PreConfig.js", "js/PostConfig.js",
    "js/app.min.js", "js/shapes-14-6-5.min.js", "js/stencils.min.js", "js/extensions.min.js",
    "styles/grapheditor.css", "styles/high-contrast.css", "mxgraph/css/common.css",
    "resources/dia_zh.txt", "resources/dia.txt", "images/github-logo.svg", "images/github-logo-white.svg",
)


def main(source):
    if hashlib.sha256(source.read_bytes()).hexdigest() != SHA256:
        sys.exit("Unexpected draw.war digest")
    root = Path(__file__).resolve().parents[3] / "plugins" / "draw_io" / "vendor"
    total = 0
    with zipfile.ZipFile(source) as archive:
        for name in FILES:
            path = root / (name + ".deflate")
            path.parent.mkdir(exist_ok=True, parents=True)
            # NSDataCompressionAlgorithmZlib consumes raw DEFLATE streams.
            data = zlib.compress(archive.read(name), 9)[2:-4]
            path.write_bytes(data)
            total += len(data)
        (root / "STENCILS-LICENSE").write_bytes(archive.read("stencils/LICENSE"))
    print(f"{len(FILES)} resources, {total:,} bytes")


if __name__ == "__main__":
    main(Path(sys.argv[1]))
