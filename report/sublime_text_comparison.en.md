# LightningText vs. Sublime Text

**LightningText 1.0 Build 6** · [简体中文](sublime_text_comparison.md)

The first section compares two LightningText builds on an M6 Mac. The [historical comparison](#benchmarks) covers LightningText `54dc583` and [Sublime Text 4 Build 4215](https://www.sublimetext.com/download) on an M1 Pro. The machines, files and timing methods differ.

## Build 6 on Apple silicon

**Searching a 96 MiB single line used 71% less peak resident memory.** The search still found the only match, seven bytes from the end. A threefold increase in file size from 32 to 96 MiB added less than 1 MiB to the median peak in both layouts.

![Peak resident memory for large folder searches. Build 6 stayed below 119 MiB for all four workloads.](charts/search_memory_en.svg)

| Input | Build 5 peak RSS (MiB) | Build 6 peak RSS (MiB) | Build 5 time (ms) | Build 6 time (ms) |
| --- | ---: | ---: | ---: | ---: |
| 32 MiB, many lines | 150.06 (149.95–150.16) | 118.53 (118.41–118.55) | 384 (378–393) | 318 (316–325) |
| 32 MiB, one line | 213.27 (213.22–213.31) | 118.17 (118.17–118.23) | 460 (457–463) | 320 (316–324) |
| 96 MiB, many lines | 214.33 (214.27–214.38) | 118.58 (118.56–118.59) | 1,154 (1,152–1,156) | 974 (961–981) |
| 96 MiB, one line | 405.53 (405.48–405.58) | 118.36 (118.34–118.38) | 1,385 (1,382–1,386) | 953 (951–973) |

Each cell shows the median and range of three fresh processes. The test searched one unopened UTF-8 file with large files enabled. Records were 16 bytes including LF, or joined with dots into one line. The last seven bytes were `NEEDLE\n`. Every run found one case-sensitive literal match with no omissions. Peak RSS includes the editor. This measures one hit, not the cost of retaining thousands of results or approving a full read.

### Launch and editing

Apple M6, 16 GiB, macOS 27.2, arm64 Release. Build 5 came from `7b36606`. Both copies included the same temporary timing hooks. We alternated order with fresh settings and left file caches intact. Values are medians and ranges. One core equals 100% CPU.

| Measurement | Build 5 | Build 6 |
| --- | ---: | ---: |
| First draw (ms) | 128.55 (122.19–131.74) | 127.22 (121.59–142.95) |
| First draw RSS (MiB) | 116.22 (116.14–116.38) | 115.90 (115.66–116.09) |
| Open 10 MiB log (ms) | 54.29 (24.82–59.15) | 56.91 (48.11–58.51) |
| Idle CPU, log (%) | 0.24 (0.24–0.27) | 0.25 (0.23–0.26) |
| Idle RSS, log (MiB) | 132.92 (132.81–133.17) | 132.53 (132.50–132.70) |
| Peak RSS, log (MiB) | 146.12 (145.89–146.22) | 145.67 (145.59–145.84) |
| Typing (ms) | 1.95 (1.93–1.99) | 1.97 (1.96–1.99) |
| Typing P95 (ms) | 4.27 (2.21–4.39) | 4.67 (4.37–5.22) |
| Switch tabs (ms) | 1.07 (1.07–1.08) | 1.08 (1.07–1.08) |
| Scroll to end (ms) | 0.68 (0.68–0.71) | 0.68 (0.68–0.71) |
| Open 10 MiB line (ms) | 55.71 (54.16–58.44) | 52.74 (49.22–58.49) |
| Idle CPU, long line (%) | 0.24 (0.24–0.26) | 0.25 (0.24–0.26) |
| Idle RSS, long line (MiB) | 131.39 (131.19–131.61) | 130.89 (130.81–130.94) |
| Peak RSS, long line (MiB) | 144.67 (144.44–144.89) | 144.08 (144.00–144.14) |

Startup covers process creation through the first blank editor draw, 12 runs per build. The ranges overlap. A separate first run immediately after compilation took 527 and 508 ms respectively before the final search change. These figures do not predict a cold launch after reboot.

The other measurements use five rounds per build with wrapping off, Menlo 12 and the minimap on. File timing starts in an open window and ends after drawing. The 10 MiB log has 101-byte ASCII records. The long line is 10 MiB of `x`. Idle sampling lasted 2.5 s after a 650 ms settling period. Each editing round inserted 100 characters and switched 40 times between the log and a short tab. The table summarizes each round's median and P95 for insertion including redraw. The historical test below timed changes on screen, so its numbers are on a different scale. Typing P95 increased by 0.40 ms and the 10 MiB log open time increased by 2.62 ms. Both pairs of ranges overlap.

### Sessions and package

Switching folders with two local shells left **2 of 2** alive, whether the console was visible or reopened later. Build 5 retained **0 of 2** once visible. A new tab handled the new directory. Sessions last for the lifetime of the window.

The signed app went from about **17.34 MB to 15.30 MB**. The main executable went from 7.79 MB to 5.73 MB. Sizes sum file lengths using decimal MB. The release no longer dispatches self-tests. The suite checks the shipping app first and runs the self-tests in an isolated Release build. Offline charts and plug-ins remain included.

## Choosing an editor

**LightningText is a good fit for investigating logs, testing APIs and writing technical documentation on a Mac. Sublime Text has the advantage for long-term codebase maintenance and cross-platform work.**

| Frequent task | Recommendation | Deciding factor |
| --- | --- | --- |
| Trace a failed API call by request ID | **LightningText** | Log following, request replay and response comparison ship with the app |
| Write documentation with screenshots and flowcharts | **LightningText** | Paste images, preview changes and edit diagrams in one app |
| Edit in bulk or find and replace | **Either** | Both offer multiple cursors, regular expressions and replacement across files. Check the shortcuts and extensions you rely on |
| Find callers in a large codebase | **Sublime Text** | More complete project indexing, definition and reference lookup and contextual completions |
| Share a setup across macOS, Windows and Linux | **Sublime Text** | Reuse project settings and Python plug-ins on all three platforms |
| Take a quick look at a 100 MiB log | **LightningText** | In the historical M1 Pro test, first text appeared after about **0.34 s** versus **1.41 s** for Sublime Text |

[Features](#features) · [Benchmarks](#benchmarks) · [Trade-offs](#trade-offs) · [Product direction](#product-direction) · [Method](#method)

## Features

**Built-in** includes official plug-ins shipped with an app, even if their icons are hidden by default. **Extension** means a separate third-party installation. The listed extensions illustrate possible workflows. We did not test each one or verify exact feature parity.

### Editing and software projects

| Feature | LightningText | Sublime Text | Takeaway |
| --- | --- | --- | --- |
| Multiple cursors and columns | Select next match, all matches or a rectangle | Multiple selections, column editing and splitting selections into lines | Both support bulk edits |
| Navigation | ⌘P for files, ⌘R for symbols or Markdown headings, ⇧⌘P for commands in English or Chinese | Goto Anything, file and project symbols | Similar within a file |
| Split views | Two documents side by side, or source with live preview | Columns, rows, grid and multiple tab selection | Sublime for more open panes |
| Find and replace across files | Preview, individual replacements, undo and unsaved buffers | Find in Files with search scopes and bulk replacement | Both, with limits below |
| Definitions and references | Rule-based symbols in one file, text search across files | [Indexing](https://www.sublimetext.com/docs/indexing.html) for definitions and references | Sublime for tracing code |
| Completions | No project-wide contextual completion | [Suggestions based on project code](https://www.sublimetext.com/docs/completions.html) | Sublime |
| Builds and error navigation | Built-in zsh and SSH tabs preserve jobs across workspace changes | [Build systems](https://www.sublimetext.com/docs/build_systems.html) link output to source lines | Sublime |
| Git changes | Local worktree status, gutter markers, diffs, file staging, commit, history, branches and sync | [Branch and file status](https://www.sublimetext.com/docs/git_integration.html) and [line-level diffs](https://www.sublimetext.com/docs/incremental_diff.html) | LightningText stages whole files |
| Notes and recovery | Draft recovery, scratch tab search, archives and named workspaces | Retains sessions on quit and [separates project definitions from personal workspaces](https://www.sublimetext.com/docs/projects.html) | Personal notes or team settings, respectively |

**Search scope.** By default, folder search skips unopened files over 16 MiB. Open filters to include them. A click on the skipped count explains omissions. Full-file reads for large regex, multiline and non-UTF-8 searches require separate approval for that run. Results with large on-disk hits or truncated at 10,000 matches are read-only.

**Remote work.** Browse SFTP folders, upload a tree in the background or edit remote text up to 16 MiB. Saving checks the original digest. Unsaved drafts retain their origin and wait for manual reconnection. Git and folder scans operate on local directories. Use open-tab search for remote buffers.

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
| Platforms | Apple silicon, macOS 13 or later. Ad hoc signed and unnotarized | macOS, Windows and Linux. The official Mac package includes Intel and Apple silicon |
| Cost | Original code under [GPLv3](../LICENSE), free to use | Free evaluation, [license required](https://www.sublimetext.com/buy) for continued use |

Sources include the [LightningText user guide](../GUIDE.md), [project search implementation](https://github.com/liangliangpan/lightning-text/blob/main/src/mac/sources/lightning_text/core/project_search.swift), [Sublime Text feature overview](https://www.sublimetext.com/) and the default menus, key bindings and settings in Build 4215. LightningText reads some Sublime preferences. Existing Python packages, project files and custom key bindings cannot be imported directly.

## Benchmarks

**Historical series, 13 December 2026.** The remaining benchmark tables and the three charts below compare `54dc583` and Sublime Text Build 4215. Build 6 was tested separately above.

Starting a new process on this Mac, LightningText showed text sooner and the main process used less resident memory. During editing, typing and tab switching were only a few milliseconds apart. The ranges overlap, so these results cannot establish which editor feels smoother.

The next three charts use the same test series (LightningText `54dc583` and Sublime Text Build 4215). In each pair the upper blue bar represents LightningText and the lower orange bar represents Sublime Text. Axes start at zero. Shorter bars mean less time or memory.

### Time to first content

Times in milliseconds are medians of four runs. Parentheses show the fastest and slowest run.

![Median time to first text in a 100 MiB log was 339 versus 1,408 ms at defaults and 383 versus 1,120 ms with wrapping off.](charts/launch_time_en.svg)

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

![Typing and tab switching. LightningText had slightly lower medians and Sublime Text slightly lower P95 times.](charts/editing_latency_en.svg)

| Action | LightningText median | Sublime Text median | LightningText P95 | Sublime Text P95 |
| --- | ---: | ---: | ---: | ---: |
| Type one character at the start of a 10 MiB log | 19.6 | 20.6 | 27.4 | 25.0 |
| Switch between two 1 MiB text tabs | 26.2 | 29.8 | 39.9 | 36.9 |

LightningText had lower medians and Sublime Text lower P95 values. Window capture, scheduling and refresh timing can account for a few milliseconds. These measurements suggest similar performance. They do not measure physical keyboard-to-display latency.

### Memory and CPU

Only the main process is included. Helper processes such as plug-in hosts are excluded. Memory is in MiB, close to decimal MB. We recorded resident memory 5.5 seconds after the first window appeared and the highest sample during observation. Each cell gives the median and range of four runs.

![For a 100 MiB log, median RSS was 166.2 versus 208.6 MiB. Median peaks were 191.4 versus 208.6 MiB.](charts/resident_memory_en.svg)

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
| **LightningText** | Fast startup and first view of large logs in this test. Log analysis, HTTP testing, structured data inspection and documentation tools are ready to use | macOS packages only. No continuous project-wide index or build error navigation. Git staging is file-level. Remote directories are outside folder search |
| **Sublime Text** | Cross-platform support, mature project indexing, code navigation, multi-pane layouts and builds. Existing Python plug-ins can be reused | Longer wait for the first screen with fresh settings in this test. API testing, structured comparisons and Markdown rendering often require extra tools. Continued use requires a license |

**Practical constraints.** Live monitoring uses saved UTF-8 files. It retains up to 50,000 lines or 16 MiB of line content by default, whichever comes first. Limits apply before filtering. An open editor buffer and object overhead add to process memory. Snapshot filtering can still return all matches. The HTTP tool can reuse requests, but comparing two responses currently requires manually copying them into tabs. Authentication values you explicitly remember are stored in plain text in local settings. Previewing documents with remote resources can automatically make network requests.

## Product direction

**Focus LightningText on a common workflow for developers, testers and operations engineers on Mac. Find an error in a log, replay the request, verify the difference and document the result.**

The primary audience checks logs and API responses daily. Technical writers who frequently use Markdown, screenshots and diagrams are a second audience. Teams that depend on shared cross-platform projects, Python plug-ins or large codebase indexing can keep Sublime Text for code and use LightningText for troubleshooting and documentation.

### Remaining gaps

- Compare two HTTP responses directly in the HTTP tool, without copying them to separate tabs.
- Find project symbols on demand and navigate from console diagnostics to source lines.
- Test Developer ID signing, notarization, first launch and upgrades on a clean Mac before wider distribution.

**How could the next version be evaluated?** Give users of both apps the same 100 MiB log with a unique request ID and two JSON responses that differ by one field. Ask them to locate the source line, identify the changed field and write a conclusion. Track missed results, elapsed time and manual copies. Remeasure startup, typing, tab switching and long-term memory. Adjust priorities based on the results.

## Method

- **Environment** — Apple M1 Pro, 16 GiB, macOS 14.8.5. Both release builds ran as arm64. LightningText was built from `54dc583`. Sublime Text came from the [official Mac package](https://download.sublimetext.com/sublime_text_build_4215_mac.zip). No personal projects or additional third-party plug-ins were loaded.
- **Files and order** — Both apps used the same `.txt` files. Multiline logs contained 128 bytes per line including a newline and simulated request ID. The single-line file contained repeated lowercase x characters. Each run used a fresh temporary profile. The order alternated. We did not reboot or clear the file cache.
- **Timing** — The clock started immediately before process creation. The system window list confirmed a blank window. File launches also required the expected title and visible glyphs in the document area. This includes startup. It cannot predict opening another file in a running app or establish when full indexing finished.
- **Actions and resources** — Each run used 16 keystrokes or 16 switches alternating ⌘1 and ⌘2. We discarded two warm-ups per run, sampled changes to document pixels and checked the filename after switching. We tracked RSS with `proc_pid_rusage` from first window appearance, sampling about every 20 ms once text appeared. CPU usage came from the change between 2.5 and 5.5 seconds after the first window. Bundle size came from `du -sk`.
- **Scope** — Plain text on one Mac. Mixed Chinese text, syntax highlighting, large repository indexing, resident plug-ins and diagram previews need separate tests.
