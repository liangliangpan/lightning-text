# Offline diagram editor

This API v2 editor ships enabled by default. The shared DiagramEditor
runtime loads on demand through AppKit. Its WebKit handler serves
`editor.html`, `adapter.js` and the raw DEFLATE streams in `vendor/`.
Only this signed built-in can frame the local canvas. The adapter caches
draw.io autosaves and commits inline labels before the host saves a file.
See [the plug-in protocol](../README.md) for the compatibility rules. No HTTP
server, Java runtime, npm install or network download is needed. The viewer
for Markdown and HTML has its own, separate WebKit configuration.

Click the tab bar eye to view the current diagram in draw.io's built-in
Presentation Mode. The adapter commits any active label to the model and
opens the presentation in the same frame. The embed protocol has no close
event, so the adapter watches the dialog's insertion and removal under
`document.body`. When updating draw.io, verify that the eye, Escape and
the dialog's close button all return to the editor in both languages.

The vendored files come from the [draw.io v32.8.3 release](https://github.com/jgraph/drawio/releases/tag/v32.8.3).
The checked-in vendor streams are unmodified. During packaging, `bundle_plugins.py`
adds an `App.main` callback in the bundled bootstrap to expose the editor instance
inside its own frame. The wrapper uses it for live theme and language changes.
No SDK is injected into the frame. When updating draw.io, test both directions
with a pending label, undo history and presentation mode.
The [upstream README](vendor/README.md), [Apache 2.0 license](vendor/LICENSE)
and [icon and stencil terms](vendor/STENCILS-LICENSE) ship with the bundle.
The latter restrict use of those assets with Atlassian products. See the
upstream README for the trademark notice.

To reproduce the resources from the repository root, run

```sh
curl -fL https://github.com/jgraph/drawio/releases/download/v32.8.3/draw.war -o /tmp/draw.war
python3 src/mac/tools/pack_diagram.py /tmp/draw.war
./src/build.sh
"build/mac/LightningText.app/Contents/MacOS/LightningText" --diagramtest --large-diagram
```

The packer verifies the published SHA-256 before extracting a fixed list
of resources. When changing versions, review the bootstrap dependencies,
refresh the pinned digest and license files, remove obsolete streams and
test both language and appearance combinations. The production build uses
the checked-in streams directly.
