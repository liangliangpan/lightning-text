# LightningText Plug-in Protocol

**API v4** · See [简体中文](README.md) for the Chinese edition. The bundled guide is available offline from Help → Plug-in Protocol and Settings → Plug-ins → View Plug-in Protocol. The host also runs v3 text commands and v1 or v2 document editors and tools.

Distribute a plug-in as a ZIP. Choose its kind by how people will use it. Manage installation and grants in Settings → Plug-ins.

| Task | `kind` | API | How it runs |
| --- | --- | --- | --- |
| Transform plain text in the current editor | `text` | 4 or 3 | Tools menu, shortcut or optional v4 context menu. No icon, tab, window or command palette entry. Skip to section 10. |
| Build a dashboard or API client | `tool` | 2 | Open a tool tab to load local HTML, CSS and JavaScript on demand. |
| Edit a custom document such as a mind map | `editor` | 2 | Create or open a document. The host handles saves and recovery. |

The web SDK, logs and file APIs in sections 1–9 apply to plug-ins with a UI. Text commands use the synchronous JavaScript API in section 10.

### SDK compatibility

Web plug-ins use `window.LT`. Older bundles can keep using `window.SL`, an alias for the same SDK. The rename preserves versions, grants and message formats. The manifest `id` identifies a plug-in regardless of its ZIP filename.

On first launch, LightningText imports missing preferences, sessions and plug-ins from `~/.sublime-lite/`. The former built-in IDs `org.sublimelite.mindmap` and `org.sublimelite.drawio` map to `org.lightningtext.mindmap` and `org.lightningtext.drawio`. Icon order, enabled state, settings and unsaved documents carry over. Keep third-party IDs unchanged. Older logs stay in place. New logs go to `~/.lightning-text/logs/plugins/`.

Mind Map reads version 1 of both `sublime-lite.mindmap` and `lightning-text.mindmap`. New snapshots use the latter. Diagrams retain draw.io XML.

## 1. Build a tool in five minutes

Create a `TabInfo` directory with these three UTF-8 files. The tool displays the current tab and tab count, refreshing when the title or settings change.

### manifest.json

```json
{
  "apiVersion": 2,
  "id": "org.example.tabinfo",
  "version": "1.0.0",
  "name": { "en": "Tab Info", "zh-Hans": "标签信息" },
  "kind": "tool",
  "entry": "index.html",
  "icon": { "symbol": "list.bullet.rectangle" },
  "permissions": [],
  "settings": [
    { "key": "prefix", "type": "string", "label": "Prefix", "labelZh": "前缀",
      "default": "Current tab", "required": true },
    { "key": "showCount", "type": "boolean", "label": "Show count",
      "labelZh": "显示数量", "default": true }
  ]
}
```

### index.html

```html
<!doctype html>
<meta charset="utf-8">
<h2 id="title"></h2>
<p id="count"></p>
<script src="./app.js"></script>
```

### app.js

```js
const unsubscribe = []
function render() {
  const { tabs, activeTab } = LT.environment
  document.querySelector('#title').textContent = LT.settings.prefix + ' · ' + activeTab.title
  document.querySelector('#count').textContent = LT.settings.showCount ? String(tabs.length) : ''
}

LT.register({
  open({ settings, environment, tabId, locale, dark }) {
    document.documentElement.lang = locale
    document.documentElement.style.colorScheme = dark ? 'dark' : 'light'
    if ('theme' in LT) {
      unsubscribe.push(LT.on('languageChanged', value => { document.documentElement.lang = value }))
      unsubscribe.push(LT.on('themeChanged', value => {
        document.documentElement.style.colorScheme = value.dark ? 'dark' : 'light'
      }))
    }
    render()
    for (const event of ['tabsChanged', 'activeTabChanged', 'activeTabTitleChanged', 'settingsChanged']) {
      unsubscribe.push(LT.on(event, render))
    }
  },
  dispose() { unsubscribe.forEach(stop => stop()) }
})
```

### Package and install

From the repository root run the command below, or zip the three files directly at the archive root.

```sh
python3 src/mac/tools/pack_plugin.py /path/to/TabInfo /tmp/TabInfo.ltplugin.zip
```

Choose Settings → Plug-ins → Install ZIP…, select the archive and click Open. Plug-ins without additional file, network or command access need no extra approval. Install trusted packages only. Plug-ins can read documents opened with them, project paths and tab titles, including the first line of a scratch tab.

## 2. Manifest

| Field | Contract |
| --- | --- |
| `apiVersion` | Integer 4 or 3 for `text`, 2 for `tool` and `editor`. Legacy v1 permissions must be empty. |
| `id` | Lowercase reverse domain name with at least two components. Digits and hyphens are allowed. Maximum 100 characters. |
| `version` | Three numeric parts such as `1.2.0`. Change it for each update. |
| `name` | Localized name with required `en` and optional `zh-Hans`. |
| `kind` | `text`, `tool` or `editor`. Tools omit `document` and do not participate in document saves or recovery. |
| `icon` | Prefer an SF Symbol. A file such as `{"file":"icon.png"}` can be up to 255 × 255 pixels and 128 KiB. |
| `entry` | Path relative to ZIP root. Use `.js` for text commands and `.html` for web views. |
| `document` | Required for editors only. Declares UTF-8 documents and extensions. |
| `permissions` | Text commands require exactly `["text.edit"]`. Web plug-ins can omit this field, supply an empty array or request `network`, `commands`, `filesystem.read` (section 9) or `aihub.compose` (section 3.1). |
| `textCommands` | For `text` only. Declare 1–32 commands as described in section 10. |
| `commands` | Up to 32 trusted programs or fixed actions for web plug-ins. Declare together with the `commands` permission. Invocation names must be unique. |
| `settings` | Up to 64 entries. Defaults to an empty array. |
| `defaultEnabled` | Built-ins default to off when omitted. User ZIPs start enabled. |
| `defaultPinned` | Boolean for the initial built-in tab bar pin, default true. Saved choices take precedence, including legacy diagram preferences. User web plug-ins start pinned. Text commands cannot be pinned. |

## 3. Settings and environment

Before `open`, the host merges defaults with overrides into a read-only snapshot. It stores values locally by plug-in ID. Loaded plug-ins receive changes saved in Settings → Plug-ins → Configure…. Reset restores defaults and clears grants when you save.

```json
{
  "settings": [
    {"key":"endpoint", "label":"API URL", "labelZh":"服务地址", "type":"string", "required":true},
    {"key":"pageSize", "type":"integer", "default":20, "min":1, "max":200},
    {"key":"ratio", "type":"number", "default":1.5, "min":0.1},
    {"key":"autoRefresh", "type":"boolean", "default":false},
    {"key":"format", "type":"enum", "options":["table","json"], "default":"table"}
  ]
}
```

- Each `key` is unique within the plug-in. Start with a letter and use up to 64 letters, digits, underscores, periods or hyphens. `constructor` and `prototype` are reserved.
- `label` and `labelZh` provide English and Chinese labels, falling back to the key. Supply `type` and match its JSON type in `default`. Numeric `min` and `max` are inclusive. Enum options must be distinct nonempty strings.
- `required` defaults to false. Required strings need a non-whitespace character. Zero and false are valid. Fill missing required fields in Configure. Optional fields without defaults may be absent.
- Plug-in JavaScript can read these ordinary local settings. Keep passwords and long-lived secrets out of settings, manifests and source.

### Initial state and events

The host calls `open({ mode, text, tool, locale, dark, settings, environment, tabId })` on each page creation or rebuild. The arguments remain snapshots. Read current state from `LT.settings`, `LT.environment` and `LT.tabId`.

```json
{
  "tabs": [
    {"id":"a1", "title":"notes.md"},
    {"id":"b2", "title":"Tab Info"}
  ],
  "activeTab": {"id":"b2", "title":"Tab Info"},
  "project": {"name":"demo", "path":"/Users/example/src/demo"}
}
```

`tabs` follows tab bar order. Entries contain only a session ID and display title. Distinguish duplicate names by ID. Other documents’ paths and contents are omitted. `activeTab` tracks focus, including split panes. `tabId` always identifies the plug-in’s own tab.

Every web plug-in sees `LT.environment.project`. It is `null` until a folder opens, then holds its `name` and absolute `path`. Without an explicit folder, the first successfully opened file supplies its parent directory. Tab changes, hiding the sidebar or adjusting search scope leave this root unchanged. Read the snapshot again from `LT.environment` when the project changes. Reading files requires a separate `filesystem.read` grant (section 9).

| Event | Callback arguments (new, old) | Trigger |
| --- | --- | --- |
| `tabsChanged` | Tab arrays | Create, close, reorder or rename a tab |
| `activeTabChanged` | Tab objects | Active ID changes, even with identical titles |
| `activeTabTitleChanged` | Tab objects | Display title changes on switch, first-line edit or Save As |
| `projectChanged` | Project objects or `null` | Path changes, even without a tab switch |
| `settingsChanged` | Effective settings | Saved values change |
| `languageChanged` | Locale string | The interface switches between `en` and `zh-Hans` |
| `themeChanged` | Theme object | The selected theme, its base or color overrides change |

Since Build 19, web tools and editors can read `LT.locale` and `LT.theme` without new permissions or manifest fields. The frozen theme has `name`, `dark` (true for Monokai-based themes) and `colors` (frozen custom hex overrides, possibly empty). The initial `open` snapshot includes `theme` alongside `locale` and `dark`. Both getters update before either event fires. Opening does not emit events. Detached pages catch up on return. On earlier hosts, check `'theme' in LT` before subscribing to avoid `INVALID_EVENT`.

```js
const stop = LT.on('activeTabTitleChanged', (current, previous) => {
  console.log(previous.title, current.title)
})
// Call stop() to unsubscribe.
```

Listeners live as long as the WebView. By default the most recently hidden web editor stays resident for 60 seconds, adjustable in Settings → Editing. Disposal ends subscriptions. Reopening supplies fresh state without polling or a persistent process.

### 3.1 Compose a draft in AI Hub

Starting in LightningText Build 49, API v2 tools and editors can request `aihub.compose`. In the example in section 1, set `"permissions": ["aihub.compose"]` in `manifest.json`. Add `<button id="compose">Review in AI Hub</button>` before the script tag in `index.html` and append this handler to `app.js`.

```js
document.querySelector('#compose').onclick = async () => {
  try {
    await LT.aiHub.compose({title: 'Review weekly report', text: 'Please check the dates in this report.'})
  } catch (error) {
    document.querySelector('#count').textContent = error.message
  }
}
```

Repackage and install the ZIP. Select **Create drafts in AI Hub** during permission review. The grant starts unchecked and can be revoked in plug-in settings. Older hosts reject manifests with unknown permissions. This grant does not expose `LT.ai`, chat history, sending or approval APIs.

- Call from the ready, active plug-in tab in the current window. The Promise resolves to `true` when the host accepts the draft. It opens or selects the AI Hub tab in that window. Existing conversations keep their drafts. AI Hub asks before replacing a draft that has no session yet.
- Required `text` must contain non-whitespace, with no NUL, up to 512 KiB. Optional `title` accepts a single line of plain text without control characters up to 512 bytes. Both limits count UTF-8 bytes. No other fields are accepted.
- The title appears immediately. The tab restores the draft and title after WebView eviction. The user's first send creates a conversation on the selected host. A blank or omitted title uses the first 60 characters of the message. Composing alone does not transmit the draft to a remote host or model or approve any action.
- Errors include `PERMISSION_DENIED` for missing declaration, grant or active page, `INVALID_REQUEST` for invalid fields, `REQUEST_TOO_LARGE` for size limits, `AI_HUB_UNAVAILABLE` for a disabled or unavailable AI Hub and `AI_BUSY` for another pending draft in this window.

### 3.2 Open a link in the default browser

Starting with Build 70, every web tool and editor (API v1 and v2) can call `LT.openWebLink(url)` from a ready, active tab. No new manifest fields or `network` grant are required. Add `<button id="help">Help</button>` to the tool in section 1 and put this handler in the external script.

```js
document.querySelector('#help').onclick = async () => {
  if (typeof LT.openWebLink !== 'function') return
  try {
    await LT.openWebLink('https://example.org/guide?q=1#intro')
  } catch (error) {
    if (!error.message.includes('CANCELLED')) console.warn(error.message)
  }
}
```

- Older hosts lack this method. Use an HTTP or HTTPS URL with a host, up to 8192 UTF-8 bytes. Credentials, whitespace, control characters and backslashes are rejected. Encode query parameters.
- For each third-party request, LightningText shows the plug-in name, ID and full URL for confirmation. Built-in plug-ins open links directly. The plug-in stays on its page and receives no site content. Keep sensitive information out of URLs.
- The promise resolves to `{opened:true}`. Invalid addresses and disabled, inactive or unready pages yield `PERMISSION_DENIED`. A busy confirmation sheet yields `BUSY`, cancellation or a stale page during review yields `CANCELLED`, and browser failure yields `OPEN_FAILED`.
- Text commands use a synchronous variant in section 10.2. This method grants no access to AI Hub conversations.

