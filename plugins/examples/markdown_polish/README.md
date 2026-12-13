# Markdown Polish · Markdown 排版

Use **Tools → Markdown Polish** in a plain text tab. The plug-in runs locally and only when invoked. It has no toolbar icon or separate window.

在普通文本标签的 **工具 → Markdown 排版** 中使用。适合写 README、整理笔记和引用多段文字。没有独立图标或窗口。可用 ⌘Z 撤销一次命令的全部改动。

| Command / 命令 | Use / 用法 |
| --- | --- |
| Quote Selections / 添加引用 · ⌃⌘B | Prefix each selected line with `> `, or start a quote at the caret. 支持多个选区。 |
| Remove One Quote Level / 去掉一层引用 | Select the quoted lines including their markers. 选中包含引用符的行，删除最外层引用。 |
| Wrap as Inline Code / 包裹为行内代码 · ⌃⌘K | Choose a delimiter longer than any backtick run inside the selection. 自动避开选区内的反引号。 |
| Insert Table of Contents / 插入目录 | Insert at the primary caret or replace the primary selection. 在主光标插入，也可选中旧目录后更新。 |

The contents command reads the whole document. It recognizes ATX headings such as `## Install` outside fenced code, includes levels 1–3 by default and numbers duplicate anchors. Adjust **Deepest heading in contents** in plug-in settings. It targets simple Markdown headings. Inline markup, unusual punctuation and renderer-specific anchor rules can produce different links.

目录命令会读全文，识别代码围栏外以井号开头的标题，默认收录一至三级，可在插件设置中改为 1–6 级。重复标题会加数字后缀。复杂行内格式、特殊符号及不同渲染器的锚点规则可能影响跳转。选区命令按所选片段处理，引用整行时请从行首开始选择。

## Install / 安装

From the repository root, run the command below or use `markdown_polish.zip` from the macOS 1.0 disk image.

```sh
python3 src/mac/tools/pack_plugin.py plugins/examples/markdown_polish "$TMPDIR/markdown_polish.zip"
```

Choose **Settings → Plug-ins → Install ZIP…**. Review the listed scopes and grant `text.edit`. You can revoke access or uninstall at any time.

可直接使用 1.0 磁盘映像里的 `markdown_polish.zip`，也可从项目根目录执行上面的命令打包。在 **设置 → 插件 → 安装 ZIP** 中选择压缩包，核对命令范围后勾选读取和修改当前文本。可随时撤销授权或卸载。
