"""Bundle official plug-ins as read-only assets with one small startup index."""
import json
from pathlib import Path
import re
import shutil
import sys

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
    manifests.append(data)
(target / "index.json").write_text(json.dumps(manifests, separators=(",", ":")), encoding="utf-8")
shutil.copyfile(source / "README.md", resources / "Plugin-Protocol.md")