## 4. HTTP requests

Declare `"permissions": ["network"]`. The single HTTP/HTTPS grant starts unchecked. Granting it allows any HTTP or HTTPS URL, including localhost and intranet addresses. Plug-ins can transmit data they receive. Prefer HTTPS to avoid exposing data in transit.

```js
async function refresh() {
  const output = document.querySelector('#result')
  try {
    const response = await LT.http.get(LT.settings.endpoint, {
      params: { page: 1 },
      headers: { Accept: 'application/json' }
    })
    output.textContent = response.ok
      ? JSON.stringify(response.data, null, 2)
      : 'HTTP ' + response.status
  } catch (error) {
    output.textContent = error.message
  }
}
```

| Call | Behavior |
| --- | --- |
| `LT.http.get(url, options)` | GET with optional `params`, `headers` and `signal` |
| `LT.http.post(url, data, options)` | JSON-encodes data with default Content-Type application/json |
| `LT.http.request({url,method,params,headers,body,data,signal})` | GET, HEAD, POST, PUT, PATCH, DELETE or OPTIONS. A UTF-8 `body` string is used unless `data` takes precedence. |

Results contain `status`, `ok`, lowercase `headers`, raw text `body` and `data` (parsed JSON or other UTF-8 text). Non-2xx responses resolve normally. Redirects are not followed automatically. Network errors, missing grants and cancellation reject the Promise.

A separate host service performs requests. Pages cannot directly access other origins. The service has no shared browser session, persistent cookies or credential cache. Supply authorized headers as needed. Treat responses as data and display text via `textContent`.

## 5. Local commands

In v2, declare `"permissions": ["commands"]` and list programs or fixed actions in `commands`. Both forms can coexist. Each starts unchecked and is revocable in Settings → Plug-ins → Configure…. A `required: true` entry blocks launch until granted. Optional entries can stay unchecked.

### 5.1 Per-program approval

Merge the following fields into a tool manifest. Declare each program once. Invoke it by name and use `description` to explain its purpose.

```json
{
  "permissions": ["commands"],
  "commands": [
    {"executable":"git", "description":"Read the current project history", "required":true}
  ]
}
```

**Only approve programs for trusted plug-ins.** The host runs the executable outside the sandbox as the current user. The plug-in can pass arbitrary arguments. The program can use files, environment variables, login credentials and the network, and launch other programs. The description does not restrict it. A Git grant includes writes. A program can use the network even without the HTTP grant. Approval applies to this plug-in across all projects.

- `executable` is a filename of 1–80 characters beginning with an ASCII letter or digit, followed by letters, digits or `_ . + -`. Paths are invalid. Optional `description` takes 1–160 characters. Omit fixed-action fields `id`, `name`, `arguments`, `parameters` and `workingDirectory`.
- Installation shows the resolved path. The host searches its `PATH`, `/opt/homebrew/bin`, `/usr/local/bin`, `~/.local/bin` and `~/bin`. Users may select a matching filename. Interactive shell profiles are not loaded. Common shells, script interpreters and privilege escalation utilities cannot be selected directly.
- Each invocation verifies the entry file’s resolved path, identity and SHA-256. Removal, replacement or change yields `CLI_CHANGED`. Review and grant the path again. Dependencies, interpreters and project configuration fall outside that check.
- `LT.commands.run(executable, args, { stdin, signal })` accepts an optional array of up to 1,024 strings totaling at most 128 KiB in UTF-8. U+0000 is forbidden. The host passes arguments directly, preserving spaces, wildcards and `$HOME` literally. The current project root or system temporary directory becomes the working directory. Calls cannot override it or supply environment variables.
- The result is `{ exitCode, stdout, stderr }` with UTF-8 output. A nonzero exit still resolves. Launch failure, missing permission or cancellation rejects the Promise. Start requests only while the page is visible.

The Git history example below requires `<pre id="history"></pre>` in the HTML. It uses the project name and path to show the last 20 commits when a project opens or changes.

```js
const output = document.querySelector('#history')
let request
const stop = []
async function refreshHistory() {
  request?.abort()
  if (LT.environment.activeTab.id !== LT.tabId) return
  const project = LT.environment.project
  if (!project) {
    output.textContent = 'Open a project folder first'
    return
  }
  output.textContent = project.name + ' · Loading…'
  const current = request = new AbortController()
  try {
    const result = await LT.commands.run(
      'git', ['log', '-n', '20', '--oneline'], {signal: current.signal}
    )
    if (!current.signal.aborted) {
      output.textContent = project.path + '\n' + (result.exitCode === 0 ? result.stdout : result.stderr)
    }
  } catch (error) {
    if (!current.signal.aborted) output.textContent = error.message
  }
}
LT.register({
  open() {
    stop.push(LT.on('projectChanged', refreshHistory))
    stop.push(LT.on('activeTabChanged', refreshHistory))
    refreshHistory()
  },
  dispose() {
    stop.forEach(off => off())
    request?.abort()
  }
})
```

### 5.2 Fixed actions in the sandbox

Existing declarations and grants keep working without gaining per-program access. Prefer a fixed action when the table below covers the task. Supply a unique `id`, descriptive `name`, executable and argument array. Invoke it by ID with a named parameter object as the second argument.

```json
{
  "permissions": ["commands"],
  "commands": [
    {"id":"count","name":"Count lines","executable":"wc","arguments":["-l"]},
    {"id":"git-log","name":"Recent commits","executable":"git","workingDirectory":"workspace",
     "arguments":["log","--oneline","-n","${count}"],
     "parameters":{"count":{"type":"integer","min":1,"max":100}},
     "required":false}
  ]
}
```

```js
const stats = await LT.commands.run('count', {}, { stdin: 'a\nb\n' })
const history = await LT.commands.run('git-log', { count: 10 })
if (history.exitCode === 0) console.log(history.stdout)
else console.error(history.stderr)
```

Users approve actions individually. A `required: true` action must be granted to open the plug-in. The host and a separate sandboxed process both check arguments. They reject shell expressions, arbitrary paths, undeclared parameters and script interpreters. Unsupported actions are disabled with a risk explanation. No separate workspace grant is needed. The action process has no network entitlement.

A placeholder occupies a whole argument. Variable parameters are integers with explicit inclusive bounds between 1 and 10,000. The supported operations follow.

| Program | Allowed arguments |
| --- | --- |
| `wc` | `-c`、`-l`、`-w`、`-m` |
| `sort` / `uniq` | Separate options. `sort` takes `-f -r -n -u`, `uniq` takes `-c -i -u -d` |
| `head` / `tail` | Optional `-n` and line count |
| `base64` | Encode, or decode with `-D`. Output is read as UTF-8 |
| `uname` / `sw_vers` | `uname` accepts `-m -r -s`, `sw_vers` accepts `-productVersion` or `-buildVersion` |
| `git status` | `--short`、`--porcelain`、`--branch`、`-s`、`-b` |
| `git log` | Optional `--oneline`, then optional `-n` and count. Default 100 entries |
| `git diff` | `--stat`、`--name-only`、`--cached`、`--shortstat` |

Git runs at the project root and requires developer tools and a local `.git` directory. Repositories with unsupported features such as external filters or configuration includes are rejected. Other tools run in isolation with input via `stdin`. The default `workingDirectory` is `workspace` for Git and `isolated` otherwise.

### 5.3 Limits and cancellation

Each plug-in can run four HTTP requests and two commands concurrently. Both command forms share the two slots. Each call times out after 30 seconds. HTTP request and response bodies are each limited to 10 MiB. Command input is limited to 1 MiB and combined stdout and stderr to 10 MiB. Both APIs accept an `AbortController` signal. Hiding or closing the page, disabling the plug-in or revoking access cancels related requests. Change grants in Configure. Updating a ZIP with permissions requires approval again.

Common errors include `PERMISSION_DENIED`, `INVALID_PARAMETER`, `NO_PROJECT`, `UNSUPPORTED_REPOSITORY`, `TOOL_UNAVAILABLE`, `CLI_CHANGED`, `NETWORK_ERROR`, `BUSY`, `RESPONSE_TOO_LARGE`, `CANCELLED` and `TIMEOUT`. Initialize the page before fetching data asynchronously.

## 6. Document editors

Set `kind` to `editor`. Declare up to 16 lowercase extensions without a leading dot. The longest suffix wins for ordinary formats. ZIPs cannot claim registered formats or reserved suffixes including txt, json, md, html, xml, drawio and drawio.xml. Files ending in .drawio or .drawio.xml always go to the bundled diagram editor, even when another compound suffix is longer.

```json
{
  "document": {
    "extensions": ["example", "example.json"],
    "defaultExtension": "example",
    "encoding": "utf-8"
  }
}
```

Add `<textarea id="content"></textarea>` to the page and load a local script.

```js
const field = document.getElementById('content')
field.addEventListener('input', () => LT.changed())
LT.register({
  open({ mode, text }) { field.value = mode === 'new' ? '' : text },
  snapshot({ reason }) { return field.value },
  saved({ revision }) { field.dataset.savedRevision = String(revision) },
  undo() { document.execCommand('undo') },
  redo() { document.execCommand('redo') }
})
```

- Starting with Build 21, a UTF-8 file containing NUL, DEL or other C0 controls (except tab, line feed, form feed and carriage return) opens in Hex mode even if its extension matches an editor plug-in. This requires no manifest, permission or SDK changes.
- Register once per page. Callbacks may return Promises. `mode` is `new`, `open` or `restore`. `text` contains the complete UTF-8 document. Tools receive `tool: true`.
- Call `LT.changed()` after edits, undo and redo. The host marks the tab dirty immediately and clears the mark when the snapshot matches the saved version. Tools have no document dirty state, saves or draft recovery.
- Return the complete string from `snapshot({reason})`. Ordinary documents and snapshots are limited to 16 MiB encoded as UTF-8. See section 7.1 for diagrams. Reasons include `open`, `checkpoint`, `hide` and `save`. Preserve IME state on checkpoints and commit edits on save. Throw to prevent writing inconsistent content.
- Optional callbacks include `undo`, `redo`, `copy`, `cut`, `paste`, `selectAll`, `findReplace`, `saved({revision})` and `dispose()`. Disposal delivery is best effort. Use snapshots for persistence.

### 6.1 Automatic snapshots and recovery

The SDK coalesces edits on the active tab for about one second after `LT.changed()` before requesting a `checkpoint`. The host caches snapshots in memory and batches session writes roughly every two seconds. Idle tabs have no periodic snapshots. Unchanged sessions skip disk writes.

Tab switches may request `hide`. Changing split focus also collects pending edits from the old tab. Background tabs have no one-second timer. A background `LT.changed()` marks the tab dirty and schedules a catch-up on return. Save, close, eviction or quit can request an immediate snapshot. The host may checkpoint before reloading an external change.

Plaintext drafts live in `entries[].draft` in `~/.lightning-text/session.json`. `pluginID` identifies the plug-in and `text` holds all content. On restart, `open({mode: "restore", text})` restores drafts, including unsaved new documents. Missing editors fall back to editable text. Web cursor position, zoom and undo history are not automatically restored. A crash or power loss can lose edits since the last disk write.

### 6.2 Save sequence

On ⌘S the host normally requests `snapshot({reason: "save"})`, resolves the destination, checks conflicts and writes the file. The SDK retries once if `LT.changed()` occurs during capture. Continued changes, failure, size overflow or timeout stop the save and retain unsaved edits. The host waits about three seconds at most.

`save` requests complete content. Save As, close confirmation or session recovery at quit can request it even if the user later cancels. Keep snapshot generation free of file writes and remote commits. Hidden or evicted editors may use cached snapshots.

The SDK calls optional `saved({revision})` after a successful disk write if the editor is still running at the same revision. Cancellation, failure and session-only writes skip it. Ordinary plug-ins use host menus and shortcuts without separate failure or cancellation callbacks. Sections 7 and 7.1 cover save requests from Mind Map and draw.io.

## 7. Distribution and compatibility

Official manifests live in `plugins/<name>/manifest.json`. The build packages their assets and index. Settings → Plug-ins lets users follow the default, enable or disable each built-in independently of pinning. Enabled web views load on demand.

The bundled `plugins/mind_map` uses Mind Elixir 6.0.3 (MIT). It supports `.mindmap` and `.mindmap.json` with configurable root topic and starting zoom. Double-click to edit, Tab to add a child, Return to add a sibling and ⌘S to save. Limits are 10,000 nodes and depth 128. Embedded HTML, external links and images are unsupported.

