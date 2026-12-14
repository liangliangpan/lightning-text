# LightningText vs. Sublime Text

13 December 2026 · LightningText 1.0 (repository build `54dc583`) and [Sublime Text 4 Build 4215](https://www.sublimetext.com/download) on macOS · [简体中文](sublime_text_comparison.md)

**LightningText is a good fit for investigating logs, testing APIs and writing technical documentation on a Mac. Sublime Text has the advantage for long-term codebase maintenance and cross-platform work.**

| Frequent task | Recommendation | Deciding factor |
| --- | --- | --- |
| Trace a failed API call by request ID | **LightningText** | Log following, request replay and response comparison ship with the app |
| Write documentation with screenshots and flowcharts | **LightningText** | Paste images, preview changes and edit diagrams in one app |
| Edit in bulk or find and replace | **Either** | Both offer multiple cursors, regular expressions and replacement across files. Check the shortcuts and extensions you rely on |
| Find callers in a large codebase | **Sublime Text** | More complete project indexing, definition and reference lookup and contextual completions |
| Share a setup across macOS, Windows and Linux | **Sublime Text** | Reuse project settings and Python plug-ins on all three platforms |
| Take a quick look at a 100 MiB log | **LightningText** | On this Mac, first text appeared after about **0.34 s** versus **1.41 s** for Sublime Text |

[Features](#features) · [Benchmarks](#benchmarks) · [Trade-offs](#trade-offs) · [Product direction](#product-direction) · [Method](#method)

## Features

**Built-in** includes official plug-ins shipped with an app, even if their icons are hidden by default. **Extension** means a separate third-party installation. The listed extensions illustrate possible workflows. We did not test each one or verify exact feature parity.

### Editing and software projects

| Feature | LightningText | Sublime Text | Takeaway |
| --- | --- | --- | --- |
| Multiple cursors and columns | Select next match, all matches or a rectangle | Multiple selections, column editing and splitting selections into lines | Both support bulk edits |
| Navigation | ⌘P for files, ⌘R for symbols in the current document | Goto Anything, file and project symbols | Similar within a file |
| Split views | Two documents side by side, or source with live preview | Columns, rows, grid and multiple tab selection | Sublime for more open panes |
| Find and replace across files | Preview, individual replacements, undo and unsaved buffers | Find in Files with search scopes and bulk replacement | Both, with limits below |
| Definitions and references | Rule-based symbols in one file, text search across files | [Indexing](https://www.sublimetext.com/docs/indexing.html) for definitions and references | Sublime for tracing code |
| Completions | No project-wide contextual completion | [Suggestions based on project code](https://www.sublimetext.com/docs/completions.html) | Sublime |
| Builds and error navigation | Terminal or separately configured tools | [Build systems](https://www.sublimetext.com/docs/build_systems.html) link output to source lines | Sublime |
| Git changes | Compare two buffers, no integrated Git status | [Branch and file status](https://www.sublimetext.com/docs/git_integration.html) and [line-level diffs](https://www.sublimetext.com/docs/incremental_diff.html) | Sublime for review |
| Notes and recovery | Draft recovery, scratch tab search, archives and named workspaces | Retains sessions on quit and [separates project definitions from personal workspaces](https://www.sublimetext.com/docs/projects.html) | Personal notes or team settings, respectively |

**Folder search has a smaller scope than direct file access.** LightningText skips unopened files over 16 MiB and caps results at 10,000. For a 100 MiB log, open it first and use Find or the log filter. Replace All is unavailable when results are truncated.

### Logs, APIs and data

| Feature | LightningText | Sublime Text | Takeaway |
| --- | --- | --- | --- |
| Follow a live log | Filter, jump to the original line and keep following after truncation or rotation | Built-in Find, terminal tools for continuous following | Fewer steps in LightningText |
| HTTP testing | [Bundled Postman tool](https://github.com/liangliangpan/lightning-text/blob/54dc5832ca6342e0eee44cb8b56f647e0ae3504d/plugins/postman/README.md) with cURL, environments, collections and assertions | Optional [Requester](https://packagecontrol.io/packages/Requester) | Included in LightningText |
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
| Markdown and HTML | Full or live split preview with local and remote resources. Markdown screenshots go in `assets/` | Source editing, optional [MarkdownPreview](https://packagecontrol.io/packages/MarkdownPreview) for rendering |
| Flowcharts and mind maps | Bundled draw.io and mind map editors, with presentation mode for diagrams | Separate diagram tool or extension |
| Custom commands | [JavaScript text commands](../plugins/README.en.md) from Tools, the context menu or shortcuts can inspect selection positions and edit selections or the full document with permission | The [Python API](https://www.sublimetext.com/docs/api_reference.html) handles windows, views and events, with [contextual key bindings](https://www.sublimetext.com/docs/key_bindings.html) |
| Extension distribution | Bundled or ZIP install, permissions by capability | [Package Control](https://packagecontrol.io/) for search, installation and updates |
| Platforms | Apple silicon, macOS 13 or later. Ad hoc signed and unnotarized | macOS, Windows and Linux. The official Mac package includes Intel and Apple silicon |
| Cost | Original code under [GPLv3](../LICENSE), free to use | Free evaluation, [license required](https://www.sublimetext.com/buy) for continued use |

Sources include the [LightningText user guide](../GUIDE.md), [project search implementation](https://github.com/liangliangpan/lightning-text/blob/54dc5832ca6342e0eee44cb8b56f647e0ae3504d/src/mac/sources/lightning_text/core/project_search.swift), [Sublime Text feature overview](https://www.sublimetext.com/) and the default menus, key bindings and settings in Build 4215. LightningText reads some Sublime preferences. Existing Python packages, project files and custom key bindings cannot be imported directly.

## Benchmarks

Starting a new process on this Mac, LightningText showed text sooner and the main process used less resident memory. During editing, typing and tab switching were only a few milliseconds apart. The ranges overlap, so these results cannot establish which editor feels smoother.

<!-- online-only -->
All three charts use the same test series (LightningText `54dc583` and Sublime Text Build 4215). In each pair the upper blue bar represents LightningText and the lower orange bar represents Sublime Text. Axes start at zero. Shorter bars mean less time or memory.
<!-- /online-only -->

### Time to first content

Times in milliseconds are medians of four runs. Parentheses show the fastest and slowest run.

<!-- online-only -->
![Median time to first text in a 100 MiB log was 339 versus 1,408 ms at defaults and 383 versus 1,120 ms with wrapping off.](charts/launch_time_en.svg)
<!-- /online-only -->

| Scenario | LightningText | Sublime Text | Median gap |
| --- | ---: | ---: | ---: |
| Blank window appears | **158** (153–221) | 341 (333–343) | 183 ms |
| 10 MiB log, first text | **230** (190–272) | 463 (448–479) | 233 ms |
| 10 MiB single line, first text | **197** (182–200) | 414 (412–428) | 217 ms |
| 100 MiB log, first text | **339** (322–410) | 1,408 (1,377–1,438) | 1,069 ms |
| Same 100 MiB log, wrapping off in both | **383** (323–422) | 1,120 (1,087–1,149) | 737 ms |

The first four rows use defaults. LightningText disables wrapping by default and Sublime Text uses automatic wrapping. The last row is a separate control. Turning off wrapping in both narrowed the gap, so file reading alone cannot explain the whole difference.

### Editing latency

We measured from sending a key event until the document area visibly changed. Each action was measured 56 times per app. All values are in milliseconds. About 95% of actions finished within the **P95** time.

<!-- online-only -->
![Typing and tab switching. LightningText had slightly lower medians and Sublime Text slightly lower P95 times.](charts/editing_latency_en.svg)
<!-- /online-only -->

| Action | LightningText median | Sublime Text median | LightningText P95 | Sublime Text P95 |
| --- | ---: | ---: | ---: | ---: |
| Type one character at the start of a 10 MiB log | 19.6 | 20.6 | 27.4 | 25.0 |
| Switch between two 1 MiB text tabs | 26.2 | 29.8 | 39.9 | 36.9 |

LightningText had lower medians and Sublime Text lower P95 values. Window capture, scheduling and refresh timing can account for a few milliseconds. These measurements suggest similar performance. They do not measure physical keyboard-to-display latency.

### Memory and CPU

Only the main process is included. Helper processes such as plug-in hosts are excluded. Memory is in MiB, close to decimal MB. We recorded resident memory 5.5 seconds after the first window appeared and the highest sample during observation. Each cell gives the median and range of four runs.

<!-- online-only -->
![For a 100 MiB log, median RSS was 166.2 versus 208.6 MiB. Median peaks were 191.4 versus 208.6 MiB.](charts/resident_memory_en.svg)
<!-- /online-only -->

| Scenario | LightningText RSS | Sublime Text RSS | LightningText peak | Sublime Text peak |
| --- | ---: | ---: | ---: | ---: |
| Blank window | 80.1 (79.7–82.7) | 131.4 (127.8–132.1) | 80.2 (79.9–82.8) | 131.4 (127.8–132.1) |
| 10 MiB log | 83.4 (69.8–96.5) | 143.8 (143.6–145.7) | 107.4 (93.1–118.7) | 143.8 (143.6–145.7) |
| 10 MiB single line | 68.9 (68.7–69.4) | 133.1 (129.5–134.0) | 95.1 (94.7–95.3) | 133.1 (132.7–134.0) |
| 100 MiB log | 166.2 (166.0–192.7) | 208.6 (207.8–213.0) | 191.4 (189.7–217.7) | 208.6 (207.8–213.0) |

For the 100 MiB log, LightningText used about **42 MiB (20%) less resident memory**. Peak ranges overlap. One LightningText run reached 218 MiB, so lower resident memory does not guarantee a lower peak on every run.

| Other measurements | LightningText | Sublime Text |
| --- | ---: | ---: |
| Idle CPU with a blank window | 0.16% (0.11–0.16%) | 0.14% (0.08–0.19%) |
| Idle CPU after opening a 100 MiB log | 0.15% (0.13–0.17%) | 0.13% (0.09–0.15%) |
| App bundle on disk | 15.3 MiB | 139.8 MiB |

100% CPU represents one core. Both apps used little CPU at idle. A few seconds of sampling cannot predict battery life. The Sublime Text bundle contains two processor architectures and a Python runtime. Bundle size is a poor proxy for runtime memory.

## Trade-offs

| Product | Strengths | Limitations |
| --- | --- | --- |
| **LightningText** | Fast startup and first view of large logs in this test. Log analysis, HTTP testing, structured data inspection and documentation tools are ready to use | macOS packages only. Limited project navigation, completion, builds and Git integration. Directory searches skip some large files. Following logs can accumulate matches |
| **Sublime Text** | Cross-platform support, mature project indexing, code navigation, multi-pane layouts and builds. Existing Python plug-ins can be reused | Longer wait for the first screen with fresh settings in this test. API testing, structured comparisons and Markdown rendering often require extra tools. Continued use requires a license |

**Practical constraints in LightningText** include following only UTF-8 files on disk without unsaved local changes. Matching lines stay in memory. The HTTP tool can reuse requests, but comparing two responses currently requires manually copying them into tabs. Authentication values you explicitly remember are stored in plain text in local settings. Previewing documents with remote resources can automatically make network requests.

## Product direction

**Focus LightningText on a common workflow for developers, testers and operations engineers on Mac. Find an error in a log, replay the request, verify the difference and document the result.**

The primary audience checks logs and API responses daily. Technical writers who frequently use Markdown, screenshots and diagrams are a second audience. Teams that depend on shared cross-platform projects, Python plug-ins or large codebase indexing can keep Sublime Text for code and use LightningText for troubleshooting and documentation.

### Suggested priorities

These are proposals with acceptance goals. They have no scheduled release. **P0 addresses missed results and memory growth, P1 reduces repeated work and P2 adds code navigation as needed.**

| Priority | Improvement | Problem | Acceptance goal |
| --- | --- | --- | --- |
| **P0 · 1** | Report skipped files and scan on demand | Folder searches can miss important logs | Show skipped files and reasons. Let the user scan a selected 100 MiB log, find a unique ID on the last line and cancel a running scan |
| **P0 · 2** | Bound memory when following logs | Matching rows keep accumulating | Limit retained rows and bytes and report evictions. Keep locating new lines after repeated appends, truncation and rotation |
| **P1 · 3** | Compare HTTP responses directly | Switching between test and production requires copying both responses | Pin a response and compare it with the next as JSON or text. Default to memory-only storage and exclude authentication headers |
| **P1 · 4** | Investigate from a log selection | Users repeatedly copy request IDs and timestamps | Filter by a selected ID, display a selected timestamp in a chosen time zone and return to the source line |
| **P1 · 5** | Navigate Markdown documents | Reading several linked documents makes it hard to return to the starting point | Jump by heading and preserve scroll positions and unsaved edits during back and forward navigation |
| **P2 · 6** | Git changes and project symbols on demand | Reading code requires switching editors | Start with changes against Git in the current file. Then test manually triggered project symbol search. Leave indexing off when unused |

**Release preparation can proceed separately.** Prioritize Developer ID signing, notarization and first launch on a clean Mac before the next general release. Validate the first three proposals on real tasks before investing in ports, a complete build system or continuous project indexing.

**How could the next version be evaluated?** Give users of both apps the same 100 MiB log with a unique request ID and two JSON responses that differ by one field. Ask them to locate the source line, identify the changed field and write a conclusion. Track missed results, elapsed time and manual copies. Remeasure startup, typing, tab switching and long-term memory. Adjust priorities based on the results.

## Method

- **Environment** — Apple M1 Pro, 16 GiB, macOS 14.8.5. Both release builds ran as arm64. The LightningText release build predates this report revision. Sublime Text came from the [official Mac package](https://download.sublimetext.com/sublime_text_build_4215_mac.zip). No personal projects or additional third-party plug-ins were loaded.
- **Files and order** — Both apps used the same `.txt` files. Multiline logs contained 128 bytes per line including a newline and simulated request ID. The single-line file contained repeated lowercase x characters. Each run used a fresh temporary profile. The order alternated. We did not reboot or clear the file cache.
- **Timing** — The clock started immediately before process creation. The system window list confirmed a blank window. File launches also required the expected title and visible glyphs in the document area. This includes startup. It cannot predict opening another file in a running app or establish when full indexing finished.
- **Actions and resources** — Each run used 16 keystrokes or 16 switches alternating ⌘1 and ⌘2. We discarded two warm-ups per run, sampled changes to document pixels and checked the filename after switching. We tracked RSS with `proc_pid_rusage` from first window appearance, sampling about every 20 ms once text appeared. CPU usage came from the change between 2.5 and 5.5 seconds after the first window. Bundle size came from `du -sk`.
- **Scope** — Plain text on one Mac. Mixed Chinese text, syntax highlighting, large repository indexing, resident plug-ins and diagram previews need separate tests.
