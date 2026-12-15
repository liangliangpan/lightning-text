# LightningText vs. Sublime Text

**15 December 2026 · LightningText 1.0 Build 11 · Sublime Text 4 Build 4215** · [简体中文](sublime_text_comparison.md)

On an Apple M6 with 16 GiB RAM, the first text of a 100 MiB log appeared **608.8 ms sooner** in LightningText at default settings. With wrapping off in both apps the gap was **522.4 ms**. These are fresh processes with empty profiles. Opening a file in a running editor or restoring a project can give different results.

For investigating a failed request, LightningText can follow a log, replay a request and compare JSON responses in one window. For finding callers across a codebase or sharing a development setup across platforms, Sublime Text offers project indexing, reference lookup and Python extensions. [Compare features](#features) or [review the test method](#method).

## Time to first content

Each cell gives the median of four launches in milliseconds with the fastest and slowest run in parentheses. Timing ends at the first visible document text, or at window appearance for a blank launch.

![Median launch times. The 100 MiB log took 240.5 ms in LightningText and 849.3 ms in Sublime Text.](charts/launch_time_en.svg)

| Workload | LightningText | Sublime Text |
| --- | ---: | ---: |
| Blank window | 146.0 (138.6–167.5) | 261.9 (235.7–277.4) |
| 10 MiB log | 174.1 (157.6–184.7) | 315.5 (296.9–340.4) |
| 10 MiB single line | 176.3 (171.1–186.6) | 309.5 (277.5–341.2) |
| 100 MiB log | 240.5 (229.6–257.4) | 849.3 (830.9–874.8) |
| 100 MiB log, wrap off | 238.0 (213.4–260.3) | 760.5 (741.7–772.5) |

The first four rows use each app’s defaults. LightningText starts with wrapping off. Sublime Text uses `auto`. The final row explicitly sets `word_wrap` to `false` in both apps. Window sizes and rendering still differ, so the gap includes more than file I/O.

## Editing latency

Time in milliseconds from sending a key event to a visible change in the first line. In a focused editor window we typed `x` at the start of a 10 MiB log or alternated ⌘1 and ⌘2 between two 1 MiB files.

![Key event latency. Median insertion took 36.4 versus 41.6 ms. Switching tabs took 20.0 versus 48.0 ms.](charts/editing_latency_en.svg)

| Operation | Editor | Median | P95 | Range |
| --- | ---: | ---: | ---: | ---: |
| Insert | LightningText | 36.4 | 52.5 | 12.1–62.0 |
| Insert | Sublime Text | 41.6 | 54.1 | 31.0–60.6 |
| Switch tabs | LightningText | 20.0 | 35.1 | 13.6–46.0 |
| Switch tabs | Sublime Text | 48.0 | 55.3 | 32.6–58.2 |

Each row contains 56 actions. P95 is the 54th value in ascending order. The samples include event delivery, rendering and observation overhead. A few milliseconds can reflect the timing of a screen refresh.

## Memory and idle CPU

Main-process resident memory (RSS) in MiB, 5.5 seconds after the window appeared. Parentheses show the range across four runs. The last two columns give the median of the highest sampled RSS in each run for LightningText (LT) and Sublime Text (ST).

![Median main-process RSS for a 100 MiB log was 205.8 and 237.7 MiB.](charts/resident_memory_en.svg)

| Workload | LightningText | Sublime Text | LT peak | ST peak |
| --- | ---: | ---: | ---: | ---: |
| Blank window | 91.9 (91.8–94.5) | 150.1 (134.3–163.7) | 92.1 | 161.4 |
| 10 MiB log | 104.3 (104.2–109.9) | 151.0 (149.8–177.6) | 104.6 | 173.0 |
| 10 MiB single line | 108.3 (103.1–108.5) | 138.6 (137.6–139.7) | 108.6 | 160.6 |
| 100 MiB log | 205.8 (205.6–205.9) | 237.7 (236.6–238.2) | 206.1 | 260.1 |
| 100 MiB log, wrap off | 205.7 (205.7–205.7) | 237.3 (235.9–237.7) | 206.0 | 256.0 |

With the 100 MiB log at defaults, idle CPU was **0.11%** (0.11–0.12%) for LightningText and **0.05%** (0.04–0.14%) for Sublime Text. One fully occupied core counts as 100%. Both main processes were mostly idle. Helper processes and plug-in hosts are excluded.

## Large-file folder search

LightningText only. **Include large files** was enabled. Each search looked for the literal `NEEDLE` in a folder with one unopened UTF-8 file. All 12 runs returned the only match at the expected offset and skipped no files. The table gives medians and ranges over three processes per case.

![LightningText search peak RSS was about 97 MiB for short lines and 96 MiB for a single line at both file sizes.](charts/search_memory_en.svg)

| File | Time (ms) | Peak RSS (MiB) |
| --- | ---: | ---: |
| 32 MiB short lines | 360.8 (359.9–362.3) | 97.1 (97.1–97.2) |
| 32 MiB single line | 354.6 (353.8–358.3) | 95.9 (95.8–96.0) |
| 96 MiB short lines | 1008.2 (987.1–1013.0) | 97.1 (97.1–97.1) |
| 96 MiB single line | 985.9 (978.7–991.9) | 95.9 (95.9–96.0) |

Tripling the input size increased time while peak RSS stayed nearly flat. [The search code](https://github.com/liangliangpan/lightning-text/blob/main/src/mac/sources/lightning_text/core/project_search.swift) streams eligible single-line literal queries. Regex, multiline queries and some encodings may require a full read with a separate confirmation. The figures above cover the streaming path.

## Check against Build 10

A separate run alternated the two LightningText releases eight times per case, closing each process after the timing endpoint. These numbers use a shorter interval between launches than the comparison above. Compare across each row only. Times are in milliseconds.

| Workload | Build 10 | Build 11 |
| --- | ---: | ---: |
| Blank window | 175.7 (144.2–179.9) | 173.4 (168.3–176.3) |
| 100 MiB log | 256.8 (214.9–268.0) | 264.7 (241.3–288.3) |

The blank-window median fell by 2.3 ms. First text for the 100 MiB log took 7.9 ms longer at the median. The ranges overlap in both cases. This small sample cannot establish a consistent change in launch speed.

## Method

- **Environment.** macOS 27.2, Apple M6, 16 GiB. Both editors ran natively on arm64. We used the LightningText Release build and [Sublime Text’s official Mac package](https://download.sublimetext.com/sublime_text_build_4215_mac.zip). The earlier LightningText control was [Build 10](https://github.com/liangliangpan/lightning-text/tree/0806ff4f824198fce2a2250e0eab7a9824e3febb).
- **Launch.** Start each executable directly with a fresh profile and alternate order. Leave OS caches intact. Default windows were 1,240 × 780 and 784 × 620 points respectively. Start the timer just before spawning. Poll the process window about every 2 ms plus capture time. For files, require the right filename and visible glyphs in a fixed text region below the tabs. Background work can continue.
- **Input.** Logs use 128-byte ASCII records including LF. The 10 MiB long line contains just `x` with no newline. One MiB is 1,048,576 bytes.
- **Editing.** Four fresh processes per editor and operation, 16 actions each. Discard the first two per process. After checking window focus, send macOS key events directly to each test process and sample changes to text pixels away from the caret. Check the expected filename after every switch. Both editors used their shipping executables without test plug-ins. The timer starts just before dispatch, excluding hardware keyboard latency.
- **Resources.** Sample the main process from window appearance through 5.5 seconds, about every 20 ms after first content. Brief peaks between samples can be missed. Idle CPU uses the change in process CPU time from 2.5 to 5.5 seconds.
- **Search.** A temporary optimized build timed the search call and read process peak RSS via `getrusage`, including startup. Replace the last seven bytes of repeated 16-byte records ending in LF or a dot with `NEEDLE` and LF. Search case-sensitively with the normal single-line option. Search peak and the sampled RSS of an open file measure different workloads.

## Features

**Built-in** includes official plug-ins shipped with an app, even if their icons are hidden by default. **Extension** means a separate third-party installation. The listed extensions illustrate possible workflows. We did not test each one or verify exact feature parity.

### Editing and software projects

| Feature | LightningText | Sublime Text | Takeaway |
| --- | --- | --- | --- |
| Multiple cursors and columns | Select next match, all matches or a rectangle | Multiple selections, column editing and splitting selections into lines | Both support bulk edits |
| Navigation | ⌘P for files, ⌘R for symbols or Markdown headings, ⇧⌘P for commands in English or Chinese | Goto Anything, file and project symbols | Similar within a file |
| Split views | Two documents side by side, or source with live preview | Columns, rows, grid and multiple tab selection | Sublime for more open panes |
| Find and replace across files | Preview, individual replacements, undo and unsaved buffers | Find in Files with search scopes and bulk replacement | Both, with limits below |
| Definitions and references | ⇧⌘R scans [local declarations](../GUIDE.md#project-symbols) on demand, including unsaved edits. No persistent index or semantic reference lookup | [Indexing](https://www.sublimetext.com/docs/indexing.html) for definitions and references | Sublime for tracing callers |
| Completions | No project-wide contextual completion | [Suggestions based on project code](https://www.sublimetext.com/docs/completions.html) | Sublime |
| Builds and error navigation | Click file and line links in zsh or SSH console output. Tabs keep running across folder changes | [Build systems](https://www.sublimetext.com/docs/build_systems.html) link output to source lines | Interactive shells or reusable build rules |
| Git changes | Local worktree status, gutter markers, diffs, file staging, commit, history, branches and sync | [Branch and file status](https://www.sublimetext.com/docs/git_integration.html) and [line-level diffs](https://www.sublimetext.com/docs/incremental_diff.html) | LightningText stages whole files |
| Notes and recovery | Draft recovery, scratch tab search, archives and named workspaces | Retains sessions on quit and [separates project definitions from personal workspaces](https://www.sublimetext.com/docs/projects.html) | Personal notes or team settings, respectively |

**Search scope.** By default, folder search skips unopened files over 16 MiB. Open filters to include them. A click on the skipped count explains omissions. Full-file reads for large regex, multiline and non-UTF-8 searches require separate approval for that run. Results with large on-disk hits or truncated at 10,000 matches are read-only.

**Remote work.** Save and pin SSH connections, browse SFTP folders, upload a tree in the background or edit remote text up to 16 MiB. Saving checks the original digest. Unsaved drafts retain their origin and wait for manual reconnection. Git and folder scans operate on local directories. Use open-tab search for remote buffers.

### Logs, APIs and data

| Feature | LightningText | Sublime Text | Takeaway |
| --- | --- | --- | --- |
| Follow a live log | Start at the end of a local or SSH log, inspect context, filter, pause scrolling and track rotation | Built-in Find, terminal tools for continuous following | Fewer steps in LightningText |
| HTTP testing | [Bundled Postman tool](https://github.com/liangliangpan/lightning-text/blob/main/plugins/postman/README.md) with cURL, environments, collections and assertions | Optional [Requester](https://packagecontrol.io/packages/Requester) | Included in LightningText |
| Explore JSON | Tree, JSONPath, formatting and minification | Syntax highlighting, optional [Pretty JSON](https://packagecontrol.io/packages/Pretty%20JSON) for queries and formatting | Included in LightningText |
| Compare JSON | Ignores object key order, preserves array order and numeric spelling | Incremental diffs compare text. Structural comparison needs another tool | LightningText for checking responses |
| Compare two tabs | Side-by-side comparison with inline and byte differences | Optional [Compare Side-By-Side](https://packagecontrol.io/packages/Compare%20Side-By-Side) | Included in LightningText |
| CSV and TSV | Edit cells, apply to the tab and save | Edit text, sort and align with the [CSV extension](https://packagecontrol.io/packages/CSV) | LightningText for cell editing |
| Hex | Linked offsets, bytes and ASCII with insert and overwrite | Reopen and save as Hexadecimal | Both, with different controls |
| Time and encoding | Time zones, timestamps, Base64 and URL encoding and decoding | Extensions or scripts | Included in LightningText |

Suppose an API returned `{"id":7,"ok":true}` yesterday and `{"ok":true,"id":7}` today. A text diff highlights a change. LightningText's JSON diff treats the responses as equal. Change `true` to `false` and the difference appears. This can cut the number of unrelated changes to inspect.

### Writing, extensions and deployment

| Feature | LightningText | Sublime Text |
| --- | --- | --- |
| Markdown and HTML | Markdown outline, full or live split preview with local and remote resources. SVG preview is also available. Markdown screenshots go in `assets/` | Source editing, optional [MarkdownPreview](https://packagecontrol.io/packages/MarkdownPreview) for rendering |
| Flowcharts and mind maps | Bundled draw.io and mind map editors, with presentation mode for diagrams | Separate diagram tool or extension |
| Custom commands | [JavaScript text commands](../plugins/README.en.md) from Tools, the context menu or shortcuts can inspect selection positions and edit selections or the full document with permission | The [Python API](https://www.sublimetext.com/docs/api_reference.html) handles windows, views and events, with [contextual key bindings](https://www.sublimetext.com/docs/key_bindings.html) |
| Extension distribution | Bundled or ZIP install, permissions by capability | [Package Control](https://packagecontrol.io/) for search, installation and updates |
| Platforms | DMG for Apple silicon, macOS 13 or later. Ad hoc signed and unnotarized | macOS, Windows and Linux. The official Mac package includes Intel and Apple silicon |
| Cost | Original code under [GPLv3](../LICENSE), free to use | Free evaluation, [license required](https://www.sublimetext.com/buy) for continued use |

Sources include the [LightningText user guide](../GUIDE.md), [project search implementation](https://github.com/liangliangpan/lightning-text/blob/main/src/mac/sources/lightning_text/core/project_search.swift), [Sublime Text feature overview](https://www.sublimetext.com/) and the default menus, key bindings and settings in Build 4215. LightningText reads some Sublime preferences. Existing Python packages, project files and custom key bindings cannot be imported directly.