In Build 22, bundled Mind Map 1.7.0 defaults to **Left to right** for new maps. Existing maps and restored drafts retain their layout. Older files without a direction still use **Balanced**.

Press ⌘S on the canvas or while editing a topic to call `LT.requestSave()`. The host prompts for a destination on first save. Only the active, ready built-in Mind Map and draw.io editors may call this method. Other calls throw `PERMISSION_DENIED` synchronously. The host rechecks the source and active tab and ignores requests from hidden pages or during a pending snapshot. The call takes no path or content. Use `saved({revision})` to confirm the write. The API version, manifest permissions and document format are unchanged.

Since version 1.4.0, built-in Mind Map (API v2) has offered PNG, SVG, single-page PDF, Markdown outlines and **Copy as image**. Create a map, press Tab to add a topic, then choose **Export → PNG image** to preview the dimensions and choose a destination in the system panel. Exports include collapsed branches and preserve the document and its undo history.

Only the built-in map receives `exportMap(format, content)` in `open`. The host requires the active map tab. Pass text for `md` and `svg`, SVG for native `pdf` rendering, or Base64 PNG for `png` and `copy`. The content limit is 32 MiB. The promise resolves to true on success or false on cancellation. Rejections include `PERMISSION_DENIED`, `INVALID_REQUEST`, `REQUEST_TOO_LARGE`, `DOCUMENT_CONFLICT` (open file), `INVALID_CONTENT` (decoding or rendering), `WRITE_FAILED` and `COPY_FAILED`. The plug-in cannot supply a destination path. The manifest retains `permissions: []`. Third-party SDK permissions and the version 1 document format are unchanged.

User packages live under `~/.lightning-text/plugins/<id>/<version>/` with metadata, grants and settings in `registry.json`. Close related tabs before updating or uninstalling. Uninstall preserves documents and local logs. ZIPs cannot override built-in IDs.

Right-click a tab bar icon to disable it or view its configuration. Re-enable from Settings → Plug-ins. Hold for three seconds until highlighted, drag and release to save the order. Release outside the icon area to cancel. The order survives restarts. Find unpinned or overflow tools in **…**.

ZIPs allow 2,048 entries, 32 MiB compressed and 32 MiB expanded, 16 MiB per file and 32 KiB for the manifest. Store and Deflate are supported. Use relative paths without parent traversal or symlinks. Bundle HTML, JS, CSS, fonts and images. Keep scripts in separate local files. The WebView blocks external and inline scripts and arbitrary local file access. Approved programs have independent capabilities as described in section 5.

### 7.1 Built-in diagram editor

`plugins/draw_io` is an enabled API v2 `editor` with ID `org.lightningtext.drawio` and empty `permissions`. The host handles document I/O, conflict checks and recovery. Drawing needs no directory, network or command access and no initial download.

- Open Configure from Settings → Plug-ins or the icon menu. The `pageName` string sets the first page name for new diagrams. Empty uses the interface language default. Existing names stay intact.
- UTF-8 `.drawio` and `.drawio.xml` are supported. The default is `.drawio`. Compressed pages and multiple pages can be read. Unedited XML stays intact. Edits produce expanded XML. Ordinary XML, invalid diagrams and diagrams opened while disabled appear as source.
- Unpin to hide the shortcut while retaining associations. Disable to stop visual creation and opening until re-enabled. Legacy hidden buttons migrate to unpinned icons with order preserved. Old `draft.diagram` and new `pluginID` plus `text` drafts both recover as editable XML if the plug-in is missing.
- The adapter uses `LT.register`. Canvas `autosave` caches XML and calls `LT.changed()` only for changes. Automatic checkpoints use this cache. Saving, hiding, quitting and external reloads commit pending node text. If the host already holds that revision, it can skip XML transfer.
- Create a diagram, drop in a rectangle and double-click to label it. Click the eye to present unsaved content read-only on the same canvas. Zoom, fit and switch pages. Esc, the close button or the eye returns to editing. Presenting neither saves nor opens a split.

Only this editor in the signed bundle gets the following exceptions. ZIPs cannot request them or gain them by reusing an ID.

- `editor.html` can embed a fixed local `index.html` canvas. The host expands bundled DEFLATE resources on demand and injects the SDK only into the top page. Ordinary plug-ins cannot use iframes.
- Expanded diagrams can exceed 16 MiB under the legacy diagram size policy, subject to available memory and save timeouts. ZIP, ordinary document and `LT.fs` limits stay unchanged.
- `invokeAction(name)` forwards host editing actions. The toolbar calls `LT.requestSave()` to start normal saving without supplying a path or content. The call does not confirm success. Ordinary plug-ins, unready or inactive pages synchronously throw `PERMISSION_DENIED`. The host checks origin and active tab, ignoring hidden pages and requests during snapshot submission.
- Only the active, ready diagram editor receives `togglePresentation`. The SDK invokes `togglePresentation(report)` on the adapter, which calls `report(true)` on opening the canvas and `report(false)` on closing. An internal `presentation` event carries the `visible` Boolean to the host. A timeout resets the button for a retry. Requests from other plug-ins are ignored. No public fields, permissions, SDK methods or error codes change for v1 or v2.

### 7.2 Built-in Postman HTTP tool

`org.lightningtext.postman` uses v2 with `kind: "tool"`, `entry: "index.html"`, `defaultEnabled: true`, `defaultPinned: false` and `permissions: ["network"]`. It declares no document, command or file access. Open **… → Postman** or Settings → Plug-ins → Postman → Open. Opening again in the same window selects its existing tab.

1. Click the settings button next to the environment picker. Create Demo with `baseUrl` set to `https://postman-echo.com`, then save and use it.
2. Choose GET and enter `{{baseUrl}}/get?name=LightningText`. Add tests for status 200 and `$.args.name` equal to `LightningText`. This uses a public endpoint. Omit secrets.
3. Click Send or press ⌘Return. On first send, check HTTP/HTTPS in the native grant panel and save. This grant covers all HTTP/HTTPS addresses and can be revoked in Configure. Requests use `LT.http.request` (section 4) with section 5.3 limits.
4. Name a request and select a collection when saving. Reopening uses the saved environment if none is selected. Switch environments to reuse parameters, body and tests.

Explicitly saved collections and environments live in `~/.lightning-text/plugins/.postman.json` (4 MiB, mode 0600). This plaintext file can be read by same-account software and backups. Authentication values and private variables stay in the tab unless Remember is checked. Uncheck and save to remove them from disk. Keep secrets out of ordinary variables, URLs, bodies and custom fields. Reference private variables with `{{token}}`. Exports omit environments, authentication keys and scripts. Review addresses, parameters and bodies before sharing.

Only this tool receives internal `workspace` methods in `open`. They load and save one fixed file, open network approval and write to the clipboard. They cannot read the clipboard or arbitrary paths. The host checks identity, page and active tab. Cancellation returns false. Cross-plug-in access yields `PERMISSION_DENIED`, conflicting updates `CONFLICT`, oversized data `REQUEST_TOO_LARGE` and corrupt storage or I/O errors `STORAGE_ERROR`. On hide, `session()` keeps an in-memory tab draft for WebKit recreation. Closing discards it. Public v1 and v2 behavior stays compatible.

### 7.3 Built-in Time and Encoding tool

`org.lightningtext.converter` uses v2 with `kind: "tool"`, `entry: "index.html"`, `defaultEnabled: true`, `defaultPinned: false` and `permissions: []`. It has no document type, configuration file, command, network or file grant. Open it from the tab bar overflow. Each window reuses one tab.

- In Timestamp, `1700000000123` gives `2023-11-14T22:13:20.123Z`. Auto mode interprets integers with 11 or more digits as milliseconds. You can specify seconds, milliseconds or dates manually.
- The default zone is Shanghai (`Asia/Shanghai`). Dates without zones use the selection. Unix timestamps, UTC dates and dates with `Z` or an offset retain their instant. Missing daylight-saving times raise an error. Ambiguous times use the earlier occurrence. Closing forgets the zone.
- Type `hello` on the left in Base64 to get `aGVsbG8=` on the right, or paste on the right to decode. URL supports component and form modes. Hex accepts continuous or space-separated digits. Source text is limited to 1 MiB UTF-8 and encoded input to 4,194,304 UTF-16 units.
- The first page is Timestamp. Selecting Base64 persists across tab switches, reopening and restarts. Only the last mode is saved locally. Inputs and outputs never enter preferences, history, logs or session drafts. Closing or eviction clears them. Only the explicit copy button writes to the clipboard.

The host passes the following private options only to this tool’s `open(options)`. The public SDK, manifest, grants and other plug-ins are unchanged.

- `selectedMode` defaults to `time` if missing or invalid. `rememberMode(mode)` accepts `time`, `base64`, `url` and `hex`. The host ignores invalid modes and other plug-ins’ events. There is no general preferences API.
- `copyResult(text)` resolves to a success Boolean and cannot read the clipboard. The host checks built-in identity and active page. Cross-plug-in or inactive requests yield `PERMISSION_DENIED`. Non-string or over-16-MiB input yields `REQUEST_TOO_LARGE`.

### 7.4 Built-in Git History

Right-click a saved file or folder in a trusted Git repository and choose **Show Git History**. Folder history lists commits and changes under the selected path. Double-click a local file for its own history. LightningText loads a native panel from its own app bundle on demand. Git History is always enabled and has no tab bar icon or toggle in Settings. The history panel uses the system Git to read history and commit one saved file locally after confirmation. The Git sidebar can select a repository, stage or unstage individual files or groups and commit all staged changes after confirmation. Git may run configured repository hooks.

This native integration adds no manifest fields, SDK calls, permissions or error codes. ZIP plug-ins cannot use its private host interface or run Git through the SDK.

### 7.5 Built-in 超级小Q

`org.lightningtext.superq` is an offline API v2 tool with `kind: "tool"`, `entry: "index.html"`, `defaultEnabled: false`, `defaultPinned: false` and `permissions: []`. Enable it under **Settings → Plug-ins** and open it from **…** on the tab bar. Restoring the default hides it again. The compressed scripts and WebGL scene load only when the tool opens.

Only this bundled tool receives `progress` and `saveProgress({open, done, hi, muted, shards, language, records})` in `open`. Course indices range from 0 to 31. The host merges completed indices (`done`), keeps the highest unlock (`open`) and score (`hi`, a nonnegative signed 32-bit integer), and stores the mute flag (`muted`) locally. The SDK calls this tool’s `suspend()` when its tab hides. The host ignores invalid progress and events from other plug-ins. Public manifest fields, permissions, error codes and ZIP plug-in APIs remain unchanged.

The optional `shards` array holds 32 integers from 0 to 7. The three low bits track stars in each course. The host combines them with a bitwise OR. The optional `language` is `zh` (default) or `en`. Send it on an explicit language change. The optional `records` array has 32 objects such as `{cs: 2400, score: 12000}`. The time is measured in hundredths of a second from 1 to 99,999,999 and the score is a nonnegative signed 32-bit integer. Use `{cs: 0, score: 0}` for an unplayed course. Each course keeps its shortest positive time and highest score independently. Omitting optional fields preserves earlier values, including when loading older saves. Invalid values reject the update. The standalone HTML uses browser storage independently. Checkpoints apply only to the active run.

## 8. Debug logging

Visible v2 tool and editor pages can ask the host to write local logs via `LT.log` without extra permissions or manifest changes. Check for `LT.log` on older hosts.

```js
async function reportLoad(nodeCount, elapsedMs) {
  if (!LT.log) return
  const saved = await LT.log.debug('Read complete', { nodeCount, elapsedMs })
  if (!saved) return
  if (elapsedMs > 1000) await LT.log.warn('Slow read', { elapsedMs })
}
```

| Call | Use |
| --- | --- |
| `LT.log.debug(message, context?)` | Diagnostics, counts and durations |
| `LT.log.info(message, context?)` | Initialization or completion |
| `LT.log.warn(message, context?)` | Handled errors or fallback |
| `LT.log.error(message, context?)` | Failure details or codes |

- Pass a nonempty string `message` and optional JSON-compatible `context`. Include only essential fields. All four methods return `Promise<boolean>`. Success resolves true. Invalid input, an unavailable page, exceeded limits or a failed write resolve false. Avoid tying document saves to logging or repeatedly retrying.
- The host uses the calling page’s ID and version. Tabs share `~/.lightning-text/logs/plugins/<id>/plugin.log` within a plug-in. The directory is created on first write. No path arguments or log reads are supported.
- Right-click an icon and choose View Configuration → Show Logs to reveal the file in Finder, or open Configure in Settings → Plug-ins. Each UTF-8 JSON Lines record contains UTC time, level, version, message and optional context. Embedded newlines are escaped.
- Each record including metadata and newline is limited to 16 KiB. Each plug-in can submit up to 100 per second. The host handles up to 128 outstanding records globally. Background serial writes use no HTTP or command slots.
- Before an append would exceed 1 MiB, `plugin.1.log` moves to `plugin.2.log` and the current file to `plugin.1.log`. A fresh `plugin.log` starts. Each plug-in retains at most three files totaling about 3 MiB. You may remove old logs manually.

