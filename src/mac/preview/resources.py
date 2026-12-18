"""Package the pinned renderer and its licenses without network or Node.js."""
import gzip
from pathlib import Path
import sys

root = Path(__file__).resolve().parent
vendor = root / "vendor"
dest = Path(sys.argv[1])

for source, name in [
    (vendor / "marked/marked.umd.js", "markdown.js"),
    (vendor / "github_markdown_css/github-markdown.css", "markdown.css"),
    (vendor / "dompurify/purify.min.js", "purify.js"),
    (root / "markdown_controls.js", "markdown_controls.js"),
    (root / "render.js", "render.js"),
]:
    (dest / (name + ".gz")).write_bytes(gzip.compress(source.read_bytes(), mtime=0))

licenses = ["README.md", "marked/LICENSE", "github_markdown_css/license",
            "dompurify/LICENSE", "dompurify/LICENSE-MPL",
            "mermaid/LICENSE", "mermaid/THIRD_PARTY_NOTICES"]
notice = "\n\n".join(name + "\n\n" + (vendor / name).read_text(encoding="utf-8") for name in licenses)
(dest / "Licenses.txt.gz").write_bytes(gzip.compress(notice.encode("utf-8"), mtime=0))
