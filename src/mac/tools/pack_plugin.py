"""Build a reproducible, root-level plugin ZIP without following symlinks."""
import sys
import zipfile
from pathlib import Path

source, output = map(Path, sys.argv[1:])
if not (source / 'manifest.json').is_file() or source.resolve() in output.resolve().parents:
    raise SystemExit("Expected a plug-in folder and a destination outside it")
with zipfile.ZipFile(output, 'w') as archive:
    for file in sorted(source.rglob('*')):
        name = file.relative_to(source)
        if any(component.startswith('.') for component in name.parts):
            continue
        if file.is_symlink():
            raise SystemExit(f"Symlinks are unsupported: {name}")
        if file.is_file():
            info = zipfile.ZipInfo(name.as_posix())
            info.external_attr = 0o100644 << 16
            archive.writestr(info, file.read_bytes(), zipfile.ZIP_DEFLATED, compresslevel=9)