Sample record

```json
{"time":"2026-01-01T12:00:00.000Z","level":"debug","version":"1.0.0","message":"Read complete","context":{"nodeCount":12,"elapsedMs":45}}
```

**Privacy.** The host records only explicit log calls. It does not capture the web console, documents, settings, requests or command output automatically. Local logs are plaintext without automatic redaction. Remove tokens, passwords, user content, full paths and service responses before logging.

## 9. Read-only file access with `LT.fs`

Tools and editors on v2 can request the permission below. It starts unchecked and older hosts cannot recognize it. Existing plug-ins that only use documents passed to `open` need no extra permission.

```json
{
  "permissions": ["filesystem.read"]
}
```

Check Read Project Files during installation or in Settings → Plug-ins → View Configuration. The plug-in can list, read and watch the current project, including unopened files. Opening one file can make its containing folder the root. Reads return disk content, excluding unsaved edits in other tabs. Grants follow the plug-in to new projects. ZIP upgrades require fresh approval.

`LT.fs` cannot write, delete, rename or run programs. HTTP and commands have separate grants. **Approving both file reads and network access lets a plug-in transmit local data to external servers.** Trusted programs also have independent access (section 5).

### 9.1 Directories and paths

The default root corresponds to `LT.environment.project`. Use relative paths such as `data/report.json` or `.` for the root. Absolute paths, empty paths or components, embedded `.`, `..` and NUL are rejected. The host does not expand wildcards, environment variables or `~`. Access cannot traverse symlinks. Enumeration skips symlinks and special files.

To read outside the project, call `pickDirectory()` after a user click. The host shows the plug-in name, ID and native folder chooser. Pass the entire read-only `{id, name}` result as `options.root` to other methods. A plug-in cannot authorize an absolute path itself. The chooser also works without a project.

```js
async function chooseFolder() {
  const root = await LT.fs.pickDirectory()
  const files = await LT.fs.list('.', { root, extensions: ['json'] })
  const first = files[0]
  if (first) return LT.fs.readJSON(first.path, { root })
}
```

Each page can hold eight temporary directories. Closing or evicting the page, changing projects, disabling the plug-in or revoking access invalidates roots, cursors and subscriptions. Do not persist IDs for reuse on other pages. Read the new project from `projectChanged` and subscribe again.

### 9.2 Reading and pagination

Call these Promise-returning methods from a visible page. All except `unwatch` accept `{signal: controller.signal}` as the final options argument for cancellation via `AbortController`. Up to four background file requests per plug-in run independently of HTTP and command slots. Requests time out after 30 seconds, or five minutes for the folder chooser.

| Method | Parameters and result |
|---|---|
| `LT.fs.pickDirectory(options?)` | Opens the chooser in the active tab and returns a temporary directory object |
| `LT.fs.list(path?, options?)` | Page of entries, defaulting to root. The array’s `nextCursor` is `null` at the end |
| `LT.fs.stat(path?, options?)` | Metadata for one file or directory, defaulting to root |
| `LT.fs.readText(path, options?)` | UTF-8 string preserving original line endings |
| `LT.fs.readJSON(path, options?)` | UTF-8 text with initial BOM skipped, parsed using `JSON.parse` |
| `LT.fs.readBytes(path, options?)` | `Uint8Array` for binary data or arbitrary chunks |
| `LT.fs.watch(path, callback, options?)` | Watches an existing file or directory and returns a page-local subscription ID |
| `LT.fs.unwatch(id)` | Ends a subscription. Returns true on success, false for unknown or cancelled IDs |

Entries from `stat` and `list` contain `{name, path, type, size, modifiedAt}`. Reuse the root-relative path in reads. Type is `file` or `directory`. Size is in bytes and excludes summed child sizes. Modification time is in Unix milliseconds.

- `list` defaults to one level without dotfiles. Use `recursive: true` for up to 32 levels and `includeHidden: true` for dotfiles. A nonempty `extensions` filter returns only matching files. Supply up to 64 case-insensitive extensions without leading dots, each at most 64 UTF-8 bytes. Order depends on the filesystem. Files may change during scanning.
- `limit` defaults to 500 and accepts 1–1,000. Each request examines at most 4,096 entries, so filtered pages can be empty. Check `nextCursor`. Continue with the same path and `root` plus `cursor`. Cursors preserve the original filters, work once and expire after 30 seconds idle. Each page can keep four unfinished scans.
- All three reads accept byte `offset` and `length`, defaulting to zero through EOF. Each read is capped at 8 MiB. Reads beyond EOF return available bytes only. Use `readBytes` and a streaming `TextDecoder` when chunks may split UTF-8 characters. Each JSON slice must be complete.

```js
const header = await LT.fs.readBytes('data/sample.bin', { offset: 0, length: 64 })
const details = await LT.fs.stat('data/sample.bin')
```

### 9.3 Aggregate multiple JSON files

Add file permission to the section 1 manifest. Insert `<button id="refresh">Refresh</button><div id="chart"></div>` before the script in HTML and replace `app.js` with the following example. Open a project containing `data` with JSON files like `{"value":42}`. Reads happen on open or refresh only.

```js
const chart = document.querySelector('#chart')
async function renderFiles() {
  chart.replaceChildren()
  let cursor
  do {
    const files = await LT.fs.list('data', {
      recursive: true, extensions: ['json'], limit: 100, cursor
    })
    for (const file of files) {
      const data = await LT.fs.readJSON(file.path)
      const row = document.createElement('div')
      const bar = document.createElement('meter')
      bar.max = 100
      bar.value = Number(data.value) || 0
      row.append(bar, ' ' + file.path + ' · ' + bar.value)
      chart.append(row)
    }
    cursor = files.nextCursor
  } while (cursor)
}
function refresh() {
  renderFiles().catch(error => { chart.textContent = error.message })
}
LT.register({
  open() {
    document.querySelector('#refresh').onclick = refresh
    refresh()
  }
})
```

### 9.4 File notifications

Each page can watch eight paths. Directories default to recursive. Set `recursive: false` for the directory and direct children only. The host coalesces macOS FSEvents without polling. Single-file watches detect atomic replacement. Inactive tabs pause watches and receive a `rescan` on return. Reread relevant data then. Changing project invalidates subscriptions.

```js
async function watchData(refresh) {
  let timer
  const id = await LT.fs.watch('data', event => {
    if (event.type === 'rescan' || event.path.toLowerCase().endsWith('.json')) {
      clearTimeout(timer)
      timer = setTimeout(refresh, 150)
    }
  })
  return () => {
    clearTimeout(timer)
    return LT.fs.unwatch(id)
  }
}
```

Events contain `{type, path}` with type `created`, `modified`, `removed` or `rescan` and a root-relative path. Reread data instead of reconstructing history from event order. Renames and atomic replacement may appear as modification or removal plus creation. Lost events or batches over 256 paths trigger `rescan`. End existing watches with `unwatch`.

### 9.5 Errors

Inspect `error.message` for these common failures.

| Error | Meaning |
|---|---|
| `PERMISSION_DENIED` | Missing grant, expired root, unavailable page or refused access |
| `NO_PROJECT` | No project or chosen folder |
| `INVALID_PARAMETER`, `INVALID_CURSOR` | Invalid path, parameter or cursor |
| `NOT_FOUND`, `NOT_FILE`, `NOT_DIRECTORY` | Missing path or wrong type |
| `FILE_TOO_LARGE`, `TOO_DEEP` | Default remaining read exceeds the cap or traversal is too deep |
| `INVALID_UTF8`, `INVALID_JSON` | Content cannot be decoded or parsed |
| `READ_FAILED`, `WATCH_FAILED` | Read or subscription setup failed |
| `BUSY` | Resource limit reached or chooser unavailable |
| `CANCELLED`, `TIMEOUT` | User cancelled, operation interrupted or request expired |

## 10. Text commands in API v4

Users trigger commands in the plain-text editor via menus or shortcuts. The optional Markdown Polish package adds and removes quotes, wraps inline code and generates a table of contents from headings. Source is in `plugins/examples/markdown_polish/`. The 1.0 DMG includes `markdown_polish.zip`. You can also build it from the repository root.

```sh
python3 src/mac/tools/pack_plugin.py plugins/examples/markdown_polish "$TMPDIR/markdown_polish.zip"
```

In Settings → Plug-ins → Install ZIP, check each command’s read scope and grant access to read and modify current text. Approval covers this entire plug-in version, including all listed whole-document commands. Missing grants or required settings, disabling or uninstalling remove menu and shortcut access. Change the version and grant again when updating.

Select two passages, right-click either and choose Markdown Polish → Add Quote. Both selections gain quote markers. You can also use Tools or ⌃⌘B. Undo both with ⌘Z. Select an old table of contents and choose Insert Table of Contents to replace it using document headings and the primary selection’s starting column. Configure depth in plug-in settings.

**Compatibility.** v3 menus, shortcuts and selection APIs remain available. For v4 features raise `apiVersion` to 4 and increment `version`. Older hosts reject v4. v3 commands cannot declare `contextMenu`. Web plug-ins retain their SDK.

### 10.1 Minimal example

Put the two files at the ZIP root. `manifest.json` lists commands the host can display. `commands.js` provides handlers with matching names. Adapt the source and destination in the section 10 packaging command.

```json
{
  "apiVersion": 4,
  "kind": "text",
  "id": "org.example.brackets",
  "name": { "en": "Brackets", "zh-Hans": "括号" },
  "version": "1.0.0",
  "entry": "commands.js",
  "permissions": ["text.edit"],
  "textCommands": [
    { "id": "wrap", "title": "Wrap in Brackets", "titleZh": "添加方括号",
      "scope": "selection", "shortcut": "cmd+ctrl+b", "contextMenu": true },
    { "id": "number", "title": "Number Document Lines", "titleZh": "全文添加行号",
      "scope": "document", "contextMenu": true }
  ]
}
```

```js
LT.register({
  wrap(view) {
    view.replaceSelections(text => "[" + text + "]");
  },
  number(view) {
    const lines = view.text.split("\n");
    const width = String(view.lineCount).length;
    view.setText(lines.map((line, i) => {
      if (!line && i === lines.length - 1) return "";
      return String(i + 1).padStart(width) + "  " + line;
    }).join("\n"));
  }
});
```

- `textCommands` declares 1–32 commands. Unique IDs start with an ASCII letter and contain up to 64 ASCII letters, digits, dots, underscores or hyphens. Avoid reserved `constructor`, `prototype` and `__proto__`. Supply `title` and optionally `titleZh`. Each needs 1–80 characters with non-whitespace content and no control characters.
- `scope` defaults to `selection`. Each read or edit must be contiguous within one selection. Empty selections permit insertion only at the caret. `document` grants the whole current buffer. Commands read their own section 3 settings. Omit `icon`, `document`, `actions`, `commands` and `defaultPinned: true`. The sole permission is `text.edit`.
- Optional v4 Boolean `contextMenu: true` exposes a command under the plug-in name in Tools and the plain-text context menu. False or omitted keeps Tools and optional shortcuts. Right-clicking inside any selection retains all selections and the primary index. Clicking outside moves the caret. Opening the menu reads no text, executes no plug-in and changes no grants. Previews, hex, rich text and web editors omit this entry.
- An optional `shortcut` combines lowercase `cmd`, at least one of `ctrl`, `shift`, `alt` and one lowercase ASCII letter, separated by `+`. Do not repeat modifiers. Existing app menu shortcuts take precedence. The first duplicate in plug-in menu order wins. Other commands stay accessible from menus. System shortcuts may take priority.
- The entry is a single UTF-8 `.js` file up to 256 KiB. Each invocation starts a fresh one-shot sandboxed JavaScriptCore process. Use `LT.register({ ... })` with synchronous handlers returning no value. There is no DOM, module loader, timer, network, file, clipboard, terminal, project path, other tab state or web SDK. Async functions are unsupported. Install only trusted packages.

### 10.2 Current text API

From Build 70, v3 and v4 commands can call `LT.openWebLink('https://example.org/guide')` once per invocation. It returns `undefined` synchronously. Keep the existing `text.edit` manifest and follow the URL rules in section 3.2. Check `typeof LT.openWebLink === 'function'` on older hosts. The host processes the request only after a successful command with a current editor context. An invalid address or an uncaught duplicate request error fails the command. Cancelling the browser handoff or failing to open the link leaves completed edits in place.

