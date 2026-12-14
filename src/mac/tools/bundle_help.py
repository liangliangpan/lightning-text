"""Bundle offline help with local SVG charts. Screenshots stay in the online documentation."""
from pathlib import Path
import re
import shutil
import sys


def bundle_page(source, target, name):
    page = source / name
    destination = target / name
    destination.parent.mkdir(parents=True, exist_ok=True)
    text = re.sub(r"^<!-- online-only -->\n.*?^<!-- /online-only -->\n\n?", "",
                  page.read_text(encoding="utf-8"), flags=re.MULTILINE | re.DOTALL)
    if re.search(r"<!-- /?online-only -->|<img\b", text):
        raise ValueError(f"Unexpected image or unmatched online-only marker in {name}")

    # Only copy referenced assets. A missing source or an unapproved addition
    # should fail the build instead of leaving broken images in offline help.
    for path in re.findall(r"!\[[^\]\n]*\]\(((?:screenshots|charts)/[^)]+)\)", text):
        src, dst = page.parent / path, destination.parent / path
        if name.startswith("report/") and re.fullmatch(r"charts/[a-zA-Z0-9_-]+\.svg", path):
            dst.parent.mkdir(exist_ok=True)
            shutil.copyfile(src, dst)
        else:
            raise ValueError(f"Unexpected offline image in {name}: {path}")
    destination.write_text(text, encoding="utf-8")


source, target = map(Path, sys.argv[1:])
for name in ("README.md", "readme_cn.md", "GUIDE.md", "plugins/README.en.md",
             "report/sublime_text_comparison.md", "report/sublime_text_comparison.en.md"):
    bundle_page(source, target, name)
