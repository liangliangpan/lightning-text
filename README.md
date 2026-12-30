[简体中文](readme_cn.md)

<!-- online-only -->
<p align="center">
  <img src="screenshots/LightningText.png" width="112" alt="LightningText icon">
</p>
<!-- /online-only -->

# LightningText

A native macOS text editor for inspecting large logs, comparing API responses and writing technical notes. Swift, AppKit and Core Text handle everyday editing. WebKit loads on demand for previews, diagrams and web plug-ins.

[Download 1.0 for Apple silicon](https://github.com/liangliangpan/lightning-text/releases/tag/v1.0) · [User guide](GUIDE.md) · [Performance report](report/sublime_text_comparison.en.md) · [Plug-in protocol](plugins/README.en.md)

<!-- online-only -->
![A Swift file with syntax highlighting, tabs, line numbers and a minimap](screenshots/editor.png)
<!-- /online-only -->

Open a project with **⌘O**, press **⌃⌘S** to show the sidebar and switch between **Files**, **Search** and [**Git**](#stage-and-commit). This guide covers **1.0 Build 42**. Check **About LightningText** for your installed build. The [1.0 release page](https://github.com/liangliangpan/lightning-text/releases/tag/v1.0) links to the exact source revision of the current installer.

## Try it on a real request

1. **Find the request ID.** Choose **Tools → Monitor File from End…** for a large UTF-8 log or right-click a file in the sidebar and choose **Monitor from End…**. This reads the tail without opening the full file. Double-click a row for context at its byte offset. For a log already open in the editor, use **Tools → Log Monitor Mode**. Filter by text, case or regex, exclude matches and pause auto-scroll. The monitor tracks appends, truncation and rotation. Pause scrolling to count new rows while you read. Click the limits beside the status to edit them. Its adjustable limits default to the latest 50,000 lines or 16 MiB of text before filtering, whichever comes first.
2. **Replay the request.** Open the bundled **Postman** tool from **…** on the tab bar. Import cURL, select an environment and press ⌘Return to send. Review the HTTP permission first. Authentication values you explicitly remember are stored in plain text.
3. **Check what changed.** Copy each response into a separate tab. Right-click one tab to mark it as **Diff Source** and choose **JSON Diff Target** on the other. Reordering object keys produces no diff. Array order and numeric spelling still matter.
4. **Write it up.** Paste screenshots into Markdown and save to place them in a nearby `assets/` folder. Use the eye icon for a full preview or press ⌘\ for a live split. Markdown and HTML previews can load remote resources automatically.

<!-- online-only -->
| Search within a document | Explore nested JSON and copy paths |
| --- | --- |
| ![Find panel with highlighted matches](screenshots/find-panel.png) | ![JSON tree and JSONPath search field](screenshots/json-tree.png) |
<!-- /online-only -->

## Install or build

The [1.0 DMG](https://github.com/liangliangpan/lightning-text/releases/tag/v1.0) targets **Apple silicon running macOS 13 or later**. Check its SHA-256 against the release page, open the image and drag LightningText to Applications. The app is ad hoc signed and has not been notarized by Apple. macOS may block the first launch.

On the `macos_12.7` branch, source builds target **macOS 12.0 or later** and follow the build machine's architecture (x86_64 on Intel Macs).

The WebKit features are pinned for macOS 12.7: Markdown and AI Hub render Mermaid with 10.9.0, and Super Q uses a compatibility-patched Three.js r187. Some newer Mermaid syntax is unavailable.

For a local build, install Xcode or the Command Line Tools with Swift 5.9 or later, Python 3 and a current stable Rust toolchain with Cargo. If the Command Line Tools lack SwiftPM's manifest module, the build wrapper falls back to a standalone Swift toolchain under `~/Library/Developer/Toolchains/`. The first build downloads the locked Rust dependencies. The app runs without Rust installed. From the repository root run

```sh
./src/build.sh release
open build/mac/LightningText.app
```

The script assembles the editor, helpers, offline assets and bundled plug-ins. Open **Help → LightningText README** for offline documentation and benchmark charts. Screenshots stay in the [GitHub gallery](https://github.com/liangliangpan/lightning-text/tree/main/screenshots). The link at the bottom of **About LightningText** opens the project on GitHub. For debug builds, the `lt` launcher and migration from Sublime Lite, see the [user guide](GUIDE.md).

Starting with Build 2, choose **LightningText → Check for Updates…** to check GitHub manually. Only **Update and Restart** downloads and installs an offered build. There are no startup or scheduled update checks. If your copy lacks this menu, use the DMG.

## Custom themes

Press **⌘,** to open Settings. In **Appearance**, preview editor and console fonts independently. Click the gear beside **Theme** for the full palette. **Quick colors** appears only for custom themes.

1. Select **Duplicate** to start from Monokai, Light or a saved custom theme. Both built-ins are read-only. A saved copy can also be renamed and edited directly.
2. Enter a unique name. Choose a group such as Editor, Syntax, Tabs or Minimap. Pick colors or enter `#RRGGBB` or `#RRGGBBAA`. The curved arrow restores an individual inherited color.
3. Check the sample on the left. **Save & Apply** activates the theme. **Cancel** discards the draft.
4. To remove a saved custom theme, click **Delete…** and confirm. If the theme is active, LightningText switches to its built-in base.

Copies are independent. Existing color overrides on a built-in theme migrate to a custom copy. You can switch the interface between English and Simplified Chinese in the same settings pane.

<!-- online-only -->
![Editing a copy of Monokai with a live sample and hex color fields](screenshots/theme-editor.png)
<!-- /online-only -->

## Project files and Git

Open a folder with **⌘O**. Use **File → New Window** (⇧⌘N) to keep another project, its tabs and its drafts in a separate window.

Drag one or more files from Finder into the window to open each in a tab. Binary files open in Hex mode. Dropping an already open file selects its tab and keeps any unsaved edits.

Drag a folder from Finder into a LightningText window or onto its Dock icon. The **Files** panel opens and expands the folder as the local project root. Open tabs and unsaved edits stay in place.

Drag the sidebar edge to save a width for this project. Double-click it to restore the default. Open tabs with matching names include their parent folder. On relaunch, each open window returns to its own position and size. If you close one of several windows, the next new window reuses that space with a blank tab.

- Right-click the local root in **Files** and choose **Close Folder** to remove its tree from this window. Open tabs, unsaved edits, running console sessions and SSH connections stay intact. Use **⌘O** to open a folder again.
- Right-click a tab and choose **Reveal in Sidebar** below **Reveal in Finder**. The Files panel expands the folders and scrolls to the file. The command is disabled for tabs outside the current project tree.
- Right-click an item in **Files** to create, rename, copy, paste or reveal it in Finder. Press Return to finish a rename or Esc to cancel. Drag onto a folder to move. Moves and transfers to the Trash ask for confirmation.
- Right-click a folder or the project root in **Files** and choose **Show Git History**. Select a commit to see which files changed under that folder. Click a file to compare versions or double-click to open its own history.
- Right-click a file or its tab and choose **Show Git History**. Filter by author, message or hash, compare the two sides of a change or read an earlier version. Save edits, refresh **Working tree** and enter a message to commit just that file locally. Other staged files stay staged. Requires Git. Git is always enabled. There is no switch in Plug-ins or icon on the tab bar.

<!-- online-only -->
![Git History showing a change to the retry limit, with the previous and new lines side by side](screenshots/git-history.png)
<!-- /online-only -->

### Stage and commit

1. Select **Git** in the sidebar. Click the repository name to choose a different worktree. Click the branch name to search local and remote branches or create a branch from HEAD. The list covers the whole worktree, even when the project is a subfolder.
2. Save your edits. Click **+** beside a file in **Changes** to stage it, or **−** in **Staged Changes** to unstage it without discarding edits. The same controls beside a group apply to all its files.
3. Click a filename to review a read-only diff in the editor. **Changes** compares the index with the saved file. **Staged Changes** compares HEAD with the index, including changes staged elsewhere. A partially staged file appears in both groups. Double-click to keep a comparison open.
4. Type a message, click **Commit** or press **⌘Return** in the message box, then confirm. Only staged versions enter the local commit. Your remaining edits stay on disk. No push runs automatically.

Use the arrows to jump between changes, switch between side-by-side and inline views, or stage or unstage the whole file. Click the file icon to edit the original. For merge conflicts, review **Ours** and **Theirs**, then open the working file to resolve them. Right-click a file for history or **Discard Changes…**. Confirming restores the staged version or moves an untracked file to the Trash.

The arrows beside the branch show incoming **↓** and outgoing **↑** commits based on the last fetch. Use the cloud button to **Fetch**, **↓** to **Pull** by fast-forward, or **↑** to **Push** or publish a new branch. The menu beside **Commit** offers **Commit & Push**. If the push fails, the local commit is kept. Retry with **↑**. Remote actions use your existing Git credentials and run on demand.

Beside line numbers, green bars mark additions, blue bars mark edits and red triangles mark deletions since HEAD, including unsaved edits. Large files skip these markers. Use refresh after external changes. Check the staged list again if the branch or index changes. Only use repositories you trust because Git may run local hooks.

## SSH folders and console

Use **File → Open SSH Folder…** with an SSH alias or `user@host`, an optional port and a directory. Verify new hosts in Terminal first. LightningText uses macOS OpenSSH, your SSH config and a key or agent. Expand folders on demand in Files. Create, rename and delete files or empty folders from their context menu. Server deletion is permanent.

The connection manager remembers the last 12 unpinned destinations on this Mac. Give a connection a name, choose **Pin to top** and click **Save** to keep it handy. Double-click an entry to reconnect. Each folder on a host has its own entry. Passwords and keys stay out of the list.

To upload a local directory, right-click the destination in Files and choose **Upload Folder…**. A separate background connection keeps the browser and monitors available. Track file counts and bytes or cancel from the status bar. The folder appears under its final name after transfer. Hidden files are included, links are skipped and existing folders are never merged.

**Which machine is active?** Files labels the two roots when a remote folder is connected. Git uses a local repository. Folder search scans local paths. Choose `<open files>` to include remote tabs, or `<current file>` to search just the selected tab.

Open remote text files up to 16 MiB. **⌘S** saves a snapshot in the background. Later edits stay unsaved. The server must support atomic rename. A recovered remote draft keeps its origin and original content digest. Reconnect explicitly before saving. A content mismatch blocks the write. **Save As** makes a local copy. For a large UTF-8 log, choose **Monitor from End…**.

### Console

Click **Console** in the status bar or choose **View → Show Console** (Control + backtick). Click **+** for a new local zsh or SSH session. Switching folders with the panel open selects or creates a session for that destination. A dot marks activity in another tab.

- Drag the top edge to set the height. Double-click it to reset. Moving away from the edge clears the resize cursor, even without a click.
- Click the far-right chevron to hide the panel and keep jobs running. **×** beside the active tab ends that session directly. Detached remote jobs can survive disconnection.
- Press **⌘K** in the console to clear the display. The circular arrow restarts the shell. Restarting, disconnecting SSH, closing a window or quitting asks for confirmation for detected local jobs or live SSH sessions.

Click a diagnostic such as `Sources/Store.swift:42:7` to jump to the source. Drag to select output as usual. Relative local paths use the shell’s current directory, then the session’s starting folder. SSH links resolve inside the connected remote folder.

## Everyday editing

| Task | Shortcut or menu |
| --- | --- |
| Navigate to a file, symbol in the current file or line | ⌘P, ⌘R, ⌃G |
| Search declarations across the local project | ⇧⌘R |
| Search commands in English or Chinese | ⇧⌘P. Try `terminal`, `ssh` or `tail`. **Help → Keyboard Shortcuts** opens shortcut settings |
| Show or hide the sidebar | ⌃⌘S or, in the text editor, ⌘K then ⌘B |
| Focus Files, Search or Git, even with the sidebar hidden | ⌃⌘1, ⌃⌘2, ⌃⌘3 |
| Search the project for selected text | ⇧⌘F. Use ⌃⌘2 to return to the current search |
| Select the next match or all matches | ⌘D, ⌃⌘G |
| Edit a rectangular selection | Hold Option and drag |
| Find or replace | ⌘F, ⌥⌘F. Use ⇧Return for a newline in the replacement |
| Change syntax highlighting | Click the language at the bottom right or choose **View → Syntax Highlighting**. The checkmark follows the current tab. Choose **Plain Text** to turn colors off. The choice survives saving and session restore. |
| Format JSON, XML or SQL | Right-click in the editor or use the Edit menu. Format SQL applies to selected text or the entire document. In an untitled plain-text tab, it enables SQL highlighting even if the formatting is already correct. ⌥⇧F formats JSON |
| Edit quoted CSV or TSV fields | Tools → Edit CSV Table, then Apply to Tab and ⌘S |
| Compare text or bytes | Mark a tab as the source, then compare another tab. Hex mode shows byte differences |
| Resume work | Quit with tabs open to restore drafts, selections and previews. Use named workspaces to switch projects |

To edit two files side by side, right-click the second tab and choose **Open on Right**. **View → Split Editor** (⌘\) opens a live preview for Markdown, HTML, SVG and Mermaid. Drag the divider to change the widths or double-click it to return to equal panes. Drag the preview divider all the way left to hide the source and back to reveal it. Press ⌘\ again to merge.

**Mermaid files**  Open a `.mmd` or `.mermaid` file for syntax highlighting. In an untitled tab, choose **Mermaid** from the language menu at the bottom right. Click the eye to preview the diagram offline, then press Esc to edit the source.

**Embedded diagrams**  Markdown preview and AI Hub render `mermaid` and `svg` code blocks offline, as well as embedded `<svg>…</svg>` drawings. Move the pointer over a diagram and click `</>` to see the source. Click a wide diagram to view it at its natural width. Invalid diagrams stay visible as text.

In Markdown preview, the top-right button switches between reading width and full width when space permits. Drag the divider at the right edge of a column header to resize that column directly in the page or in full screen. Double-click to reset it. Both views remember their own column widths until the document is rendered again. These adjustments leave the Markdown source unchanged.

Hover over a horizontally scrollable table and click its top-left button to expand it. The header stays in view and the horizontal scrollbar stays at the bottom of the window whenever columns overflow. Click the top-right button or press **Esc** to return to your place.

In **Search**, use the chevron to reveal replacement and the filter button for scope, include/exclude patterns and **Include large files**. Unopened files over 16 MiB are skipped by default. Click the skipped count for paths and reasons. For large UTF-8 files, a single-line literal search scans fixed-size blocks, even without line breaks. Regex, multiline queries and some encodings may need the whole file. Allow that explicitly for one search from the skipped list. Double-click a match to jump to its source. Results stop at 10,000. Truncated sets and sets containing large on-disk matches are read-only.

Press **⇧⌘R** and type a name or combine it with a path, such as `saveFile api.ts`. Return opens the declaration and selects its name. The panel scans supported local source files once per opening, includes unsaved edits and releases results when closed. [Scan limits](GUIDE.md#project-symbols) keep large projects responsive.

Use **⌘R** in Markdown to filter headings and jump in source or preview. **Tools → Compare Folders** compares relative paths and file contents. Double-click a pair for a read-only diff. **Settings → Keyboard Shortcuts** lets you search, record and reset menu shortcuts. The **Help** menu includes local examples, getting started and GitHub issue forms.

Recovery data under `$HOME/.lightning-text/` can include unsaved text.

Diagram and Mind Map start enabled with their icons hidden. Use the tab bar’s **…** menu to create an offline diagram or mind map. Right-click the tab bar background to pin either icon. Both editors follow language and theme changes immediately, keeping your edits and undo history. New mind maps start with the second preset, **Left to right**. Existing maps keep their layout. Press **⌘S** on the canvas or while editing a topic to save. The five icons after **Redo** let you switch between balanced, left-to-right, right-to-left, top-to-bottom and compact layouts. **Export** saves the full map as PNG, SVG, PDF or a Markdown outline, or copies it as an image.

Select a parent and click **−** to collapse the branch. The chevron shows the number of direct children. Click it to reveal one level, or ⌘-click to expand the entire branch. The blue **+** adds a child.

The **…** menu also offers timestamp and encoding conversions. Choose **LightningText → Theme** to switch palettes. Under **LightningText → Open in Preview**, enable Markdown, HTML, SVG and Mermaid independently. Existing tabs and restored sessions retain their own modes. **Settings → File Associations** includes .svg in the Web development group. To change only SVG, use Finder’s **Get Info → Open with → Change All** on an SVG file.

## Performance

On an Apple M6 with 16 GiB RAM and macOS 27.2, we launched LightningText 1.0 Build 11 and Sublime Text 4 Build 4215 with fresh profiles. Each number is the median of four runs.

| Workload | LightningText | Sublime Text |
| --- | ---: | ---: |
| Blank window appears | 146.0 ms | 261.9 ms |
| First text in a 100 MiB log, defaults | 240.5 ms | 849.3 ms |
| Same log with wrapping off in both apps | 238.0 ms | 760.5 ms |
| Main-process RSS after 5.5 s, 100 MiB log at defaults | 205.8 MiB | 237.7 MiB |

With **Include large files** enabled, LightningText found the only match at the end of a 96 MiB single line in **985.9 ms** with **95.9 MiB** peak process RSS (three-run medians). This test used a literal query on an unopened UTF-8 file.

See the [full comparison](report/sublime_text_comparison.en.md) for ranges, key-to-display latency, CPU usage, a separate Build 10 check and test conditions. The [guide](GUIDE.md#performance) also documents earlier benchmarks.

## AI Hub

The chat list shows time since last activity, such as **2m**, **10h**, **3d** or **8mo**. Hover to reveal the chat actions. Hover over your own message to see the local send time and copy the original text. Completed replies show the finish time and the duration of the turn, including time spent waiting for input. Hover over a time to see the date. Older messages without timestamps keep their original content.

When a supported agent asks a structured question, choose an option or enter your answer in the card. Press **⌘ Enter** to submit. This leaves drafts intact and keeps tool approvals separate. Ordinary questions in plain text still use the composer.

While an agent is working, type an update and press **Enter** to steer it. **Shift + Enter** inserts a line break. The square button stops the task and keeps your draft. Codex and ACP agents with native steering accept updates within the current turn. Other ACP agents stop the current response and continue in the same session, which can interrupt a running tool. Resolve pending approvals before sending an update.

Click the sparkle on the tab bar. **AI Hub** starts enabled and pinned. You can disable it in **Settings → Plug-ins**. Saved plug-in choices take precedence. By default, the service starts when you open AI Hub. It uses your local Codex, DeepSeek Harness, DSH Desktop, Qoder, Antigravity, OpenCode, Claude Code or Pi CLI, including supported desktop app installations. Each CLI needs its own sign-in or API configuration. Only use trusted directories and review tool permissions.

1. Use the model picker below the composer to choose a harness and model together. Each entry shows an icon, the harness in parentheses and the model name. Type to search across harnesses. Choose a working folder next to the model. New chats start in **default** (`~/Documents/aihub/`). AI Hub creates it on first use. Existing chats keep their working folders. **Add directory…** remembers a folder for future chats. The harness and folder lock after the first message. You can still switch models within that harness. Model and reasoning choices follow the CLI's reported capabilities. Opening AI Hub loads cached models, then checks each installed CLI in the background. DSH combines its official catalog with supported custom models from DSH Desktop. Explicit ACP settings take precedence.
2. Click **+** to attach images and files. Review or remove them before sending. Small text files include their contents. Images include a local path and, when supported, a scaled preview. **Path only** means the agent needs local read access. Reopened drafts and retries keep paths without image bytes. Right-click text and choose **Send to AI**, or type **@** to attach context. Review the draft before sending. Click a web link in a reply to open it in your default browser. Hover over the title to see the destination. Click a local Markdown link in a reply to open a separate preview window. Option-click a Markdown file in the working folder to preview it in the right panel. Click a PNG or JPEG file link to open it in **File preview**. Right-click in **Files** or **File preview** to copy the full path or reveal a local item in Finder. Local HTML links use the default browser. Other files outside the working folder open in a LightningText window. Compare suggestions in the native diff window. **Open in a new tab** below a completed reply opens a Markdown preview. Press Esc to edit the source. On a Mermaid block, the same button previews the diagram in a new tab. Esc reveals the raw Mermaid source. Other code blocks open for editing.
3. Hover over a chat title and click the pin to pin or unpin it. The chat menu also offers grouping, renaming and export. Drag a pinned chat up or down to reorder the top list. AI Hub saves that order on this Mac for each host. Workspaces, groups and Recent keep the most recently active chats first. Both entries open the same chat and share its unread status. The ring shows context usage when available. The resource panel covers CLI processes launched by AI Hub and shows quotas only when reported. History and working directories are stored locally in an unencrypted SQLite database under `~/.lightning-text/aihub/`. Deleting a local conversation keeps its original CLI session.

4. A spinner beside the chat title indicates work in progress. A dot marks an unread result. Open the chat to clear it. Chats open with up to 60 recent entries. Click **Load earlier messages** to request up to 200 more at a time. Long entries can reduce the page size.
5. When Qoder needs authorization, click **Sign in to Qoder**. The button disappears once the CLI reports a connected account or a chat succeeds. Complete authorization on the browser page opened by the CLI. Access to a model depends on your account. Signing in never resends a message. To set reasoning effort, choose a supported [Qoder model](https://docs.qoder.com/cli/model) such as **Ultimate**. The menu shows the levels reported by the CLI. **Auto** manages reasoning automatically.
6. Click **Branch chat from here** below a completed reply to try another direction. The new chat includes everything through that reply, with its model, reasoning effort and working folder. Later messages and unsent drafts stay in the original chat. Click the source link to return. Branches inherit the source chat’s current Full Access setting. To continue with another installed harness, choose it in the branch menu, review either the locally extracted summary or the complete history through that reply (up to 512 KiB), and remove sensitive details. The new chat uses the target harness defaults. Your next message includes the reviewed context and the usual global memory. No prompt is sent on creation. On a remote host the transfer appears in a local draft for the new remote chat. Add instructions before sending. The destination must support Full Access when the source uses it.

After an interruption or failure, open the local chat and choose **Review & continue**. Check the recorded steps against the actual project. Resume the original CLI session when available, or edit the summary to start a new thread in the same chat. Confirm the continuation request yourself. Restarting does not replay commands, approve tools or resume a process mid-command. Unsent drafts stay intact.

Open **Harness preferences** and click the chart beside a harness for diagnostics. A local connection test checks the CLI and model catalog without sending a chat message. Missing data stays unknown. Enable optional macOS notifications in **Settings → Background service** while LightningText is running. Notifications omit chat content and are suppressed for the focused chat.

Chat search starts hidden. Click the magnifying glass beside **New group** or press **⌘F** to focus the search box. Click the highlighted button again or press **Esc** in the box to clear the filter and show all chats.

**Git worktrees.** In Git projects, requests about worktrees also carry binding instructions on resumed turns. For a task spanning repositories, the chat follows the repository where you started it. The agent manages auxiliary worktrees with explicit paths. When the agent omits the bind command, AI Hub checks successful `git worktree add` operations at the end of the turn. Only one newly created checkout from the original repository can be selected automatically. Multiple matches, ambiguous commands and requests to keep the current directory skip this fallback. Paseo keeps the workspace ID and name when the active chats share a directory. Different checkouts appear separately under the project until their paths match again.

Ask your agent to create a worktree and bind the chat to it. The agent runs `aihub workspace bind /absolute/path/to/checkout` inside the active chat. The chat stays in its original group and a branch icon marks it in the list. Hover over the title to see the path. Files and Changes follow the checkout on Mac and Paseo. The agent must still run commands in the intended directory. Use **Return to project directory** in the idle chat’s menu to clear the binding without deleting the worktree.

Hover over a workspace heading and click **+** to start a chat in that folder. A chat started from a named group stays in that group. Expand **Recent** below the workspaces to see the seven most recently active unarchived chats, newest first. Drag the right edge of the chat list or the left edge of the preview to resize them independently. Double-click a divider to reset its width. Use Tab and the arrow keys for keyboard adjustments.

In **Usage & quota**, each harness shows remaining percentages and progress bars next to its name. Hover or focus the row to see CPU usage, resident memory, used and remaining percentages, and local reset times when reported.

**OpenCode, Claude Code and Pi.** AI Hub runs these tools locally through ACP. Install only the tools you use, configure their credentials in the CLI, then rescan in Harness preferences. The app does not install packages or copy keys between providers.

| Harness | Executables on PATH | Controls |
| --- | --- | --- |
| OpenCode | [`opencode`](https://opencode.ai/docs/acp/) | Native `opencode acp`. Full Access sets `OPENCODE_PERMISSION` for that process. Select a reported mode such as Plan for a different policy. |
| Claude Code | [`claude-agent-acp`](https://github.com/agentclientprotocol/claude-agent-acp) and its compatible Claude Code runtime | Uses the adapter’s models, thinking levels and native permissions. Full Access requires `bypassPermissions`. |
| Pi | `pi` and [`pi-acp`](https://www.npmjs.com/package/pi-acp) | Full Access only. Thinking levels are separate from permissions. Restricted phone connections cannot start Pi. |

The optional bridges are available via `npm install -g @agentclientprotocol/claude-agent-acp` and `npm install -g pi-acp`. OpenCode and Claude Code report per-turn token totals when available. Pi reports context usage only.

**DeepSeek Harness** and [**DSH Desktop**](https://github.com/dataelement/dsh-desktop) share a whale icon and have separate entries in the model picker. DeepSeek Harness uses the CLI bundled in DeepSeek Harness.app or a global `dsh`. DSH Desktop uses its own packaged runtime and model settings in `~/Library/Application Support/dsh-desktop/harness/`. Unavailable harnesses stay hidden. Configure each account in its own app. Defaults, sessions and credentials stay separate.

Expand a DeepSeek Harness or DSH Desktop action to see the arguments and text result, including errors. During multi-step work AI Hub also asks the model for brief progress updates. Tool previews are limited in length and saved in chat history. Common credentials are masked, but previews can still include sensitive data from files or commands.

After installing or updating a harness, select **Local** and open **Usage & quota → Harness preferences**. Click **Rescan installed harnesses** at the top. The list updates in place and keeps your unsaved changes. A chat created with DeepSeek Harness requires that harness or the global CLI to resume.

The selector and usage panel show installed CLIs only. After installing a CLI, click **Refresh models and usage**. Antigravity quotas require [agy 1.5.22 or later](https://antigravity.google/docs/cli/reference/). If a CLI is removed, its chats remain available for reading and export.

AI Hub first checks desktop apps in `/Applications` and `~/Applications` for a bundled [Antigravity CLI](https://antigravity.google/docs/cli/acp/) (`agy`). If none is bundled, it falls back to `agy` on your PATH and in standard locations such as `~/.local/bin` and `~/.gemini/bin`. An editor launcher alone does not enable Antigravity. AI Hub starts `agy acp` on demand and reuses the CLI’s sign-in. If the CLI needs authentication, click **Sign in to Antigravity** to continue with Google. The button disappears when AI Hub confirms the connection.

**New main chats start in Full Access.** Codex, DeepSeek Harness, DSH Desktop, Qoder, Antigravity, OpenCode, Claude Code and Pi can run commands, use the network and change files outside the working folder without individual approval. Use trusted folders and switch modes before sending if needed. Existing chat permissions are preserved. A branch inherits the chat’s current Full Access setting. Child agent permissions are separate. Qoder must report a compatible mode.

Chat text, the composer and preview track the editor font size. Use **⌘+**, **⌘−** or **⌘0** to enlarge, reduce or reset it. The sidebar and controls use the interface font size as a base and scale with editor zoom.

During a turn, AI Hub streams replies, shows plans and groups tool calls. Click a group to see earlier actions. Scroll up to pause following the reply, then use the down arrow to return to the latest output.

Quit with AI Hub selected to reopen it on the same conversation. Each window can have one AI Hub tab. LightningText processes using the same profile share one local connection manager. Closing the tab keeps running and pending turns alive. Reopen AI Hub to rejoin a live chat. With background service off, the helper exits once sharing is off, all clients have disconnected and all tasks have ended.

### Shared scratchpad

Click **Shared scratchpad** next to **Schedules** at the bottom of the AI Hub sidebar to edit a Markdown note, review its history or append a reply. Changes sync automatically. Each Mac starts with a separate local note.

On Mac, click the paperclip, drop files or paste an image into the note. Switch between Markdown and preview with the eye or pencil. In preview, click an image or document to view it. Use the attachment menu to save a copy, copy the file, add it to a local AI draft, or remove that occurrence from all synced devices. Attachments are separate from the 256 KiB text limit. If a transfer stops, retry it or select the same file again to resume.

Update the primary Mac and any forwarding Macs to Build 56 or later. Paseo 0.21.5 can show image thumbnails, file cards and small text files. Tap to expand or hold to remove. On a Mac running Build 57 or later, the paired phone can try **＋ → Photos, Camera or Files**. Selection and camera availability depend on the phone’s WebView and permissions. Build 59 starts each upload with three blocks in flight and adjusts between two and ten based on confirmed speed and latency. Uploads preserve the original bytes supplied by the picker. Keep the note open until synced. Use a Mac to save originals or preview Office documents. Under **Settings → Shared scratchpad** on the primary Mac, adjust the default 50 MiB per file, 1 GiB total and seven-day retention after the last reference disappears from the note and its history. Clearing the local download cache leaves the primary files intact.

To share one note, open **AI Hub → Settings → Shared scratchpad**. Choose **Local** on the primary Mac. On every other Mac, add the primary Mac under **Hosts** and select it as the scratchpad sync host. Connect directly to the primary Mac. Switching leaves original notes and histories in place. Changing the chat host has no effect.

In Paseo 0.21.5 or later, approve `lightningtext-scratchpad` for each trusted host and open **Plugins → Shared scratchpad** in the sidebar. Check **Sync host** above the note. Every Full Access client paired with a forwarding Mac can read and edit the selected note and access its history. Keep Paseo open until edits sync. If the primary Mac is offline, syncing pauses.

### Switch Paseo hosts (experimental)

Choose **Hosts** in the lower left, then **+**. Enter a name, paste a pairing link or the text from a Paseo QR code, and enter the password if required. Direct connections accept a trusted `wss://` server or a loopback address such as `ws://127.0.0.1:6767`. Hover over a connected host and choose **Set as default**. A checkmark and the name at the bottom show the current host. The green dot indicates a connection and the number is the latest round-trip time. A gray dot means disconnected. **Local** starts selected and cannot be renamed or removed.

Click the **host name** in the lower left to switch directly. The menu lists Local and connected hosts, with a checkmark beside the default. Use the arrow keys and Return to select a host, or Esc to close the menu. Selecting a host makes it the default and restores the last chat you viewed there. If you had no chat selected or that chat is gone, the conversation area opens empty.

New remote chats prefer **Full Access** when the connected host offers that mode. In this mode the agent may run commands, use the network and modify files outside the project on the remote machine. You can choose a different mode before sending. Existing conversations and explicit agent modes keep their permissions.

The counters below **New chat** show activity across online hosts. In a task menu, switch between all online hosts and this host. The scope is saved on this Mac. **Waiting** lists questions, **Running** counts work in progress and **Review** lists unread outcomes including failures and interruptions. Approvals and queued chats appear on a separate line when needed. Click a counter, then a title to open the conversation. Search, pins and Recent do not change the totals. Archived chats are excluded. The right edge of each row shows the harness icon or the team symbol for collaborative chats. On the left, a spinning ring indicates work in progress, a question mark indicates a pending question and a dot marks an unread reply.

All windows using the same profile switch projects, workspaces, models, agents and chats together. Running tasks stay on their original hosts. Sending pauses on disconnect. AI Hub retries the connection and you can always switch back to Local. Use paths on the server to add remote projects. Remote drafts last for the current connection. Local attachments, the memory panel, delegation, background settings and phone pairing are available on Local.

AI Hub stores addresses and passwords unencrypted in `~/.lightning-text/aihub/hosts.json` with mode `0600`. Add only trusted hosts and keep this file private. Removing a host deletes the connection settings and leaves projects and chats on the server.

### Harness preferences and context

Click the **Usage & quota** heading or arrow to collapse or expand the panel. Each compact icon shows the lowest remaining percentage across active quota windows. A dash means no data. Hover or focus an icon to see all windows, reset times, CPU and memory. The app remembers the layout.

Click the sliders beside Refresh in **Usage & quota**. Each host has separate preferences on this Mac. Turn off **Show in sidebar and picker** to hide a harness from usage, the chat model menu and model search. New drafts use the first visible harness if their selection is hidden. Existing chats keep the original harness and model. Show it again to change models. The three buttons at the bottom open Settings, Hosts and Schedules. Hover for their names.

Choose a model and a reasoning effort. Switch models to set other effort levels before saving. The last selected model becomes the default for that harness. New chats apply the saved effort for the selected model. Existing chats, agent profiles and scheduled jobs keep their own settings.

Open **Context & compaction** under a specific local model. AI Hub uses controls offered by the agent and supports these additional settings. Leave fields blank to follow the harness.

| Harness | Settings for new chats |
| --- | --- |
| Codex | Context window and auto-compaction threshold in tokens |
| DeepSeek Harness / DSH Desktop | Context window for official, account and imported Desktop models, automatic compaction on or off, threshold from 17% to 99% |
| Qoder | 200K, 400K or 1M tokens where supported by the model and plan |
| Antigravity | Auto-compaction threshold such as `80%`, `400000`, `800K` or `0.5M` with agy 1.5.32 or later |

The initial model's settings stay with the chat on resume and do not apply to a different model. A larger value cannot increase model capacity. DSH can compact early to reserve space. A smaller window or higher threshold can reduce the available output and summary length. Remote hosts manage their own context settings.

When the agent reports compaction, AI Hub highlights the context ring and shows **Compacting context** in the progress line. The indicator clears on completion or interruption. A high token count alone never triggers the indicator.

### Schedules

Choose **Schedules** at the lower left. On **Local**, filter by source, harness, status or keyword. The source identifies the scheduler. For example, a Paseo task that runs Codex appears under **Paseo** and matches the **Codex** harness filter.

- **AI Hub** manages schedules created here. Select a task to review runs, edit it, pause, resume or confirm deletion.
- **Codex** shows local Codex automations and any imported account snapshot, both read-only. Choose **Codex account → Copy request**, run the request in ChatGPT and paste the returned JSON array into AI Hub. **Replace snapshot** saves the task names, rules, states and run times on this Mac. Import again to update, or paste [] to clear. Refresh rereads local data only. Use **Manage in ChatGPT** for live account settings.
- **Paseo** shows schedules from this Mac’s standalone Paseo installation. With the CLI and daemon available, edit the name, prompt, cadence and run limit or pause, resume and delete a task. Use Paseo for execution settings.

External schedules stay with the original scheduler. Switching to a remote host shows only that host’s Paseo schedule list. The back arrow returns to the chat.

Choose **New schedule** to send prompts into an existing chat or start a new chat on each run. Set an interval of at least one minute or a five-field cron expression and time zone. For example, `0 9 * * 1-5` in `Asia/Shanghai` runs on weekdays at 9 a.m. You can limit runs or specify an end date. Saving does not immediately start a run. An existing chat keeps its permissions. Check the prompt and folder before enabling Full Access.

Local AI Hub schedules run while this Mac is awake and the AI Hub service is running. Enable persistence under **Settings → Background service** to keep running after the editor quits. On restart the service skips missed times. A busy target chat causes a failed run and keeps its draft. Pausing leaves a running turn intact. Deleting removes the schedule and its run log and keeps existing chats. Other hosts must support Paseo schedules. Managing this Mac’s schedules from another device requires sharing with Full Access.

### Chat with an agent

Choose **Agent** below the composer or click **+** next to a role under **Settings → Agents**. A new chat keeps a snapshot of its role instructions. Subsequent edits apply to new chats. When phone sharing allows Full Access, enabled roles sync both ways with Paseo Agent Profiles. Each phone Agent has its own conversation. Messages sent through this Mac’s AI Hub load its latest `Agents.md` and explicitly referenced notes. Other servers handle their own memory.

### Pair a phone (experimental)

Open **AI Hub → Settings → Phone pairing** and click **Start sharing**. Add a server in Paseo, scan the QR code and enter the password shown separately on the Mac. Paseo and the desktop use the same AI Hub project registry, including the default folder. On the phone, `~` represents your Mac home directory. Add existing folders, create new ones or start multiple workspaces per project. Removing a project archives its chats and keeps its files. In Build 60, open **Files** on a Full Access connection to browse registered folders and read files up to 4 MiB. Open **Changes** to inspect uncommitted changes or compare with the base branch. The diff refreshes while subscribed. Both panels are read-only. Remote terminals and Git write operations are unavailable.

To pair another Mac, choose **Copy pairing link** on the QR screen and paste it into **Hosts → +** on that Mac. Then choose **Show password → Copy password** and paste it into the password field. Keep the clipboard private. To correct a saved password, choose **Update connection** on the host row and re-enter both values. **Reconnect** retries the saved credentials.

After authentication, **Phone pairing** lists each active connection with its device, app, authentication method, access level and connection time. Device names, system versions and app details come from the client. Older clients may report only their type. The local server determines access. Disconnecting removes the row.

Sharing starts off. New phone chats default to Full Access. Uncheck **Allow Full Access** to disable it and hide elevated and team chats. The connection uses the [Paseo relay](https://paseo.sh/terms). Anyone with both codes can run agents. Agent tools can access other files under their own permissions.

**Remember pairing** is selected by default. The credentials are stored unencrypted in `~/.lightning-text/aihub/paseo-*.bin`. Only your account can read and write the file. Keep it private and exclude it from shared backups. Uncheck this option for a temporary pairing that ends when the helper stops.

Under **AI Hub → Settings → Background service**, use **Start server** or **Stop server** in the **Paseo Server** section. Confirm access in **Phone pairing** the first time. Once started, the server stays available after quitting the editor and while no phone is connected. Saved pairings resume with their original permissions when AI Hub or LightningText starts. Stopping disconnects all phones and turns off automatic reconnect. Start again to reuse the same pairing. To delete it, stop the server, select the permission in **Phone pairing** and confirm **Forget pairing**.

**Keep AI Hub running in the background** also keeps AI Hub available when the server is stopped and all tasks are finished. Changing this preference preserves your choice to stop the server.

**Prevent automatic sleep** on the same page defaults to off. You can keep your Mac awake during tasks, during tasks or phone sharing, or whenever the service runs. Choose **While running tasks or sharing with a phone** to stay reachable between connections. By default this applies only on external power. The screen can still lock or turn off. Manual sleep or closing a laptop lid can interrupt work.

Each registered folder has a default workspace on the phone. New desktop chats use that workspace. Mobile chats in the same workspace have independent histories. The desktop sidebar groups by folder or custom group, so multiple mobile workspaces for one folder can appear together.

With Full Access, open a workspace’s sidebar menu in Paseo to pin or unpin it. Pins sync across clients connected to the same host and survive restarts. The desktop’s individual chat pins keep their own order.

In Paseo, rename or archive a workspace from the sidebar. Restoring a workspace also restores the chats archived with it. Chats you archived earlier stay archived. A chat can be archived, restored or deleted individually. Deleting a chat removes its AI Hub history and leaves the provider's own records in place.

Paseo 0.21.5 has no separate command for permanently deleting a workspace. To remove its entry, open **AI Hub → Settings → Archived workspaces** on the Mac. Deleting an archived workspace keeps its chats under **Archived** and leaves the project directory and files untouched.

### Multi-agent collaboration

For a one-off task, open **Multi-agent** below the composer. Under **Temporary agents**, expand a harness, check models and choose a reasoning level if available. The default model tracks harness settings. You can pick multiple models, with one reasoning level per model. **Other harness defaults** adds each installed harness’s default except the lead. Search by name or model, or use **Clear** to start over. Confirm with **Done**. New chats remember your last selection for review and keep delegation off until you confirm it.

New local roles and temporary teams in Full Access chats default to **Full Access**. Check the permissions shown when choosing a team. Temporary agents share one setting. For a saved role, change its delegation permissions under **Settings → Agents**. Existing roles and active teams retain their settings. Both the CLI and the built-in tool honor the selection when starting and resuming tasks. Choose **Read only** for inspection. **Workspace write** follows the harness’s permissions. **Full Access** requires explicit support and can allow commands and edits outside the workspace without prompting. Only grant it to trusted agents.

Ask the lead to have a child revise its previous work. It can use the child’s stable `sessionId` to continue with the same provider, model settings and permissions. Each turn has its own `taskId` and result. Use the arrows in the task details to review related turns. If the harness cannot resume, AI Hub reports the issue. It never retries as a fresh chat.

For a reusable role, open **Settings → Agents** at the bottom of AI Hub. Add a role named `Review`, describe when to use it and choose an installed harness, model and reasoning level. The role prompt is optional. Model and reasoning selectors can follow the CLI defaults.

- **Direct tasks**. Type `/Review Check the current changes` or use `/all Check the current changes` to pick several agents. Review the recipients before running. **Save & test** also asks before sending.
- **Automatic delegation**. Each chat starts with **Multi-agent** off. Enable it and select the agents the lead may call. The lead receives only the selected combinations or roles and their matching commands. Turning it off blocks new requests. You can stop existing tasks individually.
- **Progress and results**. Expand the task card or open **Agents** in the right panel to inspect output, approvals, usage and elapsed time. Closing the tab leaves tasks running. Stopping the lead also cancels its children. You can move the latest finished task to a separate conversation, which ends delegation to that child. Resuming depends on harness support.

Each child receives its task, working directory and shared memory. This can share information across providers and consume quota. Use trusted projects and keep secrets out of prompts. Read-only mode restricts direct writes to the project by the child process. External services and tools can have independent permissions. Edits remain subject to the harness's permissions. Keep the lead and child agents from editing the same files.

**Collaboration** defaults to six parallel child tasks per chat, eight globally, sixteen submissions per turn and a 900-second timeout. Previously saved limits still apply. The lead chat has a separate slot. Full Access children of a single lead can work in one folder concurrently. Assign different files to each worker. Writers from different chats and Workspace write tasks still wait for overlapping directories. Hover over a queued task or open its details to see why it is waiting. Only the lead can delegate via AI Hub. If a harness restricts command or socket access, use the direct task picker.

### Shared memory

The book button opens **Memory** in the right panel. AI Hub reads `~/.lightning-text/aihub/Agents.md` on every send across projects and agents. Keep short preferences here. The selected CLI and its provider can retain these contents. Keep secrets out of memory. The injected text stays out of the local transcript and export unless someone quotes it.

When you explicitly request a global memory update, AI Hub instructs the agent to edit AI Hub memory first and then the active harness’s own global memory. Preferences under 60 characters go in the index. For 60 characters or more, the agent creates or updates a Markdown note in `memory/` and links it from the index with guidance on when to use it, such as “For weekly reports, see [Writing](memory/writing.md).” Writes depend on the agent’s permissions and harness support. If the agent cannot edit AI Hub files, you can still review and save a proposal manually.

Open a note in the tree, then click **@** to include it in the next message. The pencil opens the file for editing. Removing the last link moves a previously tracked note to the Trash when AI Hub next reads the index.

On first use, AI Hub copies the old SQLite history from `~/.lightning-text/ai/` if the new database is absent. The original remains available for rollback.

## Extend and test

[**Super Q**](https://github.com/liangliangpan/super-q) (超级小Q) is an optional offline platform game with 32 courses in eight regions. It starts disabled. The game opens in Chinese by default. Choose **English** on the title screen or **EN** during play. Language, course times and high scores persist on this Mac separately from the standalone browser game. Enable it in **Settings → Plug-ins** and open it from **…** on the tab bar. Use ← → to move, Space to jump or swim, Shift to run or fire, and ↓ to crouch, dive or enter a marked pipe. Hold → against a side pipe or ↑ at a vine to find bonus rooms. Defeat each guardian by jumping on its core, using fireballs or touching the lit crystals in order. Press P to pause and L to choose an unlocked course. Each course has three collectible stars, including stars in bonus rooms. The course map shows which of the 96 stars you have collected. The game loads only when opened and saves progress locally.

Install trusted ZIPs from **Settings → Plug-ins**. To try the optional [Markdown Polish example](plugins/examples/markdown_polish/), install `markdown_polish.zip` from the DMG and review the requested text permissions. Right-click a selection for formatting commands or insert a table of contents from Tools. JavaScript text commands can appear in Tools, shortcuts and the context menu. Web plug-ins can provide document editors or tool tabs. Review the requested permissions before enabling them.

From Build 70, all plug-ins can ask the default browser to open HTTP and HTTPS links with `LT.openWebLink(url)`. Review the full address before approving a third-party request.

Starting with Build 49, API v2 tools and editors can request the optional `aihub.compose` permission and call `LT.aiHub.compose({title, text})`. Build 68 adds optional `cwd`, `harness` and `model` fields. AI Hub preselects matching options on the current host. You can change them before sending. [Draft API](plugins/README.md#31-向-ai-hub-投递草稿)

The [English plug-in protocol](plugins/README.en.md) covers manifests, grants, SDK examples, limits and compatibility. Sublime Text Python plug-ins and project files cannot be imported directly.

Run the suite from a logged-in macOS desktop. It checks the signed app first, then runs the full suite with a temporary Release build containing the test commands. Each check uses a fresh profile.

```sh
./src/build.sh release
python3 src/mac/tools/regression.py
```

See the [individual checks](GUIDE.md#verification-harnesses), [source layout](GUIDE.md#layout) and [screenshot gallery](GUIDE.md#screenshots).

## License

LightningText's original code is licensed under [GPL-3.0-only](LICENSE). Third-party components retain their own licenses. See [draw.io](plugins/draw_io/vendor/), [Mind Elixir](plugins/mind_map/vendor/) and the [preview libraries](src/mac/preview/vendor/README.md).