`view` snapshots the start of the command. Offsets are zero-based UTF-16 code units matching JavaScript `String.length`. Ranges include the start and exclude the end. The buffer uses LF. All edits use original coordinates. Reads exclude pending writes.

| Member | Behavior |
| --- | --- |
| `view.size`, `view.syntax`, `view.settings` | Document length, syntax name and settings including defaults |
| `view.selections` | Array of `start`, `end`, `anchor`, `head` and `text`. Backward selections have `anchor > head` |
| `view.primaryIndex`, `view.primary` | Primary selection index and entry |
| `view.text` | String for document commands and `null` for selection commands |
| `view.scope` (v4) | Effective `"selection"` or `"document"` scope |
| `view.lineCount`, `view.lineEnding`, `view.isUntitled` (v4) | Logical lines including a trailing empty line, save-time line ending (`"\n"`, `"\r\n"` or `"\r"`), and whether the document has no file path |
| `s.startPosition`, `s.endPosition` (v4) | Ordered `{line, column}` endpoints for selection `s`, inclusive start and exclusive end |
| `s.anchorPosition`, `s.headPosition`, `s.isEmpty` (v4) | Fixed and moving endpoints plus empty state. The anchor comes last in backward selections. Empty selections have matching positions and `s.text` equal to `""` |
| `view.substr(start, end)` | Read a string within scope |
| `view.replace(start, end, text)` | Replace a range with a string |
| `view.insert(at, text)`, `view.erase(start, end)` | Insert a string or remove a range |
| `view.replaceSelections((text, index) => string)` | Process every selection including empty carets. Return a string |
| `view.replaceSelection(index, text)` (v4) | Replace one selection by zero-based index. Use `view.primaryIndex` for the primary. Empty selections insert at the caret |
| `view.setText(text)` (v4) | Document scope only. Replace the entire buffer. Identical content skips the write. Use alone and save to disk explicitly |

**Coordinates.** Lines and columns start at one. Columns count UTF-16 units with each tab counting once. Wrapping adds no logical lines. Select `ab\n中` backwards in `😀ab\n中x`. The ordered offsets are `start = 2`, `end = 6`. Start is line 1 column 3 and end is line 2 column 2. Here `anchor = 6` and `head = 2`. Slice by offset and describe locations with line and column.

Document commands receive the full text and each selection’s text. Register this function with `scope: "document"` to wrap selected lines using indentation from the primary selection’s line while leaving surrounding content intact.

```js
function quoteBlock(view) {
  const s = view.primary;
  if (s.isEmpty || s.startPosition.column !== 1) return;
  const indent = view.text.slice(s.start).match(/^[ \t]*/)[0];
  const quoted = s.text.replace(/^(.+)$/gm, line =>
    indent + "> " + (line.startsWith(indent) ? line.slice(indent.length) : line));
  view.replaceSelection(view.primaryIndex, quoted);
}
```

Mutating snapshot properties has no effect. Edits must have distinct starts, avoid overlap and preserve UTF-16 surrogate pairs. The host validates the batch, normalizes newlines, adjusts selections and creates one undo step. Empty batches create none.

### 10.3 Limits and failures

- Maximum 1,024 selections and 1,024 edits. Combined selected length in selection mode or document length in document mode is capped at 2,097,152 UTF-16 units. The same cap applies to total inserted content. JSON messages are limited to 10 MiB each way. Small selections still work in large files.
- Calling `setText` from selection scope throws `Document scope required`. An invalid index throws `Invalid selection`. Uncaught exceptions cancel the batch. A changed entry script, missing registration, non-undefined return, malformed result, invalid range or conflicting edits reject all writes. Execution times out at about three seconds with separate host process termination protection. The status bar reports failures, timeouts and limits without executing plug-in output.
- A window runs one text command at a time. Composition, non-text views or missing editor focus prevent invocation. Users can keep editing. The host drops stale results after changes to document, revision, selections, focus, syntax or grants. Revocation, disabling, updating and uninstalling refresh menus immediately.

## 11. Built-in AI Hub and permissions

AI Hub ships inside the signed app as an API v2 tool. Its manifest uses `id: org.lightningtext.ai`, `kind: tool`, `entry: index.html`, `defaultEnabled: true`, `defaultPinned: true` and `permissions: []`. Installed ZIPs cannot acquire built-in privileges by copying an ID or manifest. The public API remains at v4. Existing plug-ins need no changes.

