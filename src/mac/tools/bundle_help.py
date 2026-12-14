"""Build the offline edition without shipping or fetching documentation images."""
from pathlib import Path
import re
import sys


def offline(markdown):
    # The online edition keeps its illustrations, gallery tables and chart legends.
    text = re.sub(r"^<!-- online-only -->\n.*?^<!-- /online-only -->\n\n?", "",
                  markdown, flags=re.MULTILINE | re.DOTALL)
    if re.search(r"<!-- /?online-only -->|!\[.*?\]\((?:screenshots|charts)/|<img\b", text):
        raise ValueError("Unexpected image or unmatched online-only marker in offline help")
    return text


source, target = map(Path, sys.argv[1:])
for name in ("README.md", "readme_cn.md", "GUIDE.md", "plugins/README.en.md",
             "report/sublime_text_comparison.md", "report/sublime_text_comparison.en.md"):
    destination = target / name
    destination.parent.mkdir(parents=True, exist_ok=True)
    destination.write_text(offline((source / name).read_text(encoding="utf-8")), encoding="utf-8")
