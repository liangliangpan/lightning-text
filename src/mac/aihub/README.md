# AI Hub native helper

The macOS build compiles this crate and signs the result as
`Contents/Helpers/LightningTextAI`. The `aihub` CLI is a symlink to that binary.
The editor starts the service on demand by default.

Use Apple Command Line Tools, Python 3 and a current stable Rust toolchain
(tested on arm64 with Rust 1.100.1). Cargo needs access to its registry for
the initial fetch. The installed app uses macOS SQLite and TLS frameworks.
It does not bundle a Rust toolchain, Node, Paseo or any model CLI.

## Boundaries

- The existing Swift editor opens the profile directory, obtains the lock and
  passes the locked descriptor on stdin to the first helper. Peers share the
  same per-profile Unix socket. CLI operations also require a per-turn grant.
- One Tokio event loop owns the workspace and SQLite. Sessions and memory use
  the existing AI Hub directory. The CLI of each provider owns its native thread.
  The shared helper defers the first SIGTERM while a task or sign-in is
  active so an update from within a turn can finish. A second SIGTERM or a
  forced exit can interrupt work. Recovery never replays a prompt.
  If the service exits, reopen LightningText to restore enabled background
  settings, or choose **Try again** in the open AI Hub tab.
- The phone connection is opt-in. It makes outbound WebSocket connections to the
  Paseo v2 relay, requires protected Noise NK records and asks for a separate
  password inside the encrypted channel. The relay endpoint can be overridden
  only with a loopback socket address for local testing.
- Desktop and mobile share the local AI Hub directory registry. The phone
  shows the built-in default and registered projects. It can add existing
  folders, create folders and open multiple workspaces per project. A leading
  `~` denotes the Mac user's home. Workspace identities and chat bindings
  persist in SQLite. Removing a project archives its chats and keeps its files.
  The built-in default and projects with running turns cannot be removed.
  Full Access is selected by default in the desktop sharing dialog. Clear it
  to block that mode and exclude elevated and team chats. These filters do
  not sandbox the provider or prevent access to global memory.
- The sidebar workspace title and each agent's chat title are independent.
  Clearing the workspace title restores the generated display name.
- Full Access advertises `workspacePinning` and `workspace.manage`. The
  `workspace.pin.set.request` RPC changes the workspace's `pinnedAt` timestamp
  and subscribers receive a `workspace_update` upsert. SQLite preserves the
  timestamp across restarts and archive undo. Deleting workspace metadata
  or removing the project clears it. Desktop chat pins remain independent.
- Workspace archive, undo, list and recovery operate on workspace IDs, including
  the implicit directory workspace. The archive and its chat membership are
  saved atomically. Undo skips previously archived and deleted chats. The
  mobile SDK has no separate workspace delete RPC. The **Archived workspaces**
  page on the Mac removes the archive and workspace metadata after confirmation.
  The original project, files and archived chat history are kept.
- Single chats support archive, batch close, archived history filters, refresh
  to restore and deletion. Running tasks and out-of-scope sessions block
  mutations. A failed batch rolls back all changes. Chat deletion uses the
  desktop deletion path and leaves the harness's native records intact.
- Anyone with the QR code and password can connect. The default
  **Remember pairing** stores the server identity, Noise keys and
  password in a private, unencrypted `paseo-*.bin` file inside the AI Hub
  directory. The directory uses mode 0700 and the file uses mode 0600.
  The profile directory, permission and relay determine which grant applies.
  The helper rejects linked, damaged or overly permissive files.
  SQLite records the relay and grant for automatic reconnect. On startup the
  helper reads the matching file without creating new credentials.
  **Stop server** and **Stop sharing** cancel pending restores, disconnect all
  phones and move only the relay and access level to `paseo_stopped`. Starting
  again loads that exact credential. **Forget pairing** deletes it while off.
  An explicit temporary pairing stays in memory for this helper run only.
- **Background service** is off by default. The optional empty marker files
  `aihub/keep-alive.enabled` and `aihub/paseo-server.enabled` allow the editor
  to start the helper without an open AI Hub tab. Neither grants access.
  The first keeps the helper alive even with sharing off. The second requests
  startup for a remembered server independently of that preference. Sharing
  has no idle expiry. On background opt-in and last editor disconnect the
  helper retries an outstanding saved grant if needed. A manual stop persists
  across these transitions and helper restarts.