Only the main page of the enabled, bundled workspace receives `LT.ai`. Other plug-ins see `undefined` and the native host rejects forged requests with `PERMISSION_DENIED`. To verify, run `LT.log.info(String(typeof LT.ai))` in the example tool from section 1. See the [bundled manifest](https://github.com/liangliangpan/lightning-text/blob/main/plugins/aihub/manifest.json).

- `LT.ai.request(action, options)` returns a Promise. Read local data with `state`, `history` and `stats`. Manage turns with `create`, `send`, `cancel` and `approve`. The private `LT.ai.on(callback)` subscription covers messages, status, usage, approvals and visibility. It returns an unsubscribe function. The bridge accepts neither shell strings nor arbitrary SQL.
- Choose default, the project or a folder added through the native `pickDirectory` dialog. The side panel's `preview` operation reads up to 1 MiB of UTF-8 text under the session folder. It rejects symbolic links, paths outside the folder and network URLs. Markdown becomes DOM nodes. Raw HTML stays text. Users may attach a picked file, editor text or a Git diff, then inspect or edit the context before sending. Comparing a reply and opening a new tab both preserve the original document.
- AI Hub, Markdown previews and standalone Mermaid previews share the signed offline Mermaid 13 renderer. Place `graph LR; A-->B` in a `mermaid` fence or `<svg width="20" height="20"><circle cx="10" cy="10" r="8"/></svg>` in an `svg` fence. Raw embedded SVG and standalone SVG in XML, HTML or unlabelled fences also work. Completed message blocks render as images. Mermaid input is limited to 50,000 UTF-16 units and SVG to 1,048,576. Invalid or oversized input stays as source. The private renderer adds no public API or third-party permissions.
- In the built-in AI Hub, the action below a complete reply uses `LT.ai.request("insert", {text: "# Hello", preview: true})` to open an unsaved Markdown tab in preview mode. Esc returns to the source. From Build 71, a completed Mermaid block uses `LT.ai.request("insert", {text: "graph LR; A-->B", syntax: "Mermaid", preview: true})` to preview the raw diagram without fences. Other code blocks omit `preview` and open for editing. Text over 2 MiB returns `REQUEST_TOO_LARGE`. No extra permissions are required.
- Preview and directory checks apply to the workspace UI. External CLIs can use the network and files according to their own settings. Use trusted projects and review each approval. Codex uses app-server. DeepSeek Harness, DSH Desktop, Qoder and Antigravity use ACP. Each CLI manages its own authentication and quota.
- The unencrypted local database at `~/.lightning-text/aihub/workspace.sqlite3` stores history, session IDs, folders, groups, drafts for existing conversations and model choices. Deleting a local copy leaves native CLI history untouched. Messages and drafts are limited to 512 KiB each. Opening a chat requests the latest 60 entries by default. From Build 70, each click on **Load earlier messages** requests up to 200 entries from the local or remote host, excluding the oldest visible entry via `before`. The local 768 KiB text budget or remote server limits may yield fewer entries. Up to eight turns can run at once.
- Requests reject with errors such as `AI_DIRECTORY_REQUIRED`, `AI_PROVIDER_UNAVAILABLE`, `AI_BUSY`, `AI_PERMISSION_EXPIRED`, `AI_LIMIT` or `AI_STORAGE_ERROR`. Disabling the tool disconnects the current client. Pending requests may receive `SERVICE_CLOSED`.

### 11.1 Private AI Hub 1.2 actions

The bundled directory is `plugins/aihub`. Both the plug-in and its tab use AI Hub. The stable ID preserves enablement and pinning. When the new database is absent, the helper imports a consistent snapshot of the sibling `ai/workspace.sqlite3`, retaining the original for rollback. The following actions are private to this enabled, signed tool. Third-party permissions are unchanged.

- The `providers` arrays in `state` and `stats` list detected CLIs only. The `antigravity` provider looks for `agy` in Antigravity, Antigravity IDE and Gemini app bundles under `~/Applications` and `/Applications`, then falls back to absolute PATH entries and standard directories including `~/.local/bin` and `~/.gemini/bin`. It skips links to the old IDE launcher. Checking the executable path does not start the CLI. The provider starts [`agy acp`](https://antigravity.google/docs/cli/acp/) on demand. AI Hub never installs the CLI. After removal, existing chats remain readable, `history` may omit `provider`, and `create` returns `AI_PROVIDER_UNAVAILABLE`.
- Clicking **Sign in to Antigravity** calls `antigravityLogin`. A separate ACP client checks `authMethods` and calls `authenticate` with `oauth-personal` only when advertised. No chat text, project folder or memory is passed. Clients can read `providers[].signingIn` and receive `{type:"antigravityLogin",success:true|false}`. Overlapping sign-ins and active turns on this harness return `AI_BUSY`. Sign-in never resends a message. Existing CLI credentials are reused. Model, thinking level and mode follow session configuration. Third-party permissions and SDK behavior are unchanged.
- Clicking **Sign in to Qoder** calls `qoderLogin`. The local CLI opens the browser. Check `providers[].signingIn` and the final `{type:"qoderLogin",success:true|false}` event. Duplicate requests return `AI_BUSY`. A missing CLI returns `AI_PROVIDER_UNAVAILABLE`. Credentials remain with the CLI. Model access depends on the account.
- `memoryTree` returns `root`, `children` and `linked`. Pass a `key` such as `Agents.md` or `memory/writing.md` to `readMemory` for UTF-8 text or `openMemory` to edit. Only user-owned, single-link regular files are accepted. Symbolic links, traversal and remote addresses are rejected. Index and note size limits are 64 KiB each.
- Each request identifies AI Hub, the policy and absolute index and note paths. Codex receives developer instructions on start and resume. The bundled Qoder CLI receives appended system instructions. Standard ACP uses a context block before the user text. The index is read afresh as user data. Agents can read relevant notes with their existing permissions. Include a separate `@memory/writing.md` to send linked details, limited to 64 KiB total. Automatic context stays out of SQLite transcripts and exports. The CLI or provider may retain it. Memory grants no tool permissions.
- Only an explicit global memory request instructs the agent to edit AI Hub memory directly and then apply the same rule to the active harness’s user-wide memory. Append entries under 60 characters to the index. For 60 characters or more, create or update a Markdown note and add a relative link with usage guidance to the index. The agent should verify each destination and report unsupported or denied writes. Plug-in permissions are unchanged.
- If direct AI Hub edits are unavailable, the agent can propose a fenced Markdown block. Use `aihub-memory` for a short preference or `aihub-note` with a first line like `[Writing](memory/writing.md)` followed by Markdown to append. AI Hub links new topics in the index. Use a short lowercase slug with digits, hyphens or underscores, beginning with a letter or digit, up to 64 characters plus `.md`. Use `aihub-forget` to remove one exact, unique index line.
- `saveMemory` accepts `{kind,text}` where `kind` is `memory`, `note` or `forget`. Note proposals allow 16 KiB and other proposals allow 4 KiB. Native confirmation returns an empty object on cancellation or `{saved:true|false}` for a save or duplicate. Unsaved edits cause `MEMORY_CONFLICT`. Invalid proposals return `AI_INVALID_REQUEST`. Unsafe, oversized or malformed files return `AI_MEMORY_ERROR`.
- Opening, refreshing, saving and sending reconcile the index. Removing the last link moves the previously tracked note to the Trash only if its identity still matches. A missing index does not trigger mass deletion. To try it, edit the index with the pencil in **Memory**, save a relative link to a note, refresh the tree and click **@** on that note.
- The chat list shows a spinner while running or waiting for approval. A completed, unseen reply has a dot. The session field `unread` carries the last completed message sequence or zero. The UI calls `markRead` with `{id,through}` after displaying the result. Stale acknowledgements, pagination and exports cannot clear newer replies.

Each window keeps one AI Hub tab. LightningText processes using the same user profile share one helper over a local Unix domain socket. A file lock covers the helper lifetime. Requests return to their own connection and session events reach all clients. Closing a tab leaves active turns and approval requests intact. A new tab prefers the last active session in that window, then a pending approval or another live session. By default the helper and its managed CLIs exit when the last client disconnects, all tasks end and phone sharing stops. No public socket access or new third-party SDK permissions are granted.

### 11.2 Private collaboration actions in AI Hub 1.4

Only the signed, bundled `org.lightningtext.ai` page receives these actions. The API 2 manifest retains `permissions: []` and `defaultEnabled: true`. Third-party plug-ins cannot use `LT.ai` or the service connection. New chats start with collaboration off. Existing chats retain their teams. SQLite adds role definitions, limits, task snapshots and parent links in place. The chat list excludes children.

- `LT.ai.request` accepts `agentList`, `agentSave`, `agentDelete` and `agentLimits`. Roles store an optional `id`, unique `name`, `description`, `prompt`, `provider`, `model`, `effort`, `access` (`read-only`, `workspace-write` or `full-access`) and `enabled`. New local roles default to `full-access`. Omitting access when editing preserves the saved permission. Prompt, model and effort can be empty strings. Build 46 defaults to `{parallel:6,global:8,perTurn:16,timeout:900}`. `agentLimits` accepts positive integers up to 8, 12, 32 and 7200 seconds respectively. Saved limits are retained. Main turns have a separate pool of eight slots.
- Full Access children of one lead can edit disjoint files in the same workspace concurrently. Other writers sharing overlapping directories are serialized. Queued entries from `taskList` and the AI Hub CLI (`run --async`, `tasks`, `status`) may include `queueReason` with value `parallel` (per chat), `global`, `workspace` or `stopping`. Older clients can ignore it. Permissions and the manifest API are unchanged.
- `create` accepts optional `agents` IDs. Call `team` with `{id,agents}` to update a chat. Empty named and temporary lists stop new delegation. `agentRun` accepts `{id,agents,query}` after user confirmation and returns `ids`. `taskList` lists the latest 512 tasks for a parent ID. Use child IDs with `history`, `approve`, `cancel` or `promoteTask`. New events are `agents`, `task` and `taskFinished`. Existing message and permission events still apply. Unfinished tasks become interrupted after a service crash, with no automatic replay.
- Create a `Review` role, select a working folder, enter `/Review Check the changes`, confirm and inspect the result on the right. With collaboration enabled, a lead with shell access can call `aihub run Review 'Check the changes'`. Options include `--stdin`, `--async`, `--timeout` and `--json`. The optional `--cwd` must match the chat folder. Use `agents`, `tasks`, `status ID`, `wait ID`, `result ID` and `cancel ID` within the chat. No global PATH change or standalone terminal grant is made.
- The restricted client requires a live lead turn and its session grant. Codex supports dynamic tools on new threads and a private, on-demand stdio adapter for resumed threads. ACP sends delegation instructions in a context block. Roles receive their prompt, task, working directory and shared memory, potentially across paid providers. The read-only guard restricts direct project writes by child processes. It does not isolate external services. Denied delegation returns `AI_COLLAB_DENIED`, duplicate names return `AI_AGENT_EXISTS` and wait expiry returns `AI_TIMEOUT`. Queue and turn limits use `AI_LIMIT`.

### 11.3 Temporary agents and follow-ups

Build 28 enables and pins AI Hub by default. Diagram and Mind Map use `defaultEnabled: true` and `defaultPinned: false`. Saved overrides take precedence. AI Hub loads on demand. The public SDK, third-party permissions and public actions are unchanged.

- `create` and `team` accept `temporary` and `access` alongside `agents`. For example, with DSH installed use `{id,agents:[],temporary:[{provider:"dsh",model:"",effort:""}],access:"read-only"}`. Empty strings follow defaults. Explicit choices must be available. Select at most 64 combinations, one reasoning level per harness and model. Temporary entries stay outside the role registry. Access also supports `workspace-write`. From Build 45, omitted access defaults to `full-access` for a new draft or a Full Access parent and `read-only` for other parents. The CLI and native tool use the confirmed role or team permission. A resume requires the original grant. Only select `full-access` when all selected providers advertise `fullAccessMode`. It can permit writes outside the workspace and commands without confirmation.
- Calling `team` with an empty `id` saves only a picker preference for the draft. `agentList.recent` supplies the next confirmation. `taskList` includes `team` and `temporary`. Short IDs such as `t1` belong to one parent chat. Revocation blocks new work. Missing models or efforts return `AI_PROVIDER_UNAVAILABLE`.
- Run `aihub agents` in an authorized lead turn. After choosing DSH defaults, try `aihub run --harness dsh --title 'Review' --json 'Check the changes'`. Add `--model ID --effort LEVEL` for explicit selections or use `aihub run --temp t1 'Check the changes'`. Choose exactly one selector among role name, temporary ID, harness combination and resume ID. Callers cannot override access. Unauthorized selectors return `AI_COLLAB_DENIED`. Conflicts produce a usage error or `AI_INVALID_REQUEST`.
- Sync and async runs return a distinct `taskId` and a stable child `sessionId`. Recover IDs via `tasks` or `status ID`. Run `aihub run --resume-session-id SESSION_ID 'Apply those changes'` or use the alias `--resumeSessionId`. The native tool accepts `{op:"run",resumeSessionId:"SESSION_ID",query:"Apply those changes"}`. The same parent, workspace, role and access must still be authorized. Overlapping requests return `AI_BUSY`. Unsupported recovery returns `AI_RESUME_UNAVAILABLE`. Prior results remain separate. Only the most recent task can become an independent chat, ending delegation to that child.

### 11.4 AI Hub 1.5 recovery, mode and streaming

The private API retains the API 2 manifest, permissions and third-party restrictions. Recovery records the AI Hub tab and a local chat ID. An empty ID opens a new chat. Disabling the plug-in skips recovery. Restoring history never resends a prompt.

- For a main chat, `state` and `stats` expose `chatModes`. Full Access uses `mode: "full-access"`. An empty string requests the harness default. Child access still uses the separate selection described above.
- Codex uses `danger-full-access` and `never`. Qoder must advertise a matching ACP mode such as `yolo`. DSH uses a process-local `DSH_PERMISSION_MODE`. Antigravity uses `agy acp --dangerously-skip-permissions`. Launch-time permission changes require resuming the native session. AI Hub reports an error if it cannot resume or apply a requested mode. It leaves persistent CLI configuration unchanged.
- In a chat with a trusted folder, ask the agent to list files and summarize the result. Each `message` replaces the text for its sequence number. Alongside replies and tools, clients can receive `commentary`, `summary` and `plan` roles. Transient `activity` events carry a stage and an output byte count. `history` can include `activity` and `activeSeq` when reconnecting. AI Hub uses public summaries and excludes raw reasoning and command output from the transcript.

### 11.5 AI Hub 1.6 working folders, pins and branches

The API 2 manifest, SDK and permissions are unchanged. These private fields and operations are available only to the bundled AI Hub.

- Open a new chat. The first folder option is `default`. The private `state.defaultDirectory` field gives the absolute path of `~/Documents/aihub/`. Omitting `cwd` in `create` selects it. AI Hub creates the directory on first use. If access fails with `AI_DEFAULT_DIRECTORY`, choose another folder. Existing chats keep their `cwd`.
- Pin a chat. The same ID appears at the top and in its workspace or group. Collapsing the group leaves the pinned entry visible. Unpinning removes only the top entry. The built-in AI Hub can call `LT.ai.request('movePin',{_host:active,id,target,after:false})` to place a pin before another pin on the same host. Set `after:true` to place it after the target. Success returns `{}`. Sort only the pinned section by the optional zero-based `pinRank` in `state.sessions`, falling back to the existing order on older hosts. This Mac saves the order per host. Reordering preserves group membership, recent activity order and timestamps. Invalid parameters or matching IDs return `AI_INVALID_REQUEST`, missing pins return `AI_NOT_FOUND`, and host changes or disconnects return `AI_HOST_CHANGED` or `AI_HOST_OFFLINE`. Third-party permissions are unchanged.
- Ask two questions, then click **Branch chat from here** under the first completed answer. Only history through that reply appears. Click the source link to return. On success, `done.forkableSeq` identifies the final answer and history marks the message as `forkable`. Calling `fork` with `{id,seq,title}` returns `{id,resetAccess}`. Invalid boundaries return `AI_INVALID_REQUEST`. The new session records the source chat in `forkSource` and its own local boundary in `forkSeq`.
- The folder, group, harness, model and reasoning effort carry over. Earlier builds use the last saved chat settings. The source chat’s current Full Access setting carries over. Choose collaborators separately. Creating a branch sends no prompt. On first continuation, Codex prefers a verified native fork. If verification fails or another harness is selected, a new session receives earlier messages as quoted context. Quoted history exceeding 16 MiB produces `AI_BRANCH_TOO_LARGE`. Local history remains readable.
- Drag either divider and release to save `{pane,width}` via the private `paneWidth` action. Supported panes are `sidebar` and `preview`. Widths are integers from 0 through 65535. Zero restores the default and invalid values return `AI_INVALID_REQUEST`. The private `recall.paneWidths` field returns the sizes stored in local app preferences.
- Hover over a harness for CPU usage, resident memory and reported quota details. Bars show `quotas[].remaining`. Reset times use local time.
- Build 45 adds `LT.ai.request('stats',{refresh:true})` response field `rescanned:true` on the local host. Manual refresh invalidates installation and archive caches, returns detected providers and schedules model discovery. Older services may omit this field. Remote refresh uses the selected host's catalog. The manifest and permissions are unchanged.
- `dsh` checks the user and system Applications folders for DeepSeek Harness.app, then the global CLI. Resuming a chat uses the same lookup and never falls back to DSH Desktop. The separate `dsh-desktop` provider requires DSH Desktop.app with a wrapper or Electron and `@deepseek-ai/dsh/lib/bin.js`. It uses `~/Library/Application Support/dsh-desktop/harness/`. Both providers support DSH startup options, questions and compaction events, with independent defaults. Pass `{provider:"dsh-desktop",cwd:directory}` to `create` with a registered directory. Missing clients stay hidden and creation returns `AI_PROVIDER_UNAVAILABLE`.
- On a local document link click, the private `openDocument` action takes `{id,path,preferPanel}`. Markdown opens in a LightningText preview window. Option-click requests the side panel for Markdown inside the working directory. HTML opens in the default browser. Other files use `preview` inside the working directory or a native window outside it. External opens return only `{opened:true}`. Remote or invalid targets produce `PERMISSION_DENIED` or `READ_FAILED`. Launch failures produce `OPEN_FAILED`. Existing read, attachment and diff permissions are unchanged.
- As of Build 31, new main chats preselect `defaultChatMode`. Omitting `create.mode` selects `full-access`, which allows commands, networking and writes outside the working folder without individual approval. Pass an empty string for the harness default. Existing chats, branches and child tasks receive no automatic elevation. If Qoder lacks a compatible mode, sending stops with an explanation.
- Only the bundled hub receives the read-only `LT.ai.fonts` snapshot with `{editor,ui}`. A font size change emits `{type:"fonts",fonts}` via `LT.ai.on`. Try ⌘+, ⌘− or ⌘0 in the composer. The private `adjustFont` action accepts `step` values `larger`, `smaller` or `reset` in the active hub. Invalid values return `AI_INVALID_REQUEST`. Third-party permissions are unchanged.

### 11.6 AI Hub 1.7 model discovery and account status

These private actions are limited to the bundled AI Hub. The manifest, public SDK and third-party permissions are unchanged.

- Open AI Hub before sending a message. The panel shows cached choices and calls `LT.ai.request('stats',{refresh:true,automatic:true})`. A manual refresh omits `automatic`. Plain `stats` reads stay passive. Read `providers` again on a `state` event. While `discovering` is true an updated list is pending. Failed or empty probes leave cached choices intact. A CLI may report only `currentModel`.
- Codex uses `model/list`. Other installed CLIs may need [ACP session setup](https://agentclientprotocol.com/protocol/session-setup) in an empty temporary folder. This can leave an empty native session. AI Hub sends no prompt, memory, tool grant or login request and creates no chat in its database. DSH merges supported desktop models with its ACP catalog.
- Qoder and Antigravity may report `checkingLogin` and `signedIn`. The latter can be absent when status is unknown. Account details are never forwarded. Successful login refreshes the catalog. Authentication errors restore the sign-in action.
- Open AI Hub and select Antigravity. Successful authorization, ACP session creation, a completed chat or a successful usage query sets `signedIn` to true and hides the sign-in button. ACP `Authentication required` (`-32000`) restores it. A failed quota check alone does not clear the login state. After a restart the helper checks again during discovery without storing credentials or adding a polling loop.
- [Antigravity CLI 1.5.22+](https://antigravity.google/docs/cli/reference/) supports `agy usage --json`. Quota windows expose `label`, `remaining` as a percentage and an optional `reset` in Unix seconds. Unsupported CLIs, invalid results and missing fractions yield no quota bars. These details are never persisted.

### 11.7 AI Hub 1.8 steering

This is a private operation for the bundled AI Hub. The public SDK and plug-in permissions are unchanged.

- Ask a main chat for three options, then type “Keep only offline options” while the agent works and press Enter. Shift + Enter adds a line break. The square stop button preserves unsent drafts. Resolve pending approvals before sending.
- Call `LT.ai.request('send', {id, text, steer: true})` with optional `typed` for the text preceding attachments. Success confirms local acceptance and recording of the message. Events keep the same session ID and report delivery errors. An overlapping send without `steer` still returns `AI_BUSY`.
- Updates during setup join the initial request. Codex uses `turn/steer` with an expected turn ID. ACP clients use `_session/steering` when the agent advertises `_meta.steering.supported`. For standard ACP, AI Hub cancels the current reply and waits for confirmation before continuing in the same native session. This can interrupt tools. A send arriving after completion starts a normal turn.
- Steering preserves model, directory, permissions and collaboration scope. The limit is 512 KiB per message, with up to 8 pending additions totaling 2 MiB per chat. Exceeding a limit returns `AI_LIMIT`. Pending approvals and cancellation return `AI_BUSY`. Child tasks reject main-chat steering with `AI_COLLAB_DENIED`.

### 11.8 AI Hub 1.8 model picker and attachments

- The picker uses `state.providers` to show each harness icon, name and model. Search spans all available harnesses until a chat binds to one. The manifest, public SDK and permissions are unchanged.
- Click **+** and select files in the system panel. Only the bundled AI Hub can call `LT.ai.request('pickAttachments')`. Cancellation returns an empty object. Each entry in `files` includes `name`, `kind` and `text`. UTF-8 files up to 480 KiB use `text`. Larger text and other binary files use `path`. Decodable images use `image` with a local path, scaled preview `mimeType` and Base64 `data`. Images over 24 MiB or 64 megapixels use a path only.
- Both regular and steering `send` requests support optional `images: [{mimeType, data}]` in PNG or JPEG format. Codex receives data URLs. ACP receives image blocks only when it advertises `promptCapabilities.image`. Image paths travel in the text. History, exports, retries and restored drafts keep only text. The negotiated capability appears in `providers[].images`. Model support may vary.
- Select up to 8 files. A message can contain up to 512 KiB of text and 2 MiB of encoded images. Selection can return `ATTACHMENT_LIMIT` or `READ_FAILED`. Malformed images or oversized requests can return `AI_INVALID_REQUEST`, `AI_LIMIT` or `REQUEST_TOO_LARGE`.

### 11.9 AI Hub 1.9 questions and message times

These operations are private to bundled AI Hub. The public SDK, manifest fields and permissions are unchanged.

- In a chat or child task, a `permission` event or history entry with `permission.kind === 'question'` presents a card. For a Codex option labeled Green, use `LT.ai.request('answer',{id, requestId:permission.id, decision:'accept', values:[['Green','']]})`. Each Codex field carries the selected label and a note. An empty label with a note supplies a custom answer. Follow-up suggestions without an RPC ID use a regular message or steering in the same chat.
- For ACP and MCP forms, supply one string array per field in display order. Use an empty array for an omitted optional field. AI Hub validates types and converts booleans, numbers and arrays. Antigravity interaction choices use the original option ID. Use `cancel` to skip or `decline` to reject a form. Tool approvals still use `approve`. URL forms are unsupported. Pending requests expire on resolution, cancellation or service exit.
- With a running DeepSeek Harness or DSH Desktop task and shell access, an agent can run `aihub ask 'Which color?' Green Blue --json`. Omit choices for free text. This local command grants no delegation rights. Never use it for secrets or approvals. Plain-text chat remains available when the harness cannot run the command.
- Stale, repeated or mismatched requests return `AI_PERMISSION_EXPIRED`. Invalid fields return `AI_INVALID_REQUEST`. The 64 KiB response limit returns `AI_LIMIT`. Unavailable or unauthorized local input can return `AI_BUSY` or `AI_COLLAB_DENIED`.
- User messages carry `sentAt` in Unix seconds. A completed reply can include `done.timing` with `seq`, `sentAt` and `elapsed` in seconds. History and forks retain these optional values. A steering message continues the original timer. Legacy records omit missing values.

### 11.10 AI Hub 1.10 reasoning effort by Qoder model

This extension is private to the bundled AI Hub. The API 2 manifest, public SDK and permissions are unchanged.

- Choose Qoder **Ultimate** in the model picker. When `qoderModelFlag` is true, the page can request `LT.ai.request('stats',{qoderModel:'ultimate'})` on demand. The model must appear in Qoder’s current `models` list. An invalid model returns `AI_INVALID_REQUEST`. A true `deferred` means no new lookup was scheduled, for example when one is already running.
- On a `state` event, read `providers` again. The default model is `preferredModel`. Look up its ID in `modelEfforts`. An empty array means the model reported no levels. Discovery may leave an empty session in Qoder. It sends no chat content.
- Compatible Qoder CLIs use `--model` for the current session only. AI Hub resumes the same session when switching models and sets the chosen effort via ACP before sending. If Qoder reports a different level, AI Hub stops the send and suggests refreshing models.

### 11.11 AI Hub web links

Click `[Example](https://example.org/guide?q=1#intro)` in a reply or focus it and press Return. AI Hub uses the public API in section 3.2. The legacy `LT.ai.request('openWebLink',{url})` remains private to the bundled AI Hub for compatibility. Both `preview` and `openDocument` still accept only local files. Code, remote images and raw HTML stay inert.

### 11.12 AI Hub background service and idle sleep

Only the bundled AI Hub can use these private operations. The API 2 manifest, public SDK and third-party permissions are unchanged.

- In **AI Hub → Settings → Background service**, selecting **While running tasks or sharing with a phone** calls `LT.ai.request('serviceSettings',{sleepMode:'sharing'})`. Pass an empty object to read the settings. Modes are `off` (default), `tasks` (active tasks), `sharing` (tasks or phone sharing, including waiting for reconnection) and `always` (while the service runs). The boolean `acOnly` defaults to true. With that restriction the service allows automatic sleep on battery, UPS or unknown power.
- Send `{keepAlive:true}` separately to start the service with the editor and keep it running after the editor quits. This defaults to false. Sleep prevention never starts the service. With persistence off, the idle service exits after all clients disconnect, sharing stops and tasks finish.
- The result contains `{keepAlive,sleepMode,acOnly,sleepStatus}`. Change events also have `type:'serviceSettings'`. The status is `idle`, `active`, `battery` or `error`. Only `active` denotes an idle sleep assertion. The display can still turn off or lock. An invalid value or updating persistence and power settings in the same request returns `AI_INVALID_REQUEST`. Write failures can return `AI_STORAGE_ERROR`. The page disables power settings if an older helper omits `sleepMode`.
- The local **Background service → Paseo Server** panel calls `LT.ai.request('remoteStatus',{publicOnly:true})`. The response excludes the offer, code and password. `autoResume` indicates automatic startup with AI Hub or LightningText. `restoring` indicates a pending credential read. Refresh on `remote` events. Idle phones never time out the server.
- `remoteStatus` adds a `devices` array with one row per authenticated connection. The server supplies `authMethod` (`password`), `access` (`restricted` or `full-access`) and `connectedAt` (Unix seconds). Optional `name`, `platform`, `deviceModel`, `osName`, `osVersion`, `clientType`, `appKind`, `appVersion` and `browserName` are client-reported display text. Refresh public status on a `remote` event. Older helpers may return only `connections`. The list lives in memory and requires no additional permission.
- Confirm access in **Phone pairing** on first start. For a saved restricted pairing, pass `{scope:'allProjects',fullAccess:false,remember:true}` to `remoteStart`. The page selects Remember by default. Temporary pairings expire on helper exit. `remoteStop` disconnects phones, cancels restoration and disables automatic startup. It preserves credentials and the background preference.
- When stopped, a boolean `savedFullAccess` permits `remoteStart` with `{scope:'allProjects',resumeSaved:true,fullAccess:savedFullAccess,publicOnly:true}`. Mismatched permissions return `AI_INVALID_REQUEST`. Missing or damaged credentials return `AI_PAIRING_MISSING` or `AI_PAIRING_INVALID`. Concurrent changes may return `AI_BUSY`. Use **Phone pairing** if an older helper omits this field. Confirm `remoteForget` separately for the matching access level after stopping.

### 11.13 AI Hub 1.11 chat agents and Paseo hosts

These operations are private to the bundled AI Hub. The API 2 manifest and third-party permissions are unchanged. Restart the helper when upgrading from a version without Host support.

- Create a role in **Settings → Agents**. Click its plus button or choose **Agent** in the composer. `agentSave` accepts `profileMode`. Pass `leadAgent` and an optional `profileRevision` to `create`. Existing chats keep the original role instructions. History returns the role name in `profileName` and omits the instructions. Sharing with Full Access allows bidirectional sync of enabled Paseo Agent Profiles.
- `LT.ai.request('hostList',{})` returns `{active,hosts}`. Changes emit `{type:'hosts',active,hosts}`. Entries contain `id,name,status,connected,latencyMs` and an optional error code. Status is `connected`, `connecting`, `offline` or `auth`. Latency is null while disconnected. The permanent local ID is `local`.
- The AI Hub 1.13 quick menu uses the existing host list and `hostSwitch`. It offers Local and available connected hosts. The built-in page uses `remember` with `_host` and `id` to save the last selection on this Mac. The optional `lastChats` in `recall` maps host IDs to chat IDs. An empty string means no selection. The map contains no messages, drafts or credentials. Removing a host clears its entry. Only chats still listed on the target host are restored. Older versions without the map keep using page-local selections.
- Starting with Build 42, `providers[].defaultChatMode` on a remote host prefers an explicitly offered Full Access mode. Its `fullAccessMode` is the native ID, such as `full-access` or `bypassPermissions`. A new remote chat with no `create.mode` uses the explicit profile mode first, then Full Access if available. Explicit mode selections take precedence. Restricted hosts keep their defaults. Existing chats never gain permissions automatically.
- Count each unarchived top-level chat once per host. Check `asking`, pending approval or queueing, active work and finally `unread`, in that order. Only an answerable question sets `asking`. Approvals have their own indicator. Request `state` with `{query:"release",includeActivity:true}` to receive optional `taskSessions` summaries unfiltered by search, without question or message bodies. Fall back to `sessions` when absent.
- Session rows and the task menu show the icon for each chat’s `provider`. A truthy `teamed` or active child work selects the team icon. AI Hub peers send the optional string `"true"` in Paseo snapshot `labels["lightningtext.team"]` without including a roster. Other servers can omit it and clients will display the harness icon.
- Register a local Paseo server with `hostAdd` and `{name:'Demo',address:'ws://127.0.0.1:6767'}`. Supply `password` if required. Protected v2 pairing links, QR text, WSS and loopback WS are supported. Addresses and passwords are stored in a private, unencrypted file and omitted from lists and events. Save up to 16 remote entries. To replace credentials, pass the same fields and `id` to `hostEdit`. Use `{id,name}` with `hostRename` and `{id}` with `hostReconnect`, `hostDelete` or `hostSwitch`. Select a connected host. Switch away before removing it.
- Pass `_host:active` to `state`, `history`, `create`, `send`, `agentList` and related calls. Remote events carry the same field. Older requests without the field remain local. Use `addDirectory` with `{_host:active,path:'/srv/project'}` on a remote server and `pickDirectory` on Local. The remote server manages its own settings, history and memory. Local file actions are unavailable to remote sessions.
- Missing and incorrect passwords return `AI_HOST_PASSWORD_REQUIRED` and `AI_HOST_AUTH` respectively. An HTTP 401/403 before the password is sent returns `AI_HOST_UPGRADE_REJECTED`. Other connection errors include `AI_HOST_ADDRESS`, `AI_HOST_SECURITY` and `AI_HOST_PROTOCOL`. Invalid names return `AI_HOST_NAME`. Duplicate names or addresses return `AI_HOST_DUPLICATE`. Other errors include `AI_HOST_ACTIVE`, `AI_HOST_OFFLINE`, `AI_HOST_TIMEOUT`, `AI_HOST_CHANGED`, `AI_HOST_PROFILE_CHANGED`, `AI_HOST_UNSUPPORTED`, `AI_LIMIT` and `AI_STORAGE_ERROR`. Outgoing messages pause on disconnect and are never automatically replayed.

### 11.14 AI Hub schedules

- The bundled Schedules view calls `LT.ai.request('schedule',{_host:'local',op:'list'})` and receives `{schedules}`. Use the selected Host ID for a remote view. Section 11.13 describes access restrictions. API 2, the manifest and third-party permissions are unchanged.
- Valid operations are `list`, `inspect`, `logs`, `create`, `update`, `pause`, `resume` and `delete`. All except listing and creation take a `scheduleId`. Status is `active`, `paused` or `completed`. Inspection and updates return a `schedule` including `runs`. Logs return `{runs}`. Deletion returns `{scheduleId}`. Updates, pause, resume and deletion accept `expectedUpdatedAt`. AI Hub checks this timestamp during mutation. Older servers use an inspection before writing. Refresh on `{type:'schedules'}`.
- Creation requires a nonempty `prompt` and a target such as `{type:'agent',agentId:session.id}` or `{type:'new-agent',config:{provider:'codex',cwd:state.defaultDirectory,modeId:'read-only',archiveOnFinish:false}}`. Use a registered directory. The target kind and any existing chat ID remain fixed. Pass just the changed fields in `newAgentConfig` when updating new-chat settings.
- Set `cadence` to `{type:'every',everyMs:3600000}` or `{type:'cron',expression:'0 9 * * 1-5',timezone:'Asia/Shanghai'}`. The minimum interval is one minute. Cron defaults to UTC. Optional fields include `name`, `maxRuns` and an RFC 3339 `expiresAt`. The page sends `runOnCreate:false`. Local storage allows 100 tasks with the latest 20 runs each.
- A disconnected or unsupported host never redirects a job locally. A request may return `AI_SCHEDULE_CADENCE`, `AI_SCHEDULE_TIMEZONE`, `AI_SCHEDULE_TARGET`, `AI_SCHEDULE_EXPIRED`, `AI_SCHEDULE_CONFLICT`, `AI_SCHEDULE_NOT_FOUND` or `AI_BUSY`. A running local schedule can be paused. Wait for the current run to finish before editing or deleting. Phone access requires sharing with Full Access.

### 11.15 AI Hub 1.12 harness preferences and compaction

Only the built-in AI Hub can use these calls. Manifest API 2, third-party permissions and the SDK remain compatible. From Build 47, `hidden:true` hides a harness from the current host’s usage panel, chat model menu and model search. The host still returns all installed providers. Bound sessions retain their original provider and model. This example hides the first harness while keeping its preferences.

```js
const {active} = await LT.ai.request('hostList', {})
const state = await LT.ai.request('state', {_host:active})
const {items, revision} = state.harnessSettings
const first = state.providers[0]
if (first) {
  const old = items[first.id] ?? {model:'', byModel:{}}
  items[first.id] = {...old, hidden:true}
  await LT.ai.request('harnessSettings', {_host:active, revision, items})
}
```

- Click the Usage & quota heading or arrow to switch layouts. The built-in `LT.ai.request('usageCollapsed',{collapsed:true})` saves the local layout. The `recall` response includes `usageCollapsed`. The initial layout is expanded. Invalid input returns `AI_INVALID_REQUEST`. Compact rows show the lowest active remaining quota or a dash if unknown.
- Each harness ID maps to `{hidden,model,byModel}`. An empty model follows the harness. Each model ID in `byModel` can specify `effort`. Explicit local models may also specify `context` and `compact`. Codex takes a positive window size and automatic compaction threshold in tokens. For ACP use advertised select values or a boolean switch from `providers[].modelControls[model]`.
- Explicit local models also support optional startup settings. DSH lists compatible model IDs in `windowModels` for `windowTokens` (integer 1024 to 2147483647). It accepts a boolean `autoCompact` and an integer `compactPercent` from 17 to 99. Omit the threshold when disabled. For example, use `{"windowTokens":400000,"autoCompact":true,"compactPercent":77}`. A small window or high threshold can limit output and summary lengths.
- Qoder accepts `windowTokens` of 200000, 400000 or 1000000 where supported by the model and plan. Antigravity with agy 1.5.32 or later accepts a string `compactAt` such as `"80%"`, `"400000"`, `"800K"` or `"0.5M"`. Use a whole percentage from 1 to 100 or a positive whole token count.
- Prefer advertised ACP settings. Use only one of `windowTokens` and `context`, and one of `autoCompact` and `compact`. Only the matching model process receives these settings. Omit them to keep harness defaults. Remote hosts reject these fields and older helpers may return `AI_INVALID_REQUEST`. Permissions and manifests are unchanged.
- Saving replaces this host’s preferences on the Mac, returns the new `{items,revision}` and emits a `state` event. Preferences stay local. Reload on `AI_DEFAULTS_CHANGED`. Other errors include `AI_INVALID_REQUEST`, `AI_LIMIT`, `AI_HOST_CHANGED`, `AI_HOST_OFFLINE` and `AI_STORAGE_ERROR`. Older responses without preferences retain harness defaults.
- The editor sends model and effort explicitly when creating an ordinary chat. Local chats snapshot the chosen model’s context options. Watch `{type:'compaction',id,active}` and the optional `compacting` field in `history` when reattaching. Clear the indicator at turn end. Compaction summaries stay out of chat history.

### 11.16 AI Hub 1.16 transfers, tasks and diagnostics

These operations are private to the bundled AI Hub. Public SDK behavior, manifest fields, permissions and third-party compatibility are unchanged. Restart an older helper when updating to Build 48. Local `state.continuity:true` indicates transfer and recovery support. A missing flag can trigger `AI_RESTART_REQUIRED` in the UI. Remote transfers that could elevate a restricted source without a matching mode report `AI_MODE_UNAVAILABLE`.

- A local `fork` inherits the source chat's current Full Access setting. The compatibility field `resetAccess` is false. For another harness, include `provider`, `model`, `effort` and a reviewed `handoff` string up to 512 KiB. The folder and group stay the same. Only that excerpt carries over. The next request uses the destination model settings and normal memory. Unavailable, hidden and incompatible targets can return `AI_PROVIDER_UNAVAILABLE`, `AI_COLLAB_DENIED` and `AI_FULL_ACCESS_UNAVAILABLE`. ACP can still reject the requested mode during negotiation. Remote transfers use `create` with the native mode ID and a `draft` held in the local connection cache. Disconnecting may discard this draft.
- Local `history` with `{id,brief:true}` returns `{status,native,messages}` with bounded excerpts through the optional exclusive `before` boundary. After an interruption or failure, include `recovery:{through}` in `send` to resume only if the final sequence still matches. Include `recovery.context` to start a new thread with reviewed notes instead. Stale recoveries return `AI_RECOVERY_STALE`. Missing native resume support returns `AI_RESUME_UNAVAILABLE`. Recovery preserves drafts and requires an explicit send.
- Use `LT.ai.request('hostTasks',{id:'local'})` or an online ID from `hostList`. It returns `{sessions}` without message content or a host switch. Offline hosts return `AI_HOST_OFFLINE`. A local lead may include a blocked child's `childRequest` or `queuedOnly:true` when only queued child tasks remain. AI Hub peers may set `labels["lightningtext.status"]` to `queued` or `interrupted`. Refresh summaries for the host indicated by each `state` event. Use `hostSwitch` before opening remote history.
- Pass `onlyCurrentHost` to `taskScope` and `enabled` to `taskNotifications`. Both are booleans defaulting to false. Read them as `onlyCurrentHost` and `taskNotifications` via `recall`. Enabling alerts requests system permission and can return `AI_NOTIFICATIONS_DENIED`. A connected desktop process delivers alerts without message or file content.
- Local `LT.ai.request('stats',{_host:'local',diagnose:'codex',test:true})` checks the CLI connection, models and version. Omit `test` for available results. The response includes `path`, `bundled` and a `provider` with optional `version`, `probeStatus`, `checkedAt` and `quotaAt` in Unix seconds. Busy or signing-in harnesses return `AI_BUSY`. A missing CLI returns `AI_PROVIDER_UNAVAILABLE`. Remote checks refresh the host catalog via `stats`.

### 11.17 AI Hub 1.17 draft titles

The host handles section 3.1 requests with a per-window `compose` event and a single-use `pending` payload marked `newChat: true`. The built-in page uses `remember` and `recall` to preserve `draftTitle` and `draft` through page reloads in the same tab. An unsent new draft stays out of `lastChats`, the chat database and quit recovery files. The first manual send passes the title to `create`. Failed creation retains the draft. Third-party plug-ins cannot call these private operations directly.

Built-in `tool` messages can include numbered previews of arguments and text results from DeepSeek Harness and DSH Desktop. The UI groups them by call and renders bounded plain text. Older transcripts remain readable. The `aihub.compose` permission provides no read access to tool previews or conversations.

### 11.18 AI Hub 1.18 local token statistics

- A token statistics entry next to the usage heading opens a local-only page; it is hidden on remote hosts. The page offers Today, 7 days, 30 days and All ranges, optional harness filtering, per-conversation and per-model views, a per-harness breakdown dialog from the top metrics, and CSV export. It shows no estimated or billed cost. The API 2 manifest, third-party permissions and SDK are unchanged.
- CSV export uses the existing local `export` operation with an optional `filename` for the save panel default. A valid name has 1 to 80 characters and no path separators, colon or control characters; omitted or invalid names keep `Conversation.md`. The user still chooses the destination and can rename the file. Cancellation resolves to `{}`.
- The page calls `LT.ai.request('tokenUsage',{range:'7d'})` on demand. `range` is `today`, `7d`, `30d` or `all`, defaulting to `7d`. Optional `harness` is `codex`, `dsh` or `dsh-desktop`; omit it or pass an empty string for all harnesses. Invalid parameters and older helpers return `AI_INVALID_REQUEST`, and the page asks to refresh.
- The response contains `range`, `harness`, `bucket` (`hour`, `day` or `week`), `generatedAt`, `summary`, `previous`, `harnesses`, `buckets`, `harnessSeries`, `conversations`, `models` and `unsupported`. `summary`, `buckets`, `conversations` and `models` honor the current range and harness filter. `harnesses` and `harnessSeries` always return all three supported harnesses in `codex`, `dsh`, `dsh-desktop` order. `total` always equals `input + output`, and `cached` is a subset of `input`. `previous` compares the preceding period of equal length and is `null` for `all` or when no prior data exists.
- `summary` contains `input`, `cached`, `output`, `total`, `turns`, `sessions` and `calls`; each `harnesses` row also has `id` and `calls`. Each `buckets` row aggregates by local-time `key` with `input`, `cached`, `output`, `total` and `turns`. `today` has 24 hourly keys (`YYYY-MM-DD HH`); `7d` and `30d` have 7 or 30 daily keys (`YYYY-MM-DD`); `all` has weekly Monday keys from the earliest week through the current week, or an empty array when there are no records. `conversations` is sorted by `total` descending, capped at 200, and contains `id`, `harness`, `title`, `model`, `updated`, `turns`, `input`, `cached`, `output` and `total`. `models` is capped at 200 and contains `harness`, `model`, `turns`, `sessions`, `input`, `cached`, `output`, `total` and `updated`.
- Usage is collected only from Codex, DeepSeek Harness and DSH Desktop. `unsupported` is always `["qoder","antigravity"]`; the page labels them as unreported instead of zero. Stats live in the local database without a session foreign key, so deleting or archiving a conversation preserves them. Existing conversations are not backfilled; from 1.18 onward, new usage starts accumulating.
- Stats responses and the page are local-only; remote hosts do not forward this operation. Local Antigravity starts with the `agy` inside an installed Antigravity app, then an `agy` on `PATH`, and only then `~/.gemini/bin/agy`. When launched from the GUI without proxy environment variables, AI Hub resolves the system PAC and passes the proxy to `agy`.

### 11.19 AI Hub 1.19 Antigravity token statistics

Antigravity usage on this Mac is now included in the existing token statistics page. The API 2 manifest, third-party permissions and SDK are unchanged; the current manifest version is `1.19.0` and adds no manifest fields or permissions.

```js
const {summary, unsupported} = await LT.ai.request('tokenUsage', {range:'7d', harness:'antigravity'})
if (unsupported.includes('qoder')) {
  // Qoder does not report per-turn details yet.
}
```

- `tokenUsage` now accepts `antigravity` as `harness`. `harnesses` and `harnessSeries` always return all four supported harnesses in `codex`, `dsh`, `dsh-desktop`, `antigravity` order. `unsupported` is always `["qoder"]`; the page labels only Qoder as unreported instead of zero. Older helpers still reject the `antigravity` filter with `AI_INVALID_REQUEST`; use the new page and helper together.
- Antigravity CLI 1.6.1 reports one cumulative `usage` value for the turn in the ACP `session/prompt` result. AI Hub records each successful turn once: input is the sum of uncached input, cache reads and cache writes; cached reads are a subset of input; output includes thought tokens. Earlier Antigravity turns are not backfilled; new turns accumulate after upgrading. Stats remain in the local database and survive deleting or archiving conversations. `summary`, `buckets`, `conversations`, `models` and CSV export keep their existing fields.
