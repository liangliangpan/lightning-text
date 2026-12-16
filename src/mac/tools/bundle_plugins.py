"""Bundle official plug-ins as read-only assets with one small startup index."""
import json
from pathlib import Path
import re
import shutil
import sys
import zlib

source, resources = map(Path, sys.argv[1:])
target = resources / "Plugins"
target.mkdir()
manifests = []
for manifest in sorted(source.glob("*/manifest.json")):
    data = json.loads(manifest.read_text(encoding="utf-8"))
    plugin_id = data["id"]
    if not re.fullmatch(r"[a-z0-9][a-z0-9-]*(?:\.[a-z0-9][a-z0-9-]*)+", plugin_id):
        raise SystemExit("Invalid bundled plug-in ID")
    if manifest.parent.is_symlink() or any(f.is_symlink() for f in manifest.parent.rglob("*")):
        raise SystemExit("Links are not supported inside plug-ins")
    shutil.copytree(manifest.parent, target / plugin_id, ignore=shutil.ignore_patterns(".*"))
    # Use draw.io's App.main callback in the signed copy only. The embed
    # protocol has no command for changing the live interface language.
    if plugin_id == "org.lightningtext.drawio":
        bootstrap = target / plugin_id / "vendor/js/bootstrap.js.deflate"
        script = zlib.decompress(bootstrap.read_bytes(), -15)
        if script.count(b"App.main();") != 1:
            raise SystemExit("Review draw.io bootstrap callback after upstream change")
        script = script.replace(b"App.main();", b"App.main(ui => { window.diagramUI = ui; });")
        bootstrap.write_bytes(zlib.compress(script, 9)[2:-4])
    # Keep tool sources readable in Git. The signed tool loads these
    # raw DEFLATE streams through the existing offline URL scheme.
    if plugin_id in {"org.lightningtext.superq", "org.lightningtext.ai"}:
        for script in (target / plugin_id).rglob("*.js"):
            script.with_suffix(".js.deflate").write_bytes(zlib.compress(script.read_bytes(), 9)[2:-4])
            script.unlink()
    manifests.append(data)
(target / "index.json").write_text(json.dumps(manifests, separators=(",", ":")), encoding="utf-8")
shutil.copyfile(source / "README.md", resources / "Plugin-Protocol.md")