- The optional idle sleep policy is stored in SQLite. The helper owns at most
  one IOKit PreventUserIdleSystemSleep assertion. It never holds a display
  assertion or changes global power settings. The AC-only option uses Darwin
  power source notifications only while protection is requested. It releases
  on battery, UPS or unknown power. Phone sharing includes relay retries and
  waiting for a device. The policy does not extend helper lifetime.
- The adapter targets [Paseo 0.21.5](https://github.com/getpaseo/paseo/tree/v0.21.5).
  It covers chat, discovery, history, live updates, questions, approvals,
  steering, cancellation and chat settings. Retry identifiers for the last 512
  sends and creations are kept only for the life of that share. A new connection
  reloads the timeline with a new epoch. Unsupported RPCs return an error.
  The adapter does not implement remote shell, file editing, Git writes, worktree creation or removal,
  audio, attachment uploads or Paseo account management.

## Outbound Paseo connections

`hosts.rs` lazily manages one socket per saved host while the editor is connected. A private atomic JSON file stores the selected UUID, names, pairing links and passwords. The permanent `local` item is implicit. Only public summaries reach WebKit. Protected v2 offers bind the Noise peer to its key and server ID. Direct network addresses require WSS except on loopback. A session ping measures RTT and detects a lost link. Retryable disconnects back off from two seconds to one minute.

The editor tags workspace calls with `_host`. The manager checks this against the current selection and routes remote calls to that connection’s adapter. Independent subscriptions keep projects, workspaces, agents, permissions and timeline data in memory. Remote events never enter the local phone server. The editor invalidates pending replies when switching connections. A disconnected host cannot silently submit a prompt locally.

Paseo Agents are conversations. Agent Profiles are reusable roles and only shared in Full Access mode. The local store preserves profile keys, delegation settings and per-chat prompt snapshots. Mobile and desktop messages share the same memory loader on the executing host.

## Per-chat Git worktrees

AI Hub describes the workspace CLI when opening a connection for a Git
project and on worktree requests, including resumed turns and steering.
The check covers subdirectories and linked checkouts. The original repository
stays primary. The agent manages other checkouts using explicit paths.
When no explicit bind or reset wins, a successful turn can select a single
new primary checkout from up to 16 literal add targets. One Git listing
filters out auxiliary repositories before checking for ambiguity.
The fallback does not run on cancellation, read-only turns or opt-out.
During an active turn, `aihub workspace status` reports the original project
(`projectDir`), the provider's launch directory (`harnessCwd`) and the current
file view (`workingDir`). A writable agent can run `aihub workspace bind PATH`
with a registered checkout root in the same repository. The caller
must change its own shell directory. The existing provider connection
and its native thread keep their launch directory on resume.
`aihub workspace reset` restores the original view and prior workspace.
Neither action modifies Git or deletes files. A missing or replaced checkout
blocks reads and new turns until the user clears the binding from the
idle chat’s menu in local AI Hub.

## Workspace files and token reports

The Files tab lists the selected project's directories on demand. Filename
search visits at most 20,000 entries in two seconds and returns up to 80
matches. The preview follows changes while visible. Saving a copy always
uses a native destination picker. Add to message places text in the draft
or references the Host path for non-text files. Sending remains explicit.

The server requires a Full Access pairing and a registered workspace for
file reads. It rejects traversal, symlinks, multiply linked files, special
files and the AI Hub profile. The read limit is 4 MiB per file. Paseo
clients can use `file_explorer_request`, `directory_suggestions_request`,
`fs.file.subscribe.request` and `fs.file.unsubscribe.request`. Relay
downloads use `file_download_token_request` followed by a protected file
read. No public download endpoint is opened. Both ends implement chunked
Paseo file frames and accept inline responses from older implementations.

Paseo caches root listings under `.`. In Build 60, the phone's Changes panel
uses the same Full Access and directory checks as Files. It reads local Git
status via `checkout_status_request` and the 0.21.5 SDK's JSON comparison
path (`checkout.diff.get.request` or `subscribe_checkout_diff_request`).
The working tree includes untracked files. Base compares the merge base to
HEAD, and All includes working tree changes. No fetch or Git writes occur.
Each socket can hold four comparisons. FSEvents coalesces changes while
subscribed. Explicit refresh also invalidates active comparisons. Unsubscribe,
owned subscription release and socket close discard pending updates.
Limits are 512 files, 2 MiB of raw diff and 20,000 lines per comparison.
Individual patches over 384 KiB or 6,000 lines and binary files show a status
instead of inline content. Repositories with external clean filters are
declined to avoid running checkout-specific programs.

A Host advertising `features.lightningtextTokenUsage` accepts
`lightningtext_token_usage_request` with `requestId`, `range` (today, 7d,
30d or all), and an optional `harness`. The response uses
`lightningtext_token_usage_response` and carries the local token report
plus the Host calendar date. Restricted grants aggregate only visible
sessions, including archived ones. Reports are requested on demand and
never merged into the viewing Mac's SQLite ledger. The entry stays hidden
on Hosts without the extension.

## Scheduled prompts

Local schedules use the same SQLite store and turn pipeline as interactive requests. The helper arms a single timer for the earliest enabled schedule, checking wall time at most once a minute between deadlines. With no active timers it awaits a notification. Closing the editor follows the existing background preference. Restart skips missed deadlines and records interrupted runs without resending their prompts. A durable in-flight marker prevents overlap. Only the latest 20 runs per task are kept, with a separate total for run limits.

The built-in desktop action `externalSchedules` is local only. It reads Codex automation metadata from `$CODEX_HOME/sqlite/codex.db` and `$CODEX_HOME/automations/*/automation.toml` (default `~/.codex`) and standalone Paseo schedules from `$PASEO_HOME/schedules` (default `~/.paseo`). Opening or refreshing the view rereads the catalog, with no background poll. Standalone writes check the inspected revision before calling the local Paseo CLI. The check and the CLI operation are separate. An edited prompt is passed as a command argument.

**Codex account** imports a JSON array of up to 200 entries with name, status (active, paused or completed), rule and optional lastRunAt / nextRunAt (RFC 3339 or null). Import atomically replaces the local profile’s codex-schedules.json (0600). No ChatGPT session or credentials are needed by the helper. The snapshot has no live subscription. No external entry is inserted into the AI Hub scheduler or published through the phone schedule RPC.

Paseo schedule RPCs are available to Full Access shares. Both the server and client support rolling intervals and five-field cron expressions. The UI always disables immediate execution on creation. Attached chats inherit the target permissions. New local chats use the selected harness mode or its ordinary default. The helper rejects worktree and external MCP configuration for local schedules. The client preserves existing settings on an official daemon. AI Hub peers check the last update timestamp during mutation. For other servers a fresh inspection detects a stale form before sending the update.

## Harness preferences and compaction

The local SQLite registry keys desktop preferences by host. A revision check protects concurrent edits. The usage panel and chat model picker share the visibility filter. The full provider catalog remains available for settings and bound sessions. A new desktop chat snapshots supported local context overrides for its initial model. Explicit roles, scheduled jobs and separate phone chats keep their own settings.

ACP follows [session config options](https://agentclientprotocol.com/protocol/v1/session-config-options). Check advertised choices and switches against the refreshed options before sending. Codex uses thread-local [configuration](https://developers.openai.com/codex/config-reference/). No harness configuration file is modified.

Standalone settings are validated at save and resume. For both DSH providers, combine model metadata and [compaction](https://github.com/deepseek-ai/deepseek-harness/blob/master/packages/compaction/compaction-basic/README.md) into a private, temporary `--patch` file. Preserve the shared catalog when the API-key adapter receives a chat-specific model array. The account adapter supports modelOverrides. Only Desktop models imported by the helper can be rewritten in custom routes. With an explicit window, bound output and headroom together to preserve the requested input share or at least half the window when no ratio is specified. [Qoder](https://docs.qoder.com/zh/cli/model) receives `--context-window`. [Antigravity](https://github.com/google-antigravity/antigravity-cli/releases/tag/1.5.32) receives `AGY_CLI_AUTO_COMPACT_OVERRIDE`. Keep these process settings out of ACP set_config_option requests, probes and account commands.

The `dsh-desktop` provider launches the installed Dataelem app's own CLI with its private Electron profile. A separate cache reads the same profile for model discovery. Desktop 0.15 can reply to ACP initialization before registering its custom providers. AI Hub briefly defers the first session request for that connection. The packaged Electron CLI also omits compaction notifications, so the per-process overlay loads `dsh-events.cjs` for active chats. For compaction it forwards the session ID, compaction ID and phase. For token statistics it forwards numeric counters and turn, provider and model identifiers. The ledger keeps provider-qualified model keys for both assistant and compaction events. It never changes the installed DSH bundles or profile.

Compaction status is transient. The [Codex app-server](https://developers.openai.com/codex/app-server/) reports the contextCompaction item lifecycle. ACP can send compaction_update and compaction_summary_chunk when the client advertises session.compaction. AI Hub tracks active IDs per turn, omits internal summaries and forwards Paseo loading/completed status without consuming a message cursor. History requests include live state so an editor can reattach.

## Shared scratchpad

Each AI Hub database holds one versioned Markdown note. Settings → Shared
scratchpad selects the sync host for this Mac and its Full Access Paseo clients
independently of the chat host. Choose Local (default) on the primary Mac and
select that Mac on each other Mac. Existing notes and histories stay in their
original databases. Full Access devices paired to a forwarding Mac can read and
edit the selected note and access its history.

The paired Mac resolves the target from its own settings. Only scratchpad
operations can be forwarded. The inter-Hub RPC is terminal. A destination
running Build 55 or later rejects chains and cycles with AI_PAD_NOT_PRIMARY.
An unavailable target never falls back to a different book. A stale write is
rejected before forwarding if the book ID differs. Only hints from the selected
host reach mobile subscribers. Reconnects and target changes trigger a refresh.
A background server opens just the selected link when needed and releases it
when the final subscriber and pending request are gone.

The built-in
`lightningtext-scratchpad` client bundle has no npm or server-side installation
step. Use Paseo 0.21.5 or newer. Approve that host's plugin when prompted,
then open **Plugins → Shared scratchpad** at the top of the phone sidebar.
This sidebar group is separate from the host's plugin management settings.
The catalog declares the supported version range even on cache hits. Without
it, Paseo treats the plugin as targeting versions before 0.8 and skips approval.

AI Hub's connected device list shows whether the mobile client has requested
the catalog and opened the scratchpad on this connection. These milestones
come from existing replies, require no polling and reset on disconnect.
Sending the catalog does not imply approval. Restricted connections cannot
fetch the bundle or use either note RPC.

The server assigns a stable book ID and monotonic revisions. A mobile client
subscribes to `changes` and calls `scratchpad` via plugin RPC. A desktop uses
`lightningtext_scratchpad_request` and receives revision hints from its chosen
server. The RPCs share one implementation. Clients reconcile on open, foreground,
reconnect and change notifications. There is no periodic version check.
The Mac saves a local draft after 300 ms of inactivity and before sending.
Both clients upload after 800 ms of quiet or 5 seconds of continuous editing,
with a single in-flight write and a coalesced follow-up. Unacknowledged retries
keep their operation ID. The server retains the last 1,024 receipts. Keep
Paseo open until edits sync. An unsent mobile draft lives in memory only.

Non-overlapping edits and independent appends merge on the server. Conflicting
edits pause uploads until the user chooses a version or combines them. The limit
is 256 KiB of UTF-8. History retains up to 30 snapshots and 5 MiB, grouping
successive edits from the same client for up to a minute. Restoring a version
creates a new revision. Notes and Mac drafts stay in the local AI Hub SQLite
database and are never included in the AI prompt unless explicitly attached.

### Scratchpad attachments (Build 56)

Both transports use the same book-scoped Full Access operations. The primary
stores original bytes in a private `scratchpad-files/<sha256>` directory under
its AI Hub profile. Markdown holds `[name](attachment://<sha256>)` or an image
link with the same URI. A name is a display label, never a path. The local
Mac picker and drag/paste staging use opaque private handles. A paired client
cannot invoke these or change storage preferences.

- `fileBegin` reserves space for a digest, size and optional JPEG thumbnail.
  The reply gives the existing offset or reports a completed duplicate.
  `filePut` accepts base64 blocks up to 256 KiB at that offset. The primary
  verifies the entire SHA-256 before publishing the object. Incomplete files
  cannot be downloaded. Clients insert links only after completion.
- `fileInfo` returns size and thumbnail on demand. `fileText` reads UTF-8 up
  to 256 KiB. `fileRead` returns an original in bounded chunks. The Mac
  checks the digest before use. Cache cleanup evicts old downloads first
  with a 200 MiB target. Partial transfers can be resumed while retained.
- `fileUsage` reports the primary's limits and reserved space. Local settings
  default to 50 MiB per file, 1 GiB total and 7 days. Admission also caps the
  store at 4,096 objects. Reference changes force a history checkpoint.
  New uploads and settings visits collect expired objects without polling.
  Manual cleanup protects the live note, its retained history and uploads
  touched in the last hour. A removed link does not immediately erase bytes.
- Older clients can preserve links as text. Update both the primary and
  forwarding hosts to view attachments in Paseo. The mobile bundle renders
  nearby cards and text. Saving originals and Quick Look require a Mac.

### Experimental phone uploads (Builds 57–59)

The paired Mac supplies the signed helper's embedded client bundle. Opening
**＋** mounts a Paseo `HtmlFrame` with three native file inputs for photos,
camera and documents. It uses no network origins, forms, deep links or chat
messages. Selection depends on the device WebView, its permissions and the
available activities. No application can select a file on the user's behalf.
Keep the note open until it syncs. Close the picker to stop remaining work.
Files that have already finished remain attached.

`scratch-picker.html` is embedded as a raw JS template. Keep backticks and JS
template substitutions out of the page. The page hashes the selected bytes in
slices. Photos, camera results and documents keep the exact bytes supplied
by the OS. Only the existing JPEG preview uses a canvas. Build 59 starts each
file with three 60 KiB blocks. It measures acknowledged throughput, round-trip
delay and the spacing between replies to adjust between two and ten blocks
of 32, 60 or 128 KiB. At most 1.25 MiB of raw file data can be in flight.
Delayed replies reduce the window and outstanding blocks drain without
cancellation. The progress line excludes bytes from earlier attempts.
The paired Mac reserves up to ten requests for upload blocks and keeps four
separate slots for other note operations when forwarding to a primary.

The isolated frame uses JSON. The outer component sends a top-level Uint8Array
via Paseo plugin input frames (0x22, method `upload`) when the paired Mac
confirms `binaryUpload` at fileBegin. The payload contains the book UUID,
lowercase SHA-256 and decimal offset, each followed by LF, then the raw bytes.
A forwarding Mac can send `storeBlock` to a protected Host advertising
`lightningtextBinaryUpload`. That operation always terminates at the primary.
Older peers keep the JSON block format. After a binary failure, retry
uses JSON from the last confirmed offset. All paths retain Full Access,
book checks and the existing encrypted transport. No extra sockets are opened.
The primary validates the digest before the phone appends a link. The picker
keeps an interrupted selection for retry while mounted. A completed index
suppresses duplicate links after a lost acknowledgment.

The embedded page may run in an opaque origin without Web Crypto. The MIT
licensed `vendor/picker-sha256.js` contains the browser bundle of the SHA-256
export from `@noble/hashes@2.4.0`. To reproduce it, install that exact version
and `esbuild@0.25.12` in a temporary directory and run this in that directory.

```sh
echo "export { sha256 } from '@noble/hashes/sha2.js'" | node_modules/.bin/esbuild \
  --bundle --minify --platform=browser --target=es2017 --global-name=padHash \
  --outfile=hash.js --legal-comments=none
```

Preserve the package LICENSE in the header, followed by `const pickerHash=`,
the JSON-quoted contents of `hash.js` and a semicolon. The code runs only
inside the picker. No npm packages are needed to build or run the app.

## Local verification

Run from the repository root.

```sh
export CARGO_TARGET_DIR="$PWD/.build/aihub"
cargo test --manifest-path src/mac/aihub/Cargo.toml --locked
./src/build.sh release
python3 src/mac/tools/regression.py
```

The optional client interoperability test needs Node 24 and the Paseo SDK
only on the developer machine. It uses a loopback relay, temporary profile
and local fixtures for all five harnesses. Package installation is the only network step.

```sh
(
  set -eu
  testdir="$(mktemp -d "${TMPDIR:-/tmp}/lt-paseo.XXXXXXXX")"
  trap 'rm -rf -- "$testdir"' EXIT
  npm install --prefix "$testdir" --ignore-scripts --no-audit --no-fund \
    @getpaseo/client@0.21.5 @getpaseo/protocol@0.21.5 @getpaseo/relay@0.21.5 ws@8
  node src/mac/tools/ai_scratchpad_test.mjs
  cp src/mac/tools/ai_paseo_test.mjs "$testdir/"
  TMPDIR="$testdir" node "$testdir/ai_paseo_test.mjs" \
    build/mac/LightningText.app/Contents/Helpers/LightningTextAI \
    src/mac/tools/ai_service_test.py
)
```

The test uses a temporary profile and a loopback relay. It checks local
credential permissions, automatic reconnect, grant separation, revocation,
corruption, workspace files, subscriptions and remote token reports.
Both the credentials and profile are disposable.

For a phone trial, quit other LightningText builds using the same profile.
Open the app under `build/mac`, then AI Hub settings and **Phone pairing**.
Use a disposable profile and uncheck Full Access. Scan with Paseo,
enter the password and check the host, chat list, streamed text and reconnect.
Stop sharing after testing. This step contacts the configured relay and running
a real agent can consume quota.
