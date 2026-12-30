# LightningText User Guide

[Overview](README.md) · [简体中文](readme_cn.md) · [Themes](README.md#custom-themes) · [Data tools](#data-tools) · [Performance](#performance) · [Plug-in protocol](plugins/README.en.md) · [Screenshots](#screenshots)

## Build & install

The [1.0 disk image](https://github.com/liangliangpan/lightning-text/releases/tag/v1.0)
contains an **arm64** app for Apple silicon, macOS 13 or later. Drag
LightningText to Applications. This release has an ad hoc signature and
has not been notarized by Apple. macOS may block the first launch.
Verify the SHA-256 published on the release page before opening a download.
The optional `markdown_polish.zip` on the disk image installs separately.

The deployment target on the `macos_12.7` branch is macOS 12.0. Build on macOS
with Xcode or the Command Line Tools, a Swift 5.9 or newer toolchain, Python 3
and current stable Rust with Cargo. If the Command Line Tools lack SwiftPM's
manifest module, the build wrapper falls back to a standalone toolchain under
`~/Library/Developer/Toolchains/`. A first build needs network access to fetch crates pinned in
`src/mac/aihub/Cargo.lock`. Cargo outputs default to `.build/aihub`.
Run `cargo test --locked --manifest-path src/mac/aihub/Cargo.toml` to check
the native AI Hub service. See the [AI Hub test instructions](src/mac/aihub/README.md)
for the isolated Paseo client test. The build script
compiles the native editor, generates the icon, packages offline resources
and signs the app locally. From the repository root, choose a command below.

```sh
./src/build.sh                      # Build the release app
./src/build.sh debug                # Build the debug app
./src/build.sh --run                # Build and open the release app
./src/build.sh debug --run README.md  # Open a file in the debug app
```

Build outputs are grouped by platform at the repository root. On macOS,
SwiftPM and toolchain caches live in `.build/mac/`. Both configurations write
the ad-hoc signed app to `build/mac/LightningText.app`. To install the
release, run `./src/build.sh` and copy the resulting app to Applications.

The WebKit features are pinned for macOS 12.7: Markdown and AI Hub render
Mermaid with 10.9.0, and Super Q uses a compatibility-patched Three.js r187.
Some newer Mermaid syntax is unavailable.

### Manual updates

**About LightningText** lists the version and build. From 1.0 (Build 2), **LightningText → Check for Updates…** queries the latest stable GitHub release on demand. The updater never checks in the background. **Update and Restart** downloads the matching architecture, verifies the GitHub SHA-256, bundle identity, signature, system requirements and version, and saves recovery sessions before replacing the app. Run it from a writable location. A failed download or an unsaved recovery session leaves the original app in place. If Launch Services rejects the replacement, the helper attempts to restore and reopen the previous copy.

For maintainers, increment `CFBundleVersion` in `src/mac/tools/build.sh` for each published build, including builds under the same version tag. Run `./src/build.sh release` and then `./src/mac/tools/package_dmg.sh`. Upload the resulting `LightningText-1.0-build<N>-macOS-arm64.dmg` unchanged to the stable `v1.0` release. The updater selects the highest build number for the current architecture. The original unnumbered 1.0 image is build 1. The SHA-256 is obtained from GitHub's release asset metadata. Ad hoc signatures do not authenticate the publisher independently of GitHub.

### Command line

Add the optional `lt` launcher to a directory on your PATH. The launcher
prefers the build in its checkout, then looks for an installed copy.

```sh
mkdir -p "$HOME/.local/bin"
ln -s "$PWD/src/mac/tools/lt" "$HOME/.local/bin/lt"
lt
lt README.md src/mac/Package.swift
lt src/mac/sources
```

Pass existing file or directory paths. The launcher forwards them to macOS
and does not read standard input.

### Upgrading from Sublime Lite

Quit the previous app before the first LightningText launch so its last edits
reach the recovery file. LightningText copies missing preferences, the session
and the plug-in directory from `~/.sublime-lite/` into `~/.lightning-text/`.
For earlier installations it also recognizes `~/Library/Application Support/SublimeLite/`
and prefers `Recovery/session.json` over `session.json`. It skips that fallback
when the previous app already completed the import. The one-time migration
preserves the originals and existing destination files. Old logs stay in place.

Existing mind maps, draw.io files and installed plug-ins remain usable.
The new bundle identifier is `com.local.lightningtext`. To associate files
with LightningText in Finder, use **Settings ▸ File Associations** after installation.

## Draft recovery and file changes

Editing schedules a local recovery snapshot after about two seconds. Editor
plug-ins send a content snapshot about one second after an edit to the
active tab, coalescing further edits within that interval. Inactive tabs
skip the one-second timer. Neither timer runs while idle.
The recovery writer skips unchanged sessions, including repeated flushes.
Quitting or closing the last window flushes the latest snapshot. The next launch
restores unsaved text, diagrams, plug-in documents, pasted images, hex edits, selections and the active
tab. After a crash, edits made since the last completed snapshot can be lost.
The undo history starts fresh after a restart.

Recovery copies live in
`~/.lightning-text/session.json` and `~/.lightning-text/windows/<UUID>.json` for additional windows.
These files are private to your user account and contain unencrypted draft contents.
Use **⌘S** to update the original document. Closing an individual modified
tab with **⌘W** still offers Save, Cancel and Don't Save. Discarding a tab
also removes it from the saved session.

macOS file and directory events monitor every open file, including atomic
replacements, deletions and recreations. The app also checks when it regains
focus or wakes from sleep. Clean files in either visible pane reload in place,
preserving selections, scrolling and Markdown, HTML, SVG or Mermaid preview. An orange dot
marks pending changes on a background tab. Select it to review the change.
The editor waits for input composition to finish before reloading.

For local edits you can keep editing, save a copy, or explicitly reload
the disk version. If the file disappears, its open contents are kept for
recovery. Saving an open file checks the current bytes against the original
version even if its size and modification time appear unchanged.

Saving through a symbolic link updates the target and keeps the link intact.
If the link points to a different file, the editor checks for a conflict.
For a dangling link, use Save As to keep a separate copy.

The editor recognizes GBK and GB18030 Chinese text after trying UTF-8.
For ambiguous text use **File ▸ Reopen with Encoding** on a saved file.
Edits preserve the detected or explicitly selected encoding and line endings.

## Tabs and files

Click **+** next to the last tab or press **⌘N** to create a tab. The diagram
button is pinned beside **+** by default. Pinned plug-ins follow the right
scroll arrow when tabs overflow. Drag empty tab bar space to move the window or double-click
to zoom and restore it.

**File ▸ New Window** (⇧⌘N) opens an empty editor with its own tabs, project and recovery file.
Closing one of several editor windows prompts for modified documents and removes that window’s recovery file.
The next new window reuses the position and size of the window you just closed.
On relaunch, each window left open at quit returns to its own position and size.

The sidebar and minimap each have a **×** button in their top-right corner.
Closing either immediately saves its visibility preference for the next launch.
Reopen them with **View ▸ Show Side Bar / Show Minimap** or the settings dialog.
Press **⌃⌘S** to toggle the sidebar. In the text editor, **⌘K** followed by **⌘B** also works.
Reopening the sidebar restores the last panel. Use **View** or the **Command Palette** (⇧⌘P)
to focus a specific panel, even when the sidebar is hidden. Drag the divider to save the width for this project. Double-click to reset it.
Search commands in either language or try `terminal`, `ssh` and `tail`.
**Help ▸ Keyboard Shortcuts** opens the shortcut editor.

| View command | Shortcut | Where the keyboard focus goes |
| --- | --- | --- |
| Show Files Panel | ⌃⌘1 | The file tree. The current file is revealed if it belongs to the project. Use ↑ and ↓ to move and Return to open a file or expand a folder. |
| Show Search Panel | ⌃⌘2 | The query field, keeping the current scope, filters and results. Use ⇧⌘F to search for selected text. |
| Show Git Panel | ⌃⌘3 | The changes list, keeping your commit message. If no repository is open, choose one in the panel. |

Repeating a command returns focus to that panel. **⌘1** through **⌘9** still select editor tabs.

To remove the local tree from this window, right-click its root in **Files** and choose **Close Folder**.
Files on disk, open tabs, unsaved edits, console sessions and SSH connections stay intact.
The folder stays closed across restarts. Select a folder with **⌘O** to show a tree again.
Use **Disconnect SSH** on the remote root to end that connection separately.

Right-click a tab and choose **Reveal in Sidebar** directly below **Reveal in Finder**.
LightningText selects that tab, opens **Files**, expands just its ancestor folders and scrolls to the file.
An empty or still-loading project, untitled tab or file excluded from the tree disables this command.

Right-click a folder in **Files** to create an item or search the folder. Rename in place with Return to accept
or Esc to cancel. Copy and paste use file URLs, including copies from Finder. A name collision creates a
numbered copy. Dropping onto another folder and moving to the Trash both require confirmation.
Moving a folder updates its open files across windows. Save or close modified files before trashing them.

### Git source control

Choose **Git** next to **Files** and **Search**. Click the repository name to choose a worktree
without changing the editor project. The clock opens repository history. Refresh rereads local
state after external Git operations. Click the branch on the second row to search, switch or create
a branch. Choosing a remote branch creates a local tracking branch. Save open edits before
switching or pulling. Git will refuse a switch that would overwrite local changes.

**↓** and **↑** show incoming and outgoing commit counts relative to the locally known upstream.
The cloud button fetches updates without changing files. **↓** pulls by fast-forward only.
If the branches have diverged, reconcile them in Git first. **↑** pushes the current branch
or publishes it and sets its upstream. With no upstream, the sole remote or `origin` is used.
The menu next to **Commit** includes **Commit & Push**. Review the destination before confirming.
If push fails, the local commit remains. Use **↑** to retry. Set up credentials in Git first.
The sidebar uses system Git and never polls the remote.

The text editor compares the buffer with HEAD after a brief pause, including staged and unsaved
changes. Green and blue bars mark added and edited lines. A red triangle marks a deletion.
Turn on line numbers to see them. Markers skip ignored new files, non-UTF-8 or binary baselines,
and text over 256 KiB or 8,192 lines. Hidden tabs release the cached baseline.

- **Changes** lists saved edits, deletions and untracked files. **+** stages a file or the entire group.
- **Staged Changes** includes the existing Git index. **−** removes a file or group from the index
  while preserving working files. After a partial edit, the same path can appear in both groups.
- **Commit** and **⌘Return** in the message box ask for confirmation before committing the staged
  versions locally. Save the selected files in every editor window and resolve merge conflicts first.
  If the index or branch has changed, review the refreshed list. Repository hooks can run during a commit.

Click a filename to preview its changes in the editor. A second file reuses the preview.
Double-click to pin it. Click the file icon to open the original, or right-click for history,
Finder and path actions. The diff toolbar navigates between changes, switches between aligned
and inline views, and stages or unstages the entire file.

**Changes** compares the index with the saved working file. **Staged Changes** compares HEAD
with the index. **Merge Changes** compares ours and theirs. Open the working file to resolve
conflicts and use Git to mark the resolution. **Discard Changes…** requires confirmation and
restores the index version or moves an untracked file to the Trash. Save open edits first.

Text comparison supports UTF-8 files up to 256 KiB and 3,000 lines per side, with up to
8 KiB per line. Larger inputs and binary files show a notice. Return to a pinned comparison
to reload it, or refresh the Git sidebar after making changes outside the app.

### Git history

Right-click any folder in **Files**, including the project root, and choose **Show Git History**.
The left column shows the working tree and commits that affect that directory and its descendants.
Select a revision, then a path on the right to review its patch or snapshot. Deleted files retain their
diffs. Double-click an available local file or choose **File History** to review and commit it individually.
Folder history is scoped to the current path, so it does not follow directory moves.

Right-click a saved file or tab and choose **Show Git History**. The bundled panel uses the system Git
and follows renames. Search loaded commits by message, author or hash. Load older commits in groups of 100.
**Changes** shows a patch, **Split** aligns the two sides of small patches and **File** reads a revision.
Select **Working tree** to inspect saved edits against HEAD. Save and refresh after editing.
A confirmed **Commit file** runs locally and can invoke Git hooks. New files are staged first and
may remain staged if the commit fails. Resolve conflicts first. For partially staged edits, use the Git sidebar to commit the staged version.
Other staged paths are excluded. The panel limits Git output to 4 MiB. Git History is always enabled. Open it from the context menu. It has no tab bar icon or plug-in setting.

**Settings (⌘,) ▸ File Associations ▸ Set as Default Text Editor** asks macOS
to open these file types in LightningText when you double-click them in Finder.

| Group | Extensions |
| --- | --- |
| Text and Markdown | txt, log, md, markdown, gitignore |
| Structured data | json, jsonl, ndjson, yaml, yml, xml |
| Diagram | drawio (visual editor) |
| Source code | java, py, sh, swift, c, h, cpp, cc, cxx, hpp |
| Web development | js, mjs, jsx, tsx, css, svg |

The button changes system defaults only when you press it. macOS groups
extensions by content type and may ask for confirmation for individual types.
**Stop** skips the remaining requests. Completed changes stay in effect.
The result lists any associations that could not be verified. Click again to
retry. Restore Defaults resets editor settings only. Use Finder's **Get Info ▸
Open with ▸ Change All** to choose another app for a type.

Finder may classify the exact filename `.gitignore` as extensionless.
Use **Open With ▸ LightningText** for those files. The app requests the
specific `gitignore` type and leaves generic data files alone.

Drag a tab onto another tab to preview the new order. Release to commit
or drag away from the bar to cancel. Hold it near either end of an overflowing
tab bar to scroll. Right-click a tab to save it, copy its path, reveal it in
Finder or close groups of tabs. Cancelling a close prompt keeps the whole
group open. Files already saved stay saved.

Unnamed text tabs use the first 15 characters of their first line as the tab
title, updating as you type. An empty first line displays `untitled`. Saved
and opened files keep their filename as the tab title.

| Action | Shortcut |
| --- | --- |
| Select tabs 1 through 8, or the last tab | ⌘1–⌘8, ⌘9 |
| Previous or next tab | ⇧⌘[ or ⇧⌘], also ⌃⇧Tab or ⌃Tab |
| Reopen the last closed file | ⇧⌘T |
| Save all modified files | ⌥⌘S |
| Expand to full lines, repeat to extend | ⌘L |
| Split a selection into one selection per line | ⇧⌘L |
| Undo a selection change since the last edit | ⌘U |
| Redo an undone selection change | ⇧⌘U |

**File ▸ Open Recent** and **Reopen Closed Tab** each remember up to 20 files
in the local recovery session. Reopening reads the current file from disk,
restores its tab position, selection and editing mode, and skips missing
files. Discarded changes and unnamed drafts stay out of both lists.
Use **File ▸ Open Recent ▸ Clear Recent and Closed Files** to clear both.

**Save All** asks for a destination for new documents and checks each
existing file for external changes. It stops at the first cancellation or
error. Later files remain unsaved.

**Undo / Redo (⌘Z / ⇧⌘Z)** follows edits across text, inline-image and Hex
modes within an open tab. When an earlier edit belongs to another mode, the
editor returns to that mode with its caret, grouped history and image data.
Saving preserves the history and updates the shared saved-content baseline;
undoing past it marks the document modified, while redoing to it clears that
mark. A new edit after undo discards the later branch, including later modes.
Merely inspecting another mode preserves redo.

Undo and Redo menu items reflect the focused editor or input field. Search
fields have their own history. Selection Undo/Redo changes only the ranges and
primary caret; a new selection discards its redo branch, and a text edit clears
both selection stacks. These histories remain in memory for the open tab.

## Project symbols

Choose **Goto ▸ Goto Symbol in Project…** (⇧⌘R) and type a name. Add a second word to narrow the path, for example `saveFile api.ts`. The panel shows declaration kind, relative path and line. Use the arrow keys and Return, or click a row to select its name in the editor. ⌘R stays within the current file.

Opening the panel starts one background scan of the local project. It includes unsaved changes to files in the folder. Typing filters this snapshot. Esc cancels the work and discards the results. Reopen to include new files. No persistent index or SSH directory scan is created.

The scanner recognizes common single-line declarations in Swift, Python, JavaScript, TypeScript, Go, Rust, C-family languages, Java, Kotlin, Scala, PHP and Ruby. It uses patterns, so complex declarations can be missed and some matches may be inside comments or strings. Hidden files, packages and common build and dependency directories are excluded. On disk it reads UTF-8 source files up to 2 MiB. Edited buffers have a limit of 1,048,576 UTF-16 units. A scan stops at 128 MiB of input, 20,000 source files or 20,000 declarations. The count shows skipped files and flags partial scans. Narrow the query if more than 200 matches remain.

## SSH folders

Choose **File ▸ Open SSH Folder…**. Enter a trusted SSH alias or `user@host`. An empty port uses your SSH configuration. An empty directory or `~` opens the server's default SFTP directory. Verify new host keys in Terminal before connecting. Authentication uses a key or agent through macOS OpenSSH. The editor does not store passwords.

Double-click a connection to reopen its folder. **New** clears the form. **Save** stores the current host, port, directory, optional name and pin on this Mac. A different host, port or directory creates a separate destination. Successful connections are remembered automatically. Pins stay at the top, followed by the 12 most recent unpinned destinations. **Forget** removes only that record from `~/.lightning-text/SSHConnections.json`. No password or private key is stored, and opening a window never reconnects automatically.

- Files fetches one directory at a time. Right-click a folder to create files and directories or refresh the list. Right-click a file to open it, copy its path, monitor the tail, rename or delete it. Close affected tabs and monitors before renaming or deleting. Deletion is permanent and nonrecursive. Symbolic links and special files are omitted.
- Git and directory search operate on local folders. Search `<open files>` to include open remote tabs. Recovered drafts retain the original host, port, path and digest. Reconnect manually to save.
- Remote text tabs show an arrow. ⌘S saves a text snapshot in the background. Edits made during transfer remain dirty. Save All waits for the server. Save checks the current contents against the downloaded version, writes a temporary file in the same directory and uses the OpenSSH atomic rename extension. The server needs to support that operation. File mode bits are copied. File identity, ACLs and extended attributes may change. Concurrent edits after the last check can still race a save. Save As turns the tab into a local file.
- Edit text up to 16 MiB. For larger UTF-8 logs choose **Monitor from End…**. Follow checks remote metadata roughly once a second and backs off on errors. A changed size, modification time and a short boundary sample help detect replacement or truncation. A replacement with indistinguishable metadata and boundary text can escape detection. Pausing stops polling. The existing filter, memory limits and context view apply.
- One remote root is active per window. Right-click the root to disconnect. Tabs remain open. Reconnect to the same host to save, or use Save As. Recovery stores modified text as local drafts without reconnecting. Remote Git and server-wide search are outside this feature.

### Upload a folder

Right-click the remote destination in Files, choose **Upload Folder…** and select a local directory. Check for hidden files such as credentials before uploading. The upload includes regular files and empty directories, skips symlinks and special files, and keeps executable files executable for the owner. It does not copy ownership, ACLs, extended attributes or timestamps.

One upload per window uses a separate SFTP connection. The status bar shows files completed, acknowledged bytes, total size and Cancel. Directory scanning and file I/O run in the background. Files stream in bounded blocks. The destination folder must not already exist. The temporary folder is renamed only after the last file succeeds. Cancellation waits for in-flight requests and removes the staged entries. If the connection fails during cleanup, check the temporary path shown in the error.

## Console

Use **View ▸ Show Console** (Control + backtick) or the status-bar button. Local tabs start an interactive `/bin/zsh` in the active folder or your home directory. When an SSH folder is active, a separate connection opens a remote shell at that path. This requires shell access and the same directory mapping as SFTP. A failed connection ends the session.

Click **+** to open a separate session. Select a tab by name or use the down arrow when the tab bar fills up. The × beside the selected tab ends that session and its attached jobs. Closing the last tab hides the panel. Remote processes that are detached or ignore hangups can survive a disconnect. To keep all tabs running, use the **far-right chevron** or toggle the status-bar button.

Drag the top edge to resize, or double-click it to reset. Clear the selected tab with ⌘K or restart it with the circular arrow. Changing workspace keeps the old sessions intact. When visible, the panel selects or creates a session for the new target. A dot marks activity on another tab. Restart, explicit disconnect, window close and quit ask first for detected local jobs and live SSH sessions. Closing a single tab with × ends it directly.

**Settings ▸ Appearance ▸ Console font** changes the monospaced font and size for all open console tabs without restarting them. The defaults are Menlo Regular and 14 pt. Set `console_font_face` and `console_font_size` (6–72 pt) in Preferences.json to configure them directly. Editor zoom is independent.

Hover over a source location to underline it. Click to open the file at its line and optional column, or drag to copy text. Recognized examples include `src/main.swift:42:7`, `app.ts(12,4)` and Python tracebacks such as `File "worker.py", line 18`. Coordinates start at one. Columns use UTF-16 units. Local relative paths use the shell directory at click time, then the tab’s starting folder. Relative SSH paths start at the remote tab’s original folder. Only files within the connected SSH folder can open, and symbolic links are skipped.

The lightweight console has bounded scrollback, basic ANSI colors, cursor movement and paste support. Use a dedicated terminal for applications that require full terminal emulation.

## Status bar counts

Text tabs show the total character count, total lines and caret position.
Selecting text adds the combined character count across all selections.
Characters include spaces and normalized line breaks. Emoji and composed
characters count as one. Markdown images are counted separately from text.
Hex Mode continues to show total and selected bytes.

Counts update after edits, undo, redo and selection changes. Character totals
are cached per line so moving the caret does not rescan the document.
Narrow windows prioritize counts and omit other fields when needed. Hover
over the status bar to see the counting rules and the full text statistics.

## Compare folders

Choose **Tools ▸ Compare Folders…** and set the two directories. The active
project or file's parent provides a starting point. The comparison matches
relative paths and checks file bytes in the background, including hidden files
except `.git` and `.DS_Store`. Links and special files are skipped. Start with
differences, filter paths, switch sides, or refresh after an external change.
Double-click a pair to compare read-only disk snapshots, or a one-sided file to
open it. Preview is limited to 16 MiB per file and 512 KiB for hex. The scan
itself compares larger files too. Use the context menu to reveal either side.

## Compare two tabs

Right-click the first tab and choose **Diff Source**, then right-click the
other tab and choose **Diff Target**. A separate window shows the source
on the left and target on the right, with original line numbers, aligned
insertions/deletions and highlighted changes within modified lines.
The source menu item stays checked when you reorder or switch tabs.

Both sides are read-only snapshots of the current buffers, including unsaved
edits. Use **Previous Change** and **Next Change** to navigate, drag the divider
to resize either side, and scroll either side to move both vertically.
Horizontal scrolling is independent. Copying selected text excludes alignment
gaps. **Refresh** reads the latest contents of the two original tabs. Closing a
compared tab leaves the snapshot available but disables further refreshes.

Text comparisons preserve whitespace and final-newline differences and use
the editor's normalized line endings. Encoding and line-ending metadata appear
in each path's tooltip. If either ordinary text or binary tab is in Hex Mode,
both sides compare byte dumps. Image-bearing Markdown always uses its text
representation. Images are represented by their references and SHA-256
fingerprints, so image changes are visible without saving or creating assets.
Very large unrelated regions can be grouped into whole changed blocks, which
is reported in the status bar.

## Folding, columns and project search

Click the triangle beside a line number to fold or unfold a block. Use
**View ▸ Code Folding** or **⌥⌘[ / ⌥⌘]** at the caret. Fold All and Unfold All
are also in the Command Palette. JSON and bracket-based code use matching
braces, brackets and parentheses, ignoring syntax-highlighted strings and
comments. Python, YAML, Shell and Makefile also use indentation.
Folded lines retain their original contents and line numbers. Moving the
caret into hidden text unfolds it. Editing resets folds, and folds start
expanded after reopening.

Hold **Option** and drag to select a rectangle across visible rows, then
type or paste at all selections. Short lines stop at their end. One Undo
restores the entire edit. Wrapped rows follow their on-screen positions.

**Selection ▸ Sort and Unique Lines** sorts each contiguous block of selected
lines separately. Lines between the blocks stay untouched. With no selection,
the command applies to the whole document. One Undo restores all blocks.

Select text to highlight other exact occurrences in the visible area.
**View ▸ Highlight Occurrences** and **View ▸ Indent Guides** toggle these
features. Preferences also accept `highlight_occurrences` and
`draw_indent_guides`. Guides follow tab stops and horizontal scrolling.

## Find and replace

**⌘F** opens Find and **⌥⌘F** opens Replace. In both the editor and
the **Search** sidebar, press **⇧Enter** in the replacement field to insert
a real newline. To add a line break after every occurrence of a word,
enter that word in both fields, press **⇧Enter** after the replacement
word, then choose **Replace All**. This works with regular expressions off.

**⌃Enter** also inserts a newline in either field. **⇧Enter** in the find
field moves to the previous match. In the editor, **Enter** finds the next
match, **⌥Enter** selects all matches, **⌥⌘E** replaces the next match
and **⌃⌥Enter** replaces all. Replacements are undoable as one step per document.

The current match is underlined in the text editor and defaults to the theme accent
(orange in Monokai, blue in Light). Other matches use **Settings ▸ Appearance
▸ Find highlight**. The text switches between dark and light ink for contrast
unless you set an explicit find foreground in the theme editor. Narrow windows use icons for actions and
wrap the options onto additional rows.

The bar offers case sensitivity, regular expressions, whole words, **Selection**,
**Wrap** and **Preserve case**. Selection captures the current nonempty selections
and keeps that scope while navigating and replacing; an empty scope never means
the whole document. Switching tabs clears the selection scope. **⌥⌘C / R / W / A**
toggle case / regex / whole word / preserve case while a search field has focus.
The whole-word shortcut takes precedence over the editor's word-wrap shortcut.

**⌘G / ⇧⌘G** continue the last search even after the bar is closed.
**⌘E / ⇧⌘E** use the selection for find / replacement. **⌥⌘G / ⇧⌥⌘G**
quick-find the selected text or current word. **⌘I** opens incremental find;
typing selects a match and Enter returns to editing. The history menus and
Up/Down at the first/last input line recall recent searches and replacements,
including multiline values. Histories and options survive relaunches.

Text and inline-image tabs share the same regex behavior. Line anchors match
each line, zero-width matches can be found and replaced, and invalid patterns
or replacement group numbers show an error before editing. Regex replacements
support numbered groups (`$1`, `${1}`, `\1`, `\{1}`), named groups (`$+{name}`),
`\n` / `\r` / `\t`, escaped backslashes and dollars, and case conversions
`\u` / `\l` / `\U` / `\L` / `\E`. Literal mode keeps replacement text literal.
Matching uses Foundation/ICU regular expressions; Boost-specific syntax may differ.

**Find ▸ Find in Files… (⇧⌘F)** opens **Search** in the left sidebar
and fills the query from the current text selection. Switch between **Files**
and **Search** to keep the last results and the expanded folders. With only
scratch tabs open the default scope is `<open files>`. Use this scope to
include untitled drafts and files outside the project. Right-click a folder
in the tree and choose **Find in Folder…** to limit the search to that
subtree. The folder button lets you choose a different directory.

The filter button reveals separate include and exclude fields. Enter
comma-separated patterns such as `*.swift, *.md` and `Tests/, *.log`.
Filters remain active when hidden.

The scope field accepts comma-separated directories and files, include patterns
such as `*.swift`, exclusions such as `-build/`, and `<open folders>`,
`<open files>` or `<current file>`. Relative paths use the selected search
folder. Use `//nested/*.txt` to anchor a pattern to that folder and quote
paths containing commas.

Press **Find** or Return to preview results grouped by file. Click a file
heading to fold its matches. Click a match or press Return on it to jump to
the highlighted text. **F4 / ⇧F4** steps through matches, expanding file groups
as needed. Hover over or right-click a match or file heading
to replace one occurrence or every match in that file. A partial replacement
refreshes the results. Open text and Markdown tabs use their unsaved contents.
**Replace All** preflights every matching file and then creates
undoable edits in open tabs, opening closed files as modified text tabs.
**Save All (⌥⌘S)** writes those edits using the existing encoding, line endings
and disk-conflict checks. Changed/closed drafts, changed files, invalid replacements
and incomplete results require a fresh search or narrower scope before editing.
Closed Markdown files are searched and replaced as source, retaining image links.

Search runs in the background and can be cancelled. It follows the project
scanner's exclusions for hidden, dependency and build folders. Binary,
unreadable and symbolic-link files are skipped. Click the skipped count for paths
and reasons. Double-click a match to select the source text. Unopened files
over 16 MiB are skipped by default. The filter button reveals **Include large files**, locations and patterns. Use the chevron for replacement.
Single-line literal searches stream large UTF-8 files in 512 KiB blocks even when a line spans many blocks.
To allow a full read for regex, multiline patterns or other encodings, click the skipped count and approve that search once.
Results stop at 10,000 matches. A truncated set or one with large on-disk
matches is read-only. Open the file and search again to replace text.

## Format JSON

Paste JSON into a new tab (⌘N) and press **⌥⇧F**, or choose **Edit ▸ Format JSON**.
The same command is available in the right-click menu and Command Palette.
With a selection, it formats just the selected JSON. With multiple selections,
each value must be valid. Without a selection it formats the whole document.

Formatting follows the editor's indentation settings and preserves key order,
duplicate keys, numeric precision and string escapes. Invalid input moves
the caret to the error and shows the line and column in the status bar.
Use ⌘Z to undo the entire formatting operation.

## Format XML

Choose **Edit ▸ Format XML**, use the right-click menu or search the Command
Palette. The formatter indents a document or each selected XML document using
your current indentation settings. It preserves attributes, entities, comments,
CDATA, mixed text and elements with `xml:space`. One undo restores the input.
Malformed XML or an internal DTD subset cancels the whole operation. External
entities are never resolved.

## Data tools

Press **⇧⌘P** and type a command name, or use the menus below. These tools use
native AppKit windows and run locally. They add no permanent tab-bar controls.

| Where | What to do |
| --- | --- |
| Edit ▸ Format SQL (⌃⌥F) | Format the selection or document using the current indentation. Handles common SQL clauses, subqueries, quotes, placeholders and comments. This is a lexical formatter, so review dialect-specific constructs. |
| Tools ▸ JSON ▸ JSON Tree & JSONPath | Inspect the primary selection or document. Expand a branch, enter a path and copy a node as JSON, a value or its path. |
| Tools ▸ JSON | Minify a JSON document, escape plain text as a JSON string or unescape a string. |
| Tab context menu | Mark one tab as **Diff Source**. Choose **JSON Diff Target** on another to compare canonical views. Object key order is ignored. Array order and numeric spelling still matter. Both source tabs stay untouched. |
| Tools ▸ Filter Lines & Follow Log | Filter the current snapshot by text or regular expression, invert the filter or copy matching lines. Double-click a line to jump to the source. **Follow** tracks a saved, unmodified UTF-8 file on disk, including appends, truncation and rotation. |
| Tools ▸ Monitor File from End | Choose one or more UTF-8 logs. Each opens in a separate tail window without loading a document into the editor. |
| Tools ▸ Log Monitor Mode | Open the live monitor on a saved UTF-8 file. The menu is off by default. Turn it off or close the monitor to stop. |
| Tools ▸ Edit CSV Table | Edit fields, add columns and add or remove rows. Quoted fields can contain commas, quotes and newlines. Files with a `.tsv` extension use tabs. |
| Tools ▸ Conversions | Convert UTF-8 text to or from Base64, percent-encode or decode a URL component, or convert between Unix timestamps and UTC. Timestamp units are inferred by magnitude. |

JSONPath supports a subset including `$.items[0].name`, `$['a.b']`,
`$.items[-1]`, `$.items[1:4]`, `$.items[*]`, `$..id` and simple predicates
such as `$.items[?(@.price < 20)]`. Queries never execute scripts.

Text transformations work on each selection, or the whole tab when nothing
is selected. Undo the operation with a single ⌘Z. In the CSV window, choose
**Apply to Tab** to transfer edits, then ⌘S in the editor to save. Until you
apply them, table edits live only in that window. If the original tab changes,
use **Copy Table** to keep your version without overwriting the source.

### Temporary tabs and workspaces

- **Goto ▸ Search Temporary Tabs** (⌃⌥P) matches open drafts by title, then
  searches text in the background. **Archive Temporary Tab** saves a named
  snapshot. Open **Temporary Tab History** to find, reopen, rename or remove
  snapshots. Archiving is explicit. Discarding a draft does not archive it.
- **File ▸ Workspaces ▸ Save Workspace As** names a session. **Switch Workspace**
  saves the outgoing session, including unnamed work as *Previous Workspace*
  when needed. A workspace restores its folder, tabs, drafts, active tab,
  selections, scroll positions and per-tab preview modes. Clean files reopen
  from disk. Undo history and two-document layouts are session-local.
- Workspaces and archives can contain unsaved document contents. They are
  stored locally under `~/.lightning-text/workspaces/` and
  `~/.lightning-text/history/` without application-level encryption.

## Side-by-side editing

Use the **split icon** at the right edge of the tab bar, **View ▸ Split
Editor** or **⌘\\**. The same action merges the panes without closing any
tabs. Drag the divider to adjust the widths. Double-click it to reset them.

- **Markdown, HTML, SVG and Mermaid** open with the source on the left and a live preview
  on the right. The preview waits for a 220 ms pause in editing, or 600 ms
  for buffers longer than one million UTF-16 units. It reuses the same web
  view and renders the most recent revision. The eye expands it to a full
  preview. The split icon turns a full preview back into side-by-side mode.
- **Other documents** show a picker for the right side. With a single
  ordinary tab, the split opens a new blank tab on the right.
- To edit **any two files**, including two Markdown files, select the first
  tab and right-click the second one, then choose **Open on Right**.
  The small pane markers on the tabs indicate left and right. Click either
  pane to direct Save, Undo and Find to its document. Selecting a third tab
  replaces the focused pane. Each document keeps its own scroll position,
  selection and undo history. Closing either visible tab expands the survivor.

After a restart, two documents reopen as separate tabs. A live preview
restores its own divider position and whether the source was collapsed.

## Offline diagrams

Click the **flowchart icon** on the tab bar or choose
**File ▸ New Diagram**. Drag shapes onto the canvas, connect them and
double-click a shape to edit its label. **⌘S** saves a UTF-8 `.drawio`
XML file. **⇧⌘S** saves a copy. The editor supports multiple pages and
can read compressed draw.io pages. Edited files use expanded XML.

Open a `.drawio` or `.drawio.xml` file to edit it visually. Ordinary
`.xml` files open as text. The File Associations page includes a separate
`.drawio` type for Finder. To work alongside notes, right-click the
diagram tab and choose **Open on Right**.

When the canvas is ready, click the **eye** on the tab bar to preview the
diagram in place. This opens draw.io's read-only Presentation Mode with
your unsaved changes, including the label you are typing. Zoom, fit the
diagram or switch pages. Press **Esc**, click **×** or click the eye again
to return to editing. Each diagram remembers its presentation mode across
tab switches and restarts. Previewing does not save the file or open another pane.

The [built-in draw.io plug-in](plugins/draw_io/README.md) runs offline in a non-persistent
WebKit view. It uses the app's language and appearance when the canvas
loads. Cloud services, online images and external plug-ins are disabled.
The bundle includes the standard shape libraries and English and Chinese
translations. It omits the full template gallery and optional online tools.

Plug-in tabs start WebKit when shown. They share a single
slot that keeps the most recent hidden editor loaded for **one minute** by default. Set **Settings
▸ Editing ▸ Keep web editors (s)** or `diagram_keep_alive_seconds`
in Preferences.json to a whole number from 0 to 3600. Zero releases the
canvas immediately. Changing this duration uses the time since you left
the tab. Returning after release reloads the current snapshot, including
unsaved changes, with a fresh undo history.
Closing a diagram releases its view. Saving and quitting commit an active
label edit before writing the file or recovery snapshot.

## Time and encoding

Open **… ▸ Time & Encoding** on the tab bar, or **Settings ▸ Plug-ins ▸
Time & Encoding ▸ Open**. The built-in tool is enabled and unpinned by default.
It starts on Time and remembers the last section you selected across tab
switches, closing the tool and restarting the app. Only the section name
is saved.
Paste a Unix timestamp, an ISO 8601 date, or a date such as
`2026-01-01 14:30:00`. **Time zone** defaults to Shanghai (`Asia/Shanghai`)
each time the tool opens. It sets the display zone and the interpretation of
dates without an explicit offset. Unix timestamps, UTC dates and dates with
an explicit offset retain their original instant. Auto treats integers with 11 or more digits as
milliseconds. Choose the unit explicitly for dates near the epoch. **Now**
captures the current time once. Copy individual results with the adjacent buttons.

For Base64, Base64URL, URLs and hexadecimal, type in either pane to encode
or decode UTF-8 text. Use form mode to convert spaces to `+`. Input stays
in the current page and disappears when you close the tab or its web view
is released. The tool has no network or file access and keeps no history.

## HTTP and JSON testing

Open **… ▸ Postman** on the tab bar or use **Settings ▸ Plug-ins ▸ Postman ▸ Open**.
This built-in LightningText tool is enabled and unpinned by default. Pin it
in Settings for a direct shortcut. Its first send opens the native network
permission dialog. Allow HTTP and HTTPS to proceed.

Choose a method and enter an address, or paste a cURL command into the URL
box. Configure parameters, headers, authentication, the body and optional
tests. Press **⌘Return** to send or **Esc** to cancel. Inspect formatted JSON,
raw text, headers and checks. Drag the divider to resize the response.

Save named requests in collections. Use the sliders next to the environment
selector to set up variables such as `{{baseUrl}}` and `{{token}}`. Requests
recall their saved environment if none is selected. You can switch environments
without changing the request. Import and export support a subset of Postman
v2 collections. Imported scripts never run.

**Remember** saves an authentication value or a private variable as plaintext
in the local, user-only file `~/.lightning-text/plugins/.postman.json`.
Leave it off for session-only secrets. URLs, ordinary variables and request
bodies are saved as entered. See the [client guide](plugins/postman/README.md)
for examples, import limits and storage details.

## Local plug-ins and mind maps

Mind Map is built in and enabled by default. Click its tab bar icon
to start a map. **Settings ▸ Plug-ins** lets you follow the
bundled default, enable or disable a built-in, and change its settings.
The web editor loads only when a tab is shown.
Double-click a topic to rename it. Select a topic and click its blue **+**
or press Tab to add a child. Return adds a sibling. Save with ⌘S.
The layout picker after **Redo** offers Balanced, Left to right, Right to left,
Top to bottom, and Compact. Layout changes support undo and redo and are saved with the map.
Both `.mindmap` and `.mindmap.json` open as editable
maps when the plug-in is enabled. Files are versioned UTF-8 JSON.
A saved map can be reopened as text from its tab menu.

Select a parent and click **−** to fold the branch. The arrow shows the
number of direct children. Click it to reveal one level, or ⌘-click to
expand all descendants. Use the blue **+** to add a child.

Choose **Export** in the top right to save a PNG, SVG, single-page PDF or
Markdown outline. **Copy as image** puts a 2× PNG on the clipboard, falling
back to 1× for larger maps. Exports include offscreen and folded branches
without changing the editor. The PNG preview shows the output size at
1×–4× with optional margins and a theme, white or transparent background.
PNG output is limited to 16,384 pixels per side and 33,554,432 pixels in
total. For maps over 14,400 points on either side of a PDF, use SVG.

Use **Install ZIP…** to add a trusted editor, tool or [text command](#text-command-plug-ins). Local
document plug-ins without additional file, network or command access need no approval.
Review the single HTTP/HTTPS permission (any address, including internal
services) and check each requested program individually. A trusted CLI runs
as your user, outside the sandbox, with arguments supplied by the plug-in.
It can access files, credentials and the network even with HTTP turned off.
The app checks the approved executable before running it and requires new
consent after replacement. HTTP requests and the older fixed commands still
use separate sandboxed XPC services.

With the separate **Read project files** permission, API v2 plug-ins can
use `LT.fs` to list, read and watch the current project. The native folder
picker grants temporary access to another directory for this plug-in page.
File reads support byte ranges and directory listings use bounded pages.
File events pause in background tabs and resume with a request to refresh.
Changing projects or revoking access discards watches and directory handles.
This API exposes no write operations. See section 9 of the plug-in guide.

Use **Settings…** on a plug-in to change its settings and revoke grants.
Web plug-ins receive the current folder name and absolute path, plus open tab
titles, which can include the first line of a draft. A folder change triggers
`projectChanged`. Trusted programs start in the current project folder, or
the system temporary directory when there is no project.

For plug-ins with a page, right-click the icon for **Hide**, **Disable** or **View Settings…**.
Hiding an icon keeps the plug-in enabled and preserves its file associations.
Right-click empty space to the right of the tabs to see each plug-in's
icon and name. Check or uncheck an entry to show or hide its icon. This
updates **Pin** in **Settings ▸ Plug-ins** and persists across launches.
Disabled plug-ins appear dimmed. Choose **Manage Plug-ins…** at the bottom
of the menu to re-enable them.

Hold an icon for three seconds, then drag it among the visible icons.
Release to save the order or release outside the icons to cancel. The
order survives relaunch. Pinned icons that temporarily move to **…** in
narrow windows stay checked. The **…** menu also lists unpinned plug-ins.

Diagram is an API v2 editor enabled by default. Set the first page name
under **Settings ▸ Plug-ins ▸ Diagram**. Unpin it there to hide its button
and keep **File ▸ New Diagram** and visual file opening. Disabling the
plug-in opens diagram files and unsaved drafts as editable XML instead.
The old button order, hidden preference and unsaved diagram sessions migrate
automatically. The plug-in requires no network, CLI or folder access.

API v2 plug-ins can write local JSON Lines with `LT.log`. Right-click an icon
and choose **View Settings… ▸ Show Log** to reveal its file in Finder.
Each plug-in has its own `~/.lightning-text/logs/plugins/<id>/plugin.log`,
with two rolling backups of up to 1 MiB each. The host records only explicit
logging calls. Keep secrets and private data out of logs.

Closing all tabs using a plug-in allows updates and removal.
Uninstalling leaves documents and logs in place. User plug-ins live under `~/.lightning-text/plugins/<id>/<version>/`.
The build packages official plug-ins from `plugins/` with a catalog of defaults.
The registry stores metadata and preferences. Installation does not start
a WebView or change system file associations. See the
[package format and API](plugins/README.en.md) for a working example and limits.
**Help ▸ Plug-in Protocol** and **Settings ▸ Plug-ins ▸ View plug-in protocol**
open the same bundled Markdown guide in preview mode.

## Text command plug-ins

**Settings ▸ Plug-ins ▸ Install ZIP…** accepts API v3 and v4 text commands.
Try [Markdown Polish](plugins/examples/markdown_polish/README.md) from the disk
image. Review the access scopes and grant **Read and edit the current text**.
Right-click inside a selection and choose **Markdown Polish**, or open
**Tools ▸ Markdown Polish**. Press ⌃⌘B to
quote every selection, remove a quote level from the menu, or press ⌃⌘K to
wrap text as inline code. **Insert Table of Contents** reads headings in the
current document and inserts a linked list at the primary caret. Undo the
entire operation with ⌘Z.

In API v4, set `contextMenu: true` on a command to include it in the editor's
right-click menu. Each selection includes its text, direction and start and
end positions (one-based lines and UTF-16 columns). Use `view.replaceSelection`
to update one range. A command with `scope: "document"` also receives
`view.text` and can rewrite the buffer with `view.setText`.

These commands have only menu and keyboard entry points. The host starts
a sandboxed JavaScriptCore helper on demand and discards it after the call.
By default a command sees the selected text and can edit only those ranges.
Whole-document access must be declared per command. A stale or invalid
batch leaves the buffer untouched. No project paths, file, network or shell
APIs are supplied. See [the protocol](plugins/README.en.md) for limits and
examples. Existing v1/v2 web plug-ins keep their original APIs.

## Log monitor controls

**Monitor File from End…** also appears as **Monitor from End…** when you
right-click a file in the Files sidebar. On a normal open, logs larger than
512 MiB (including numeric and date rotations like `server.log.1` and
`server.log.2026-12-14`) offer tail monitoring, opening normally, or cancel.
An explicit Hex open bypasses this prompt. Opening normally reads the full file.

Tail mode reads backward in blocks from the end, stopping at the row or byte
budget. The initial byte budget includes line endings. Position is a zero-based
byte offset, so there is no scan to count earlier lines. Double-click a row to
pause scrolling and see nearby text in a read-only popover. Turn off Follow
to freeze and filter the current view. Turn it back on to reload the latest
rows using the current limits. File rotation starts at the new file’s tail.
The file size and retained text size are shown separately.

Follow retains the latest **50,000 lines or 16 MiB** of UTF-8 line text,
whichever comes first. Click the limits summary to edit either value. Press Return or
leave the field. Limits apply before filtering, in this window, and exclude
the editor buffer and object overhead. Reset restores the defaults. Lowering a
limit drops older lines immediately. Increasing it gives new lines more room.
Each live record keeps at most 256 KiB of source bytes. A record longer
than the entire initial tail window starts at its latest available fragment.

Type to filter retained and incoming lines. **Aa** matches case, `.*` uses a
regular expression and **Exclude** reverses the match. Clear the query to see all
retained rows. **Clear** empties the list without changing the file. Scroll up
to pause automatic scrolling while collection continues. Jump to the latest
line to resume. When following an editor tab, double-clicking a new line may reload that clean source tab.

## Markdown, HTML, SVG and Mermaid preview

In Markdown, **Goto ▸ Markdown Outline…** (⌘R) lists ATX and Setext headings
in document order. Type to narrow the list and use the arrow keys and Return
to jump. Esc dismisses it. The outline uses the current buffer, skips fenced
code and loads only when opened. Full preview stays open during navigation.

Switch built-in and custom palettes from **LightningText → Theme**. Choose **LightningText → Open in Preview** to toggle Markdown, HTML, SVG or Mermaid independently. The settings key `preview_file_types` holds an array of `markdown`, `html`, `svg` and `mermaid`. The default is empty. The legacy `open_in_preview` setting enables all formats when true. Existing tabs and restored sessions keep their own mode.
SVG files render as images, including when you edit their source in a split.

Mermaid files (`.mmd` and `.mermaid`) have syntax highlighting. In an untitled tab,
choose **View → Syntax Highlighting → Mermaid**. Write the diagram directly,
without Markdown fences. The preview uses the same offline renderer as AI Hub.
Invalid diagrams and input over 50,000 UTF-16 units stay visible as source.
In AI Hub, **Open in a new tab** on a Mermaid block opens the diagram in preview.

Click the **eye** at the right end of the tab bar to preview the current
Markdown, HTML, SVG or Mermaid buffer, including edits and pasted images that have not been
saved. Click again or press **Esc** to return to the editor. **⌘S** saves the
source. Find returns to source editing. Each previewable tab remembers
its editor, full preview or live preview mode across tab switches and app
restarts. Switching away releases the preview view. Returning to the tab
renders its current contents again. Plain text tabs have no preview mode.
No preview files are written to the document folder.

When a Markdown pane has more than 980 CSS pixels of available width, use
the top-right button to switch between centered and full-width text. The
choice lasts for the lifetime of the preview, including live edits.
In a full preview the hidden editor waits until you return to source
before recalculating line wraps for the new window width.

In ordinary Markdown preview or full screen, drag a header's right edge to
resize its column. Double-click the divider to reset it. A focused divider
also responds to the left and right arrow keys. Resetting the last adjusted
column restores automatic layout on the page. Each view retains its own
widths until the document is rendered again. The source stays unchanged.

Hover over a table that scrolls horizontally and click the top-left button
to view it full screen. If system full screen is unavailable, the table
fills the preview pane. The header stays visible and wide tables scroll
horizontally using a separate scrollbar fixed at the bottom of the window.
Press **Esc** or click the
top-right button to restore the page and the table's scroll position.

Links to headings scroll within the page. Web links open in your default
browser. Local files open in LightningText, with linked Markdown, HTML, SVG and Mermaid
documents shown in preview. **Help → LightningText README** opens the bundled guide.
Click **简体中文** at the top to read it in Chinese, even offline.

Markdown and HTML previews load images, stylesheets and fonts from relative
paths (including parent folders), absolute paths, symlinks and HTTP or HTTPS
URLs. **Opening a preview can contact remote servers automatically.** Each
local resource is limited to 32 MiB. The preview uses an ephemeral WKWebView
with document scripts and form submission disabled.

Markdown uses [Marked, DOMPurify and GitHub Markdown CSS](src/mac/preview/vendor/README.md).
The Markdown renderer uses checked-in releases with their licenses.
Rendering local Markdown requires no network connection or Node installation. Use `./src/build.sh` to
build the complete app, since `swift build` alone builds only the editor.

## Paste images into Markdown

Paste a screenshot or copied image with **⌘V** or **Edit ▸ Paste**. The image
appears at the caret or replaces the selection. You can keep typing, select
the image, delete it or undo the paste. Large previews scale to the window.

Press **⌘S** to save. Existing Markdown files save in place. New tabs and
other file types prompt for a Markdown filename. Saving `notes.md` creates
an adjacent `assets/` directory for the PNGs and writes relative links such
as `![image](assets/image-abc123.png)`. Reopen the note to edit text and
images together. Missing files and remote image links stay visible as source.

Keep `assets/` with your notes when moving or sharing them. **Save As…**
copies displayed images into the destination's `assets/` folder. Identical
images can share a file, so deleting a link leaves the image on disk.

## Hex editing

Open a binary file with **File ▸ Open in Hex…** (⌥⌘O) or switch the current
tab with **Edit ▸ Hex Mode** (⌃H). Ordinary Open also detects binary content
and common binary extensions. Each row shows a hexadecimal file offset, 16
bytes and their ASCII representation. A dot stands for a non-printable byte.

| Action | Controls |
| --- | --- |
| Edit a byte | Click a cell and type two hex digits. Tab switches between hex and printable ASCII. |
| Insert or overwrite | Overwrite (OVR) is the default. Toggle Insert Bytes (INS) with ⌃⌘I or the context menu. Typing at EOF appends. |
| Select bytes | Drag across cells, double-click a byte, click a row address, or use Shift with the arrow keys. |
| Copy, cut, paste | ⌘C, ⌘X, ⌘V. Copies include raw bytes and a text representation. Hex paste accepts pairs like 00 FF 1A or 00FF1A. |
| Undo and redo | ⌘Z and ⇧⌘Z. Both digits of a byte form one undo step. |
| Go to a byte | ⌃G. Use a zero-based address such as 0x20 or decimal 32 after the colon. |
| Find and replace | ⌘F or ⌥⌘F. Enter byte pairs or toggle ASCII for literal text. ⌘G / ⇧⌘G step forward / backward. |
| Save or save a copy | ⌘S or ⇧⌘S writes the bytes directly, including NULs, line endings and byte order marks. |

Switching to hex includes unsaved text. Switching back requires decodable
text and retains the earlier byte and text edits for Undo/Redo. Undo can return
to Hex Mode for intermediate bytes that are not valid text. Hex editing uses
an in-memory buffer. The grid draws only visible rows.

## Performance

Fast startup, responsive editing, low memory use and minimal idle CPU are the
primary architectural constraints. Changes with a substantial performance
cost require human review of the benefit, alternatives and measurements.
See [AGENTS.md](AGENTS.md) for the review criteria.

The following measurements describe specific revisions and workloads. Use
the benchmark script below to compare releases on the same machine.

### LightningText and Sublime Text on the same Mac

We compared LightningText 1.0 Build 11 with Sublime Text 4 Build 4215 on
an Apple M6 with 16 GiB RAM and macOS 27.2. Launch and memory figures
are medians of four fresh processes per scenario. Editing figures cover
56 actions per app and operation, from sending a key event to visible text change.

| Workload | LightningText | Sublime Text |
| --- | ---: | ---: |
| Launch to empty window | 146.0 ms | 261.9 ms |
| Launch to first text, 10 MiB log | 174.1 ms | 315.5 ms |
| Launch to first text, 10 MiB single line | 176.3 ms | 309.5 ms |
| Launch to first text, 100 MiB log | 240.5 ms | 849.3 ms |
| Same 100 MiB log, wrapping off in both apps | 238.0 ms | 760.5 ms |
| Insert a character in a 10 MiB log, median / P95 | 36.4 / 52.5 ms | 41.6 / 54.1 ms |
| Switch between two 1 MiB tabs, median / P95 | 20.0 / 35.1 ms | 48.0 / 55.3 ms |
| Main-process RSS at 5.5 s / sampled peak, 100 MiB log | 205.8 / 206.1 MiB | 237.7 / 260.1 MiB |
| Idle CPU, 100 MiB log | 0.11% | 0.05% |

The [comparison report](report/sublime_text_comparison.en.md) includes
ranges, window sizes, search results and a separate check against Build 10.
The historical benchmarks below use different builds and timing endpoints.

### Large files and native data tools

Release measurements on an Apple M6, 16 GiB, macOS 27.2.1, Swift 6.4.2.
Entries compare `51d95ad` with the data tools build during development. Each
cell shows **before → after**. Generated fixtures use the settings described
in the earlier editing benchmarks below.

| Workload | Open through first frame (ms) | Steady physical footprint (MiB) |
| --- | ---: | ---: |
| Empty window, launch through first frame | 116 → 117 | 34.3 → 34.4 |
| 1 MiB log | 38 → 26 | 39.0 → 35.9 |
| 10 MiB log | 119 → 49 | 77.4 → 45.7 |
| 30 MiB log | 278 → 38 | 162.5 → 67.5 |
| 100 MiB log | 796 → 129 | 460.0 → 142.0 |
| 10 MiB JSON | 134 → 42 | 83.7 → 52.4 |
| 10 MiB single line | 94 → 45 | 74.3 → 44.8 |
| 100 MiB binary, Hex mode | 80 → 95 | 135.3 → 135.9 |

Medians use ten launches for an empty window and three opens for logs and
JSON. The timing probe waits for the requested document and renders a frame.
OS caches remain warm. The first empty launch in each series took 567 and
578 ms. Scheduling affects individual trials, especially short ones. For
example, 100 MiB log opens ranged from 97 to 132 ms after the change.
The single-line, Hex and word-wrap cases each have one trial. The 10 MiB
log with wrap enabled went from 103 to 30 ms. Treat small timing differences
as noise.

In the 100 MiB log case, the open request returned to the caller in 0.21 ms.
Median typing time including a forced render was 2.6 ms, up from 2.1 ms.
Sampled peak footprint fell from 460.3 to 143.5 MiB and steady RSS from
500.1 to 209.9 MiB. Idle CPU stayed below 0.1% of one core in these samples.
The production app was measured separately for ten seconds per case. See
`src/mac/tools/benchmark.py` for the fixtures and sampling method.

The fast storage path keeps LF-delimited ASCII input of at least 512 KiB in
shared byte slices. Edits expand affected pages to UTF-16. Other encodings
and newline conventions can use more memory. Find scans large text in the
background and indexes hits by document version, search options and scope.
Repeated navigation can reuse that index. A background draft keeps its text
until needed, deferring its editor view and line table.

A separate release comparison used 500 temporary tabs of about 16 KiB each.
The instrumented apps restored the last session and drew a frame. We then
switched to 40 distinct tabs, rendering a frame after each switch. Finally we
opened a 4 MiB ASCII log with 32,768 evenly spaced hits, searched for
`needle` and issued Find Next eleven times. Each app ran once to warm up,
then five times in alternating order. Times below are medians.

| Operation | `51d95ad` | Native tools build |
| --- | ---: | ---: |
| Launch with 500 drafts through first frame | 223 ms | 166 ms |
| Switch tab and render | 4.75 ms | 4.82 ms |
| Search through full result count | 63.1 ms | 18.2 ms |
| Find Next, excluding rendering | 50.6 ms | 0.47 ms |

Draft launch times ranged from 221–225 ms before and 164–167 ms after.
A separate five-run sample of the packaged apps with the same 500 drafts
used 86.5 → 57.2 MiB of physical memory about half a second after launch.
The signed app grew from 13,302,308 to 13,901,652 bytes (4.5%, sum of file
sizes). The data tools introduce no new WebKit dependency or bundled library.

### Earlier branding measurements

The rename kept launch time, memory use and idle CPU within run-to-run variation.
The signed app grew by 119,547 bytes (0.91%), including the new icon and migration tests.

| Blank window on Apple M6, macOS 27.2.1 | Before (`b2a69ad`) | LightningText |
| --- | ---: | ---: |
| Signed app, sum of file sizes | 13,182,761 bytes | 13,302,308 bytes |
| Launch to macOS reporting the app ready | 98.8 ms | 99.9 ms |
| Physical footprint | 34.89 MiB | 34.70 MiB |
| Idle CPU, one core = 100% | 0.127% | 0.131% |

Launch times are medians of seven alternating launches after one warm-up
per build, with fresh profiles and warm OS caches. An external observer
polled `NSRunningApplication.isFinishedLaunching` every 2 ms. This measures
process launch and uses a different endpoint from the in-app probes below.
Footprint and CPU are medians from three separate launches per build. Each
process settled for two seconds before a five-second idle sample.

### Local plug-ins

The measurements below cover the original v1 ZIP release, before the
built-in catalog and v2 APIs.

On an Apple M6 running macOS 27.2.1 the signed release grew from
11,229,237 to 11,546,333 bytes (10.71 to 11.01 MiB, +2.82%). The executable
grew from 3,473,632 to 3,715,824 bytes. The original offline mind map
accounts for 53,909 bytes of ZIP data and expands to 186,752 bytes in the
user's plug-in folder when installed. These changes include the settings
UI, migration, line number menu and in-app tests.

| Blank window | First window | Physical footprint | Idle CPU |
|---|---:|---:|---:|
| Before plug-ins (`2e73e7b`) | 152.7 ms | 34.28 MiB | 0.074% |
| New build, no plug-ins | 150.7 ms | 34.24 MiB | 0.087% |
| Mind Map installed | 149.9 ms | 34.70 MiB | 0.071% |
| 10 registrations | 152.1 ms | 35.16 MiB | 0.082% |
| 100 registrations | 149.8 ms | 35.16 MiB | 0.078% |

The first three rows use seven alternating process launches per case.
The last two use five launches each with Mind Map and synthetic local
tools using SF Symbols. Each run starts with a fresh isolated home,
14 pt text, 2 pt line padding and line numbers on. Timings measure process
creation to first visible window with OS caches intact. Footprint and CPU
use medians from three runs per case with three-second idle intervals,
where 100% equals one core. No new WebKit helpers appeared during these
idle samples. Timing differences this small fall within run-to-run noise.

The release benchmark probe opened and rendered a 10 MiB log (78,253
lines) in 118.8 ms before, 119.4 ms with no plug-ins and 117.2 ms with
Mind Map installed. Median time per keystroke including forced drawing
was 1.47, 1.48 and 1.48 ms respectively. Each case ran five times with
100 edits per run.

In three `--plugintest --profile-plugins` runs a blank map reached the
ready callback in 177 ms, switching back while retained took 4.9 ms and
reloading after release took 108 ms (medians). The retained timing measures
tab activation. These timings exclude the next display refresh. Opening
a map incurs WebKit process and memory costs. macOS can retain helper
processes after a view is released.

A separate instrumented release followed the normal window lifecycle.
The following observations include the app and newly observed WebKit
helpers. After hiding the tab the probe set the retention timer to zero.

| Physical footprint | Before opening | Visible | Hidden and retained | 13 seconds after release |
|---|---:|---:|---:|---:|
| Blank map | 34.7 MiB | 76.4 MiB | 70.3 MiB | 51.5 MiB |
| 1,001 nodes | 33.7 MiB | 149.3 MiB | 90.6 MiB | 52.6 MiB |

Each row represents one run. The WebView was deallocated in both runs
and the GPU helper remained. In a separate WKWebView stress test with
the packaged assets, renaming a root topic 1,000 times on a 1,001-node
map left the WebContent process at 76.9 MiB (78.0 MiB at the start).
Undo stopped at 64 steps and redoing them restored the full snapshot.

### draw.io migration to an API v2 plug-in

Compared with `94ee41b`, the signed arm64 Release application went from
13,198,230 to 13,182,761 bytes (sum of file sizes). Both builds contain
one copy of the same 16 compressed resources, totaling 7,477,737 bytes
(7.13 MiB). Startup reads the built-in catalog. Opening the first visual
diagram loads WebKit and decompresses the requested resources on demand.

| Measurement | Before | Built-in plug-in |
| --- | ---: | ---: |
| New process to blank window | 120.2 ms | 121.7 ms |
| Blank app footprint | 34.36 MiB | 34.00 MiB |
| Blank app idle CPU | 0.081% | 0.094% |
| New diagram to ready | 543 ms | 533 ms |
| First canvas footprint, 1.6 s after ready | 441.30 MiB | 442.52 MiB |
| Return to a retained canvas | 2 ms | 2 ms |
| Open a 1,200-node diagram | 604 ms | 601 ms |
| First edit to modified tab | 39 ms | 41 ms |
| First edit to host XML snapshot | 39 ms | 1,044 ms |
| CPU time for 30 more edits and save | 1,173 ms | 1,078 ms |
| Save latency after those edits | 9 ms | 7 ms |
| Large diagram footprint, 3 s after save | 539.49 MiB | 534.69 MiB |

Timings are medians of five alternating runs per version on an Apple M6
with macOS 27.2.1, after one warm-up each. Timing builds used identical
test hooks, isolated fresh home directories and warm OS caches. Startup
ends after showing the window and starting the file watcher. Blank memory
and idle CPU use three separate alternating launches per uninstrumented
Release build, sampling CPU from seconds 3 to 8 (100% is one core). No
WebKit helpers started in these blank-window runs. Diagram samples
include the app and newly observed WebKit processes. Early
memory samples include shape indexing. Small differences in startup,
idle CPU and footprint fall within run-to-run variation.

Each run closed the first canvas, opened a 40 × 30 grid of labeled
rectangles, inserted a rectangle and waited for the first host snapshot.
It then inserted 30 ellipses at 40 ms intervals and saved immediately.
Every file contained 1,231 vertices. CPU time in that burst was about
8% lower in this workload. The plug-in reports changes immediately and
coalesces automatic snapshots for one second using draw.io's latest XML.
Saving and hiding a tab commit the current label without waiting for
that timer. A sudden process failure can lose changes since the last
recovery write.

### Earlier offline diagram measurements

The signed arm64 app in this earlier comparison contained 11,143,631 bytes (10.63 MiB), including
7,477,737 bytes (7.13 MiB) of compressed editor assets. The executable
was 3,388,032 bytes. The diagram editor loads when its tab becomes visible.

On an Apple M6 running macOS 27.2.1, eight alternating fresh-profile
launches per build gave the following results. Launch time runs from
process creation to the first visible window. OS caches were left intact.
The difference is within measurement noise.

| Blank window | Median launch | Footprint | Idle CPU |
| --- | ---: | ---: | ---: |
| Before diagrams (`0fb794e`) | 148.4 ms | 33.61 MiB | 0.093% |
| With offline diagrams | 155.6 ms | 34.11 MiB | 0.091% |

The first diagram took 0.55–0.59 seconds to open in the release tests.
Samples below include newly observed WebKit helpers and use five-second
CPU intervals, where 100% is one logical core. In the approval flowchart
run the editor continued indexing shapes after the canvas appeared.
CPU ranged from 1.2% to 3.3% for roughly the first minute. The final
sample was taken about 80 seconds after launch.

| Diagram state | Footprint | CPU |
| --- | ---: | ---: |
| Approval flowchart, first sample | 393 MiB | 3.17% |
| Approval flowchart, final sample | 345 MiB | 0.07% |
| Hidden canvas, separate editing test | 296 MiB | 1.51% |
| After releasing that canvas | 80 MiB | 0.02% |

The WebContent and Networking processes exited after release. macOS
retained a GPU helper. Actual usage varies with the graph and WebKit.
Run `--diagramtest --profile-diagram` on a test-enabled build to
sample the editor, its hidden tab and the released view separately.

### Preview and split editing

On an Apple M6 running macOS 27.2.1, the arm64 release with preview and
split editing has a 3,304,352-byte executable and 3,500,396 bytes of files
in the signed app (3.34 MiB). This adds **228 KiB** over `6b66ce0`.
Eight alternating launches per version with fresh profiles gave medians
of 160 ms before and 150 ms after, measured from process creation to the
first on-screen window without purging OS caches. Treat that difference as
measurement noise. A blank window used 33.9 and 33.8 MiB respectively,
with about 0.09% idle CPU in both runs.

The main executable has no direct WebKit dependency. macOS mapped WebKit
into both versions during launch on this system. Opening Markdown or
splitting two ordinary tabs does not load the preview plug-in. In a separate
small Markdown test with a table and local image, the following samples sum
physical footprints of the app and newly observed WebKit helpers. CPU is
averaged over five idle seconds, with 100% equal to one logical core.

| State | Footprint | Idle CPU |
| --- | ---: | ---: |
| Markdown source | 34 MiB | 0.04% |
| Full preview | 107 MiB | 0.13% |
| Source and live preview | 99 MiB | 0.10% |
| About seven seconds after closing preview | 70 MiB | 0.03% |

The web view is released on close. The WebContent and Networking processes
exited in this run, while the system retained a GPU helper. Process caching,
window size and the document affect these numbers. Run `--previewtest
--profile-preview` on the packaged executable to pause at each stage for
sampling. For a repeatable window resize test, set `LT_PREVIEW_RESIZE_FILE`
to an absolute Markdown path and run `--previewtest` in a test build with
an isolated profile. Set `LT_PREVIEW_WRAP=1` to enable line wrapping. The
reported timings measure synchronous window work, excluding asynchronous
WebKit rendering.

### Earlier editing benchmarks

The measurements below were recorded at `0bf16c9` using an Apple M6 (12 cores, 16 GiB RAM), macOS
27.2.1 and Apple Swift 6.4.2, with a release build. Generated files and fresh,
isolated preference/recovery directories keep user documents out of the tests.
Benchmark settings were Menlo 12 pt with no line padding, minimap on, sidebar
hidden, and word wrap off unless specified.

| Generated input | Open + first frame | Steady / sampled peak memory | Idle CPU |
| --- | ---: | ---: | ---: |
| Empty window | — | 33 / 33 MiB | 0.09% |
| 1 MiB text, 7,827 lines | 36 ms | 39 / 39 MiB | 0.10% |
| 10 MiB text, 78,253 lines | 124 ms | 77 / 77 MiB | 0.09% |
| 30 MiB text, 234,757 lines | 273 ms | 162 / 162 MiB | 0.10% |
| 100 MiB text, 782,521 lines | 795 ms | 459 / 460 MiB | 0.10% |
| 10 MiB JSON, 121,930 lines | 133 ms | 84 / 97 MiB | 0.09% |
| 10 MiB text, one physical line | 129 ms | 74 / 74 MiB | 0.09% |
| 100 MiB binary, Hex mode | 95 ms | 135 / 135 MiB | 0.08% |

The 10 MiB text fixture with word wrap enabled opens and draws in **121 ms**.
An empty process starts and renders in **115 ms median over ten runs**; the
first observed run was **564 ms**. The arm64 executable is **3,034,256 bytes
(2.89 MiB)** and the app bundle contains **3,105,112 bytes (2.96 MiB)** of files.

Compared with the previous measurements at `4e3b1fb` on the same machine:

| Workload / metric | Before | After |
| --- | ---: | ---: |
| 100 MiB text, open + first frame | 1,402 ms | 795 ms |
| 100 MiB text, steady memory | 1,015 MiB | 459 MiB |
| 10 MiB JSON, sampled peak memory | 961 MiB | 97 MiB |
| 10 MiB single line, steady memory | 1,559 MiB | 74 MiB |
| Empty window, idle CPU | 7.7% | 0.09% |
| 10 MiB single line, idle CPU | 26.9% | 0.09% |

Synthetic typing measures 100 insertions, each followed by a forced full frame:

| Input | Previous median per edit | Current median per edit |
| --- | ---: | ---: |
| 1 MiB text | 6.06 ms | 1.56 ms |
| 10 MiB text | 25.83 ms | 1.60 ms |
| 30 MiB text | 73.79 ms | 1.75 ms |
| 100 MiB text | 241.69 ms | 2.06 ms |
| 10 MiB JSON | 38.28 ms | 13.65 ms |
| 10 MiB text, word wrap | 26.17 ms | 1.94 ms |

Open timings include decoding, indexing, editor setup and a forced offscreen
first frame, but not completion of background folding. Ordinary logs and JSON
use the median of three new processes; long-line, wrap and Hex cases use one.
Startup is measured externally from process creation through first-frame
rendering in an instrumented source copy. OS caches are **not** purged, so this
is not a reboot-cold or Dock/LaunchServices end-to-end launch measurement.

Memory and idle CPU are sampled from the **unmodified release app** for ten
seconds per file. Memory is physical footprint, not virtual address space;
peaks are sampled every 100 ms. CPU uses the final five seconds, with 100%
meaning one logical core. Windows are onscreen but not activated by the test
environment; foreground, occlusion and machine load can change the results.
Typing numbers are synthetic insertions plus a forced full-window render,
not hardware-keyboard latency. Timing probes' bitmap buffers are excluded from
the production-app memory measurements.

Folding waits for a 300 ms input pause, reads an immutable copy-on-write buffer
snapshot and releases per-line parser objects as it goes. Token caches have
limits. Text layout keeps sparse horizontal checkpoints and shapes only the
visible part of a line. Normal ASCII counts and line-index edits update
incrementally. Caret blinking invalidates a small rectangle and skips inactive,
background and hidden editor surfaces.

Physical lines longer than 32,768 UTF-16 units use plain-text highlighting;
automatic folding does not cross those lines and syntax state restarts after
them. Their contents remain fully editable, searchable, formattable and
saveable. Formatting a minified JSON document into ordinary lines restores
normal highlighting and folding. Files still use an in-memory text/byte buffer;
this is not a memory-mapped viewer for arbitrarily large files.

To reproduce the measurement and write a JSON report:

```sh
./src/build.sh
python3 src/mac/tools/benchmark.py --output /tmp/lightning-text-performance.json
# --quick uses one trial per case for a shorter diagnostic run.
```

The script compiles a separate timing probe, generates its own fixtures, and
removes temporary homes and fixtures on completion. It does not edit user
preferences, flush system caches or stop an existing editor session.

## What's implemented

- **Editing** — gap-buffer document, multi-cursor, column-accurate arrow /
  word / line movement, shift-selection, mouse click / drag / shift-click /
  double-click word / triple-click line (dragging after a multi-click keeps
  extending), undo coalesced into typing runs (0.7 s window), auto-indent,
  bracket matching, line duplicate / delete / move, comment toggle,
  indent / outdent, insert line after.
- **IME** — full NSTextInputClient; the input context gets first refusal on
  every key, so Sogou / Pinyin compositions stay in the candidate window and
  only the committed characters reach the document. Backspace, Return and the
  arrows are swallowed while a composition is live instead of editing text.
  Composition queries use document coordinates and honor replacement ranges,
  including partial conversions. Escape cancels pending input; accepting it or
  changing focus commits it as one undo step. The candidate rectangle follows
  the selection inside preedit, including horizontal scrolling.
- **Selection** — olive band on the Monokai background, bright enough to spot
  at a glance (`selection` in `src/mac/sources/lightning_text/resources/palette.json`).
- **Paste** — verbatim (no auto-indent rewriting), `\r\n` normalised, replaces
  every selection, and falls back to RTF/HTML for apps that publish no plain
  text.
- **Context menu** — right-click (or control-click) the editor for Undo /
  Redo / Cut / Copy / Paste / Select All / Duplicate Line / Delete Line /
  Toggle Comment / Find / Command Palette and enabled plug-in commands.
  Right-clicking inside any selection keeps all selections. Clicking outside
  them places the caret first.
- **Tabs** — click to switch, click × to close, or click + to create a tab.
  When the tabs overflow, use the
  left and right arrows to scroll without switching documents. Selecting a
  tab brings it into view.
- **Search** — incremental find with case / regex / whole-word toggles, match
  counter, find next/previous, replace and replace-all, multi-cursor select
  next occurrence (⌘D) and select all occurrences (⌃⌘G).
- **Navigation** — Goto Anything (⌘P) with fuzzy file scoring, Goto Symbol
  (⌘R), [project symbols](#project-symbols) (⇧⌘R), Goto Line (⌃G), Command Palette (⇧⌘P). Use the arrow keys or scroll
  wheel to browse results. Open files show their parent directory and
  untitled tabs show a short preview. Project scanning runs in the background.
- **Change case** — use ⌘K then ⌘U to uppercase selections or ⌘K then ⌘L
  to lowercase them. One undo restores all affected selections.
- **Scrolling** — overlay scrollbars use an 11 pt hit band
  with a 7 pt rounded thumb that only appears once the content is wider or
  taller than the view, brightens under the pointer, and can be dragged. The
  horizontal bar is hidden while word wrap is on, because nothing overflows.
- **Word wrap** — View ▸ Word Wrap (⌥⌘W) soft-wraps long lines at word
  boundaries. Continuation rows start at the text margin with no line number,
  ↑/↓ move by *visual* row, Home/End stop at the row's edge before jumping to
  the real line start, and the caret, selection, find highlights and IME
  marked text are all clipped per row. Rows are cached per line, so ordinary
  edits re-measure the affected lines instead of re-wrapping the document.
- **View ▸ Show Line Numbers** toggles the gutter in all text tabs. Its
  checkmark follows **Settings ▸ Editing ▸ Show line numbers**. The
  `line_numbers` preference defaults to true and persists across launches.
- **Settings** — ⌘, opens Appearance, Editing, File Associations, Plug-ins and Keyboard Shortcuts.
  Search for a command and double-click it to record a combination with ⌘ or ⌃,
  or a function key. Esc cancels. Conflicts with existing menu bindings are
  reported. Remove clears the binding. Reset restores one or all shortcuts.
- **Help** includes Getting Started, local sample tabs, GitHub Issues and
  separate bug and feature forms. Review the text before submitting on GitHub.
  The editor defaults to Menlo 14 pt with 2 pt of padding above and below
  each line. **⌘0** restores the default font size and keeps your line padding.
  **Appearance ▸ Interface font size** (`ui_font_size`, 11–18 pt, default
  13 pt) controls tabs, the side bar, status bar, find and replace, project
  search, command palette and diff headers independently of editor zoom.
  Choose installed fonts, font size, line padding, a built-in or custom theme,
  text/background/selection/caret/gutter/find colors, and English or 简体中文.
  Changes preview immediately, update existing text/image/Hex/Diff views, and
  save atomically to Preferences.json. Appearance changes do not dirty image
  documents or add undo steps. Editing options, rulers and font zoom persist.
- **Transparency** — Settings ▸ Appearance offers 0 % (opaque) through 90 %.
  The setting is saved with the other preferences. The old View submenu,
  transparency shortcuts and command-palette entries have been removed.
- **Window dragging** — the tab bar keeps at least 60 points of blank space
  between the creation and view controls, even with overflowing tabs at
  minimum window width. Dragging a tab still reorders it.
- **UI** — tab bar with dirty markers and per-tab scroll state, project side
  bar, status bar (line/column, encoding, line endings, syntax), minimap,
  word wrap, font zoom, full screen, and menu checkmarks for the toggles you
  last used.
- **Project sidebar** — View ▸ Show Side Bar shows open tabs and a collapsible
  project tree. Click **Open Files**, the project root or a folder to fold
  or expand it. Click a file to open or activate its tab. Drag the right
  edge to resize the sidebar. Files, Search and Git share the width you choose.
  It is saved on mouse release and restored after relaunch. Narrow windows
  temporarily limit the width. Double-click the edge to restore the default
  widths for each panel (`lightningtext_sidebar_width` set to 0).
  Open a folder with ⌘O to change the project root.
- **Tab tooltips** — resting the pointer on a tab shows the document's full
  path on disk, which matters when a long name is truncated. Untitled buffers
  have no path yet, so they show no tooltip.
- **Syntax** — 29 syntaxes (Swift, JS/TS, Python, JSON, shell, Markdown, Mermaid, HTML,
  XML, CSS/SCSS, PHP, C/C++/ObjC, Java, Kotlin, Go, Rust, Ruby, SQL, YAML,
  TOML, INI, Diff, Lua, Makefile, Dockerfile) driven by a regex engine with
  cross-line state for block comments, strings and heredocs.
- **Persistence** — session restore on launch, settings in
  `~/.lightning-text/Preferences.json`, with existing Sublime Text
  `Packages/User/Preferences.sublime-settings` used as an optional base layer.
  The dialog also provides an advanced JSON editor and Restore Defaults.
  External JSON edits reload automatically. Invalid JSON or missing fonts
  produce an error while retaining the last valid in-memory settings.
  Resetting an invalid file preserves a backup. Numeric ranges are bounded:
  font size 6–72 pt, line padding 0–24 pt per side, tab width 1–16.
  Set `language` to `"en"` or `"zh-Hans"`. Each entry in `custom_themes`
  stores a `base` (Monokai or Light) and its own `colors` overrides in
  `#RRGGBB` or `#RRGGBBAA`. Select it by name in `color_scheme`.
  Older `editor_colors` overrides migrate to a custom copy of the built-in
  theme. Undo history remains in memory only.

## Screenshots

[Browse the screenshot gallery on GitHub](https://github.com/liangliangpan/lightning-text/tree/main/screenshots).

<!-- online-only -->
| | |
| --- | --- |
| ![Appearance](screenshots/appearance.png) | ![Theme editor](screenshots/theme-editor.png) |
| ![Editor](screenshots/editor.png) | ![Selection](screenshots/selection.png) |
| ![Find panel](screenshots/find-panel.png) | ![Command palette](screenshots/command-palette.png) |
| ![Word wrap](screenshots/word-wrap.png) | ![Project sidebar](screenshots/sidebar.png) |
| ![JSON tree](screenshots/json-tree.png) | ![CSV table](screenshots/csv-table.png) |
<!-- /online-only -->

## Layout

```
src/
  build.sh                   native build and optional launch
  mac/
    Package.swift            Swift package manifest
    sources/lightning_text/
      core/                  documents, text buffers, indexes and data tools
        syntax_defs/         per-language rule tables
      ui/                    Core Text editor, chrome, panels, sidebar and menus
      app/                   app delegate, session handling and test harnesses
      resources/             editor and chrome palette
    diagram/                 WebKit bridge and LightningText SDK
    git_history/             native Git History panel and repository operations
    preview/                 on-demand Markdown, HTML, SVG and Mermaid rendering
    plugin_services/         HTTP and fixed-command XPC services
    tools/                   app assembly, lt, packaging and benchmarks
plugins/                     draw.io, Mind Map, Postman, Time & Encoding and SDK guide
screenshots/                 README images
```

## Verification harnesses

Build with `./src/build.sh release` and run `python3 src/mac/tools/regression.py`
from a logged-in macOS desktop session. The script verifies the shipping app, then builds
a temporary optimized copy with `LIGHTNINGTEXT_TESTS` for the full suite.
Add `--smoke` to run only the shipping checks. Each case gets a fresh temporary
home, preferences and recovery directory. Some checks create temporary windows.
The suite also compiles `src/mac/tools/git_history_test.swift` and tests commits in a temporary repository.
For individual checks, enable the test commands with a debug build.
Release builds retain `--bench` and `--preview`.

```sh
./src/build.sh debug
LT_BIN="build/mac/LightningText.app/Contents/MacOS/LightningText"
"$LT_BIN" --textplugintest   # package and exercise Markdown Polish from the checkout
"$LT_BIN" --selftest         # engine assertions
"$LT_BIN" --basiceditingtest # Chinese/Unicode insertion, selection, deletion, clipboard and IME contracts
"$LT_BIN" --sshtest          # isolated SFTP directory, save conflicts, log follow and context
"$LT_BIN" --consoletest      # PTY, zsh tabs, job cleanup, live fonts, layout and ANSI
"$LT_BIN" --tailtest         # independent log windows, offsets, limits and rotation
"$LT_BIN" --tooltest         # data tools, tables, log rotation, archives and workspace switching
"$LT_BIN" --stresstest       # paged edits, search, session recovery, interrupted saves and WebKit teardown
"$LT_BIN" --performancetest  # large lines, bounded caches, folding, Unicode and randomized buffer edits
"$LT_BIN" --quittest         # failed recovery, cancel, edit and retry hot exit
"$LT_BIN" --recoverytest     # crash recovery, write coalescing, file conflicts and Chinese encodings
"$LT_BIN" --filewatchtest    # native writes, replacements, conflicts, split panes, preview and plug-in saves
"$LT_BIN" --navigationtest   # same names, scrolling, case shortcuts and 8100 files
"$LT_BIN" --tabtest          # dragging, menus, shortcuts, history and batch saves
"$LT_BIN" --advancedtest     # folding, columns, guides and recursive search
"$LT_BIN" --newwindowtest    # window creation, Finder events, independent drafts and recovery
"$LT_BIN" --fileactiontest   # reveal, file actions, Git history, staging and commit confirmation
"$LT_BIN" --sidebartest     # folders, scoped search, result groups, replacements, focus and resizing
"$LT_BIN" --findtest         # regex, scope, shortcuts, history and cross-file replacement
"$LT_BIN" --undotest         # cross-mode undo/redo, saved state, branches, menus and selection redo
"$LT_BIN" --difftest         # diff reconstruction, tab menus, snapshots and synchronized panes
"$LT_BIN" --statustest       # Unicode counts, multi-selection, images, edits and narrow layouts
"$LT_BIN" --hextest          # byte edits, file round trips, search and UI
"$LT_BIN" --jsontest         # JSON and XML menus, selections, undo and large input
"$LT_BIN" --imagetest        # image paste, undo, Markdown, assets and reopen
"$LT_BIN" --previewtest      # packaged help, links, local and HTTP resources, editor restoration
"$LT_BIN" --mapexporttest    # map exports, clipboard, zoom, folded branches and permissions
"$LT_BIN" --plugintest       # packaged app, migration, line numbers, install, tool, mind map, saving and recovery
"$LT_BIN" --pluginv2test     # settings, grants, project & tab events, HTTP, trusted CLI, fixed actions and protocol preview
"$LT_BIN" --postmantest      # local HTTP fixture, requests, profiles, secrets, import/export and response checks
"$LT_BIN" --convertertest    # timestamps, UTF-8 conversions, copy and clean reopen
"$LT_BIN" --pluginfiletest   # LT.fs permissions, boundaries, paging, byte ranges, folder selection and events
"$LT_BIN" --diagramtest      # packaged app, offline diagrams, presentation, XML, undo, split, release and recovery
"$LT_BIN" --diagramtest --large-diagram  # also open, edit and save an 18-page file larger than 16 MiB
"$LT_BIN" --splittest        # pane focus, independent edits, divider, tab actions and recovery
"$LT_BIN" --typetest         # synthesized key events
"$LT_BIN" --mousetest       # click / drag / shift-click / double-click
"$LT_BIN" --imetest         # IME mark + commit + anchor rect
"$LT_BIN" --pastetest       # copy / cut / paste round-trip
"$LT_BIN" --menutest         # every menu action has a target
"$LT_BIN" --wraptest         # word wrap rows, hit testing, scrollbars
"$LT_BIN" --minimaptest      # minimap rendering and scrolling
"$LT_BIN" --chrometest       # sidebar, tab scrolling, clicks and tooltips
"$LT_BIN" --settingstest     # preferences, localization and simulated file associations
"$LT_BIN" --bench FILE       # open/typing timings
"$LT_BIN" --preview /tmp/shot  # renders PNGs offscreen
```

`--preview` honours environment variables so screenshots can show the
interesting states: `LT_PREVIEW_HEX=1` shows the byte grid,
`LT_PREVIEW_WRAP=1` turns word wrap on and inserts a long
line, `LT_PREVIEW_LONG=1` only inserts the long line, and
`LT_PREVIEW_SELECTION=start,length` (or `LT_PREVIEW_SELECT_MATCH=text`) selects
a range, and `LT_PREVIEW_SIDEBAR=1` shows the project sidebar over a small
sample tree. Window transparency cannot be captured that way (alpha is a
window-server property), so `--wraptest` asserts `alphaValue` instead.

## Known limits

- Tested on Apple silicon. The main app runs outside the macOS App Sandbox.
- Local plug-ins use the LightningText JavaScript API. Sublime Text Python packages, `.sublime-project` and vi mode are unsupported.
- Syntax colouring is regex-based, so a few exotic constructs (C++ raw strings
  with custom delimiters, heredocs) fall back to plain text.
- Opening ordinary files of 1 MiB or more moves reading, decoding and indexing
  off the main thread. UI layout, Markdown attachments and plug-in loading
  have separate costs. Esc cancels pending opens and ignores late results.
- Large text searches cache results and display matches incrementally.
  Regex evaluation may need a full text snapshot. Replace All can still
  take time on the main thread. Narrow the query before selecting more
  than 100,000 matches in a large document.
- JSON trees, tables and matching log rows consume memory while open.
  The live monitor bounds retained rows and text. Snapshot filters can show all matches.
  Close the tool window when finished.

## License

LightningText's original code is licensed under the [GNU General Public License,
version 3 only](LICENSE) (`GPL-3.0-only`). Third-party components retain their
own licenses and notices. See [draw.io](plugins/draw_io/vendor/), [Mind Elixir](plugins/mind_map/vendor/)
and the [preview libraries](src/mac/preview/vendor/README.md).
