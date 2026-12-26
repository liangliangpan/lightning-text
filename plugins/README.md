# LightningText 插件协议

**API v4** · [English](README.en.md) · 本文可在「帮助 → 插件协议」或「设置 → 插件 → 查看插件协议」中离线阅读。兼容 API v3 文本命令和 API v1、v2 文档插件及工具。

用户插件通过 ZIP 分发。按交互方式选择类型，安装与授权均在「设置 → 插件」完成。

| 需求 | `kind` | API | 启动方式 |
| --- | --- | --- | --- |
| 处理正在编辑的普通文本 | `text` | 4，兼容 3 | 工具菜单、快捷键、编辑区右键菜单（v4 可选）。无独立图标、标签、窗口和命令面板入口。直接看第 10 节 |
| 数据看板、API 客户端等独立界面 | `tool` | 2 | 打开工具标签，按需加载本地 HTML、CSS 和 JavaScript |
| 自定义文档格式，例如脑图 | `editor` | 2 | 新建或打开文档，宿主管理保存和恢复 |

第 1–9 节的网页 SDK、日志和文件接口仅用于界面型插件。第 10 节的文本命令使用独立的同步 JavaScript API。

### LightningText SDK 与旧版兼容性

网页插件使用 `window.LT`。旧版插件仍可通过 `window.SL` 访问同一个 SDK 对象，无需重新打包。此次更名保持 API 版本、权限审批和消息格式不变。ZIP 文件名可以自行选择，插件身份由清单中的 `id` 决定。

首次启动会从 `~/.sublime-lite/` 导入缺失的设置、会话和插件目录。内置插件的旧 ID `org.sublimelite.mindmap` 和 `org.sublimelite.drawio` 分别对应 `org.lightningtext.mindmap` 和 `org.lightningtext.drawio`。已有图标顺序、启用状态、插件配置和未保存文档会沿用。第三方插件应保留自己的 ID。旧日志留在原目录，新日志写入 `~/.lightning-text/logs/plugins/`。

脑图插件可以读取 `sublime-lite.mindmap` 和 `lightning-text.mindmap` 两种版本号为 1 的文档。新快照使用后者。流程图保持 draw.io XML 格式。

## 1. 五分钟开发一个工具

新建 `TabInfo` 文件夹，放入下面三个 UTF-8 文件。这个示例显示当前标签和打开数量，并在标题或配置发生变化时刷新。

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
      "default": "当前标签", "required": true },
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

### 打包和安装

在项目根目录执行以下命令，或将上述三个文件直接压缩到 ZIP 根目录。

```sh
python3 src/mac/tools/pack_plugin.py /path/to/TabInfo /tmp/TabInfo.ltplugin.zip
```

进入「设置 → 插件 → 安装 ZIP…」，选择压缩包，再点击「打开」。未申请额外文件读取、网络或命令权限的插件无需审批。只安装可信来源的包。插件可以读取用它打开的文档，并获得当前项目路径和标签标题。临时文件的标题可能包含首行文字。

## 2. 插件清单

| 字段 | 含义 |
| --- | --- |
| `apiVersion` | `text` 使用整数 4 或 3，`tool` 和 `editor` 使用整数 2。版本 1 的权限必须为空 |
| `id` | 小写反向域名，含至少两段，允许数字和连字符，最多 100 个字符 |
| `version` | 三段数字版本，例如 `1.2.0`。更新需要更换版本号 |
| `name` | 本地化名称，必须有 `en`，可加 `zh-Hans` |
| `kind` | `text`、`tool` 或 `editor`。工具不声明 `document`，不参与文档保存和恢复 |
| `icon` | 推荐 SF Symbol 名称。也支持 `{"file":"icon.png"}`，最大 255 × 255、128 KiB |
| `entry` | ZIP 根目录下的相对路径，文本命令用 `.js`，网页用 `.html` |
| `document` | 仅编辑器必填，声明 UTF-8 文档及后缀 |
| `permissions` | 文本命令必须且只能声明 `["text.edit"]`。网页可省略或填空数组，可选 `network`、`commands`、`filesystem.read`（第 9 节）和 `aihub.compose`（第 3.1 节） |
| `textCommands` | 仅 `text` 使用，1–32 个文本命令，见第 10 节 |
| `commands` | 网页插件声明最多 32 个可信程序或固定操作，与 `commands` 权限同时出现。调用名不能重复 |
| `settings` | 最多 64 个配置项，未声明时使用空数组 |
| `defaultEnabled` | 内置插件的默认启用状态，省略时为关闭。用户安装的 ZIP 初始启用 |
| `defaultPinned` | 内置插件首次注册时是否在标签栏固定图标。布尔值，默认 true。已有固定偏好优先，流程图继续迁移旧偏好。用户安装的网页插件初始固定。`text` 不可固定 |

## 3. 配置和执行环境

宿主在执行 `open` 前合并清单默认值和用户覆盖值，并交给插件一个只读快照。配置保存在本机，按插件 ID 隔离。用户在「设置 → 插件 → 配置…」保存时，已加载的插件收到更新。重置会恢复配置默认值并取消权限勾选，点击保存才生效。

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

- `key` 在插件内唯一，以字母开始，最多 64 个字符。可使用字母、数字、下划线、点和连字符。保留 `constructor`、`prototype`。
- `label`、`labelZh` 为英文和中文标签，省略时回退到 key。`type` 必填，`default` 的 JSON 类型必须匹配。数值的 `min`、`max` 包含边界。枚举选项为不同的非空字符串。
- `required` 默认为 false。必填字符串不能全为空白。0 和 false 属于有效值。缺少必填值时先在配置页填写。未配置且无默认值的可选字段可能不存在。
- 配置为普通本地数据，插件 JavaScript 可以读取。请勿将长期密钥或密码写进清单、配置或源代码。

### 初始参数与事件

`open({ mode, text, tool, locale, dark, settings, environment, tabId })` 在每次创建或重建页面时调用。通过 `LT.settings`、`LT.environment`、`LT.tabId` 读取最新状态。初始参数保持快照语义。

```json
{
  "tabs": [
    {"id":"a1", "title":"notes.md"},
    {"id":"b2", "title":"标签信息"}
  ],
  "activeTab": {"id":"b2", "title":"标签信息"},
  "project": {"name":"demo", "path":"/Users/example/src/demo"}
}
```

`tabs` 按标签栏顺序排列。每个标签只含会话内的标识与显示标题，不含路径或其他文档的正文。同名文件按 ID 区分。`activeTab` 是窗口当前选中的标签，`tabId` 始终指当前插件自己的标签。分屏时焦点变化会切换活动标签。

所有插件都可以读取 `LT.environment.project`。未打开项目时值为 `null`。打开文件夹后，`name` 是文件夹名称，`path` 是绝对路径。未指定文件夹时，首次成功打开的文件所在目录会成为项目根目录。切换标签、隐藏侧栏或单独调整搜索范围不会改变项目根目录。目录对象是只读快照，目录切换后请从 `LT.environment` 重新读取。收到路径并不授予文件读取权限。读取项目文件需要第 9 节的 `filesystem.read`。

| 订阅事件 | 回调参数 (新值, 旧值) | 触发条件 |
| --- | --- | --- |
| `tabsChanged` | 标签数组 | 新建、关闭、排序或标题变化 |
| `activeTabChanged` | 标签对象 | 活动标签 ID 变化，同名也触发 |
| `activeTabTitleChanged` | 标签对象 | 当前显示的标题变化，包括切换、首行编辑、另存为 |
| `projectChanged` | 目录对象或 `null` | 项目路径变化，即使活动标签不变也触发 |
| `settingsChanged` | 有效配置对象 | 用户保存后配置值改变 |
| `languageChanged` | 语言字符串 | 界面语言在 `en` 和 `zh-Hans` 之间切换 |
| `themeChanged` | 主题对象 | 当前主题名称、基础主题或自定义颜色变化 |

从 Build 19 起，网页工具和编辑器可直接读取 `LT.locale`、`LT.theme`，无需新增权限或清单字段。只读主题包含 `name`、`dark`（以 Monokai 为基础时为真）和 `colors`（只读的自定义十六进制颜色覆盖项，可为空对象）。`open` 初始快照保留 `locale` 和 `dark`，另含 `theme`。两个属性在通知前一起更新。首次打开不触发事件，已隐藏的页面重新显示时合并同步。兼容旧版宿主时，请先判断 `'theme' in LT` 再订阅，避免 `INVALID_EVENT`。

```js
const stop = LT.on('activeTabTitleChanged', (current, previous) => {
  console.log(previous.title, current.title)
})
// 不再需要时调用 stop()
```

监听只在 WebView 驻留期间有效。应用默认保留最近隐藏的一个网页编辑器 60 秒，可在「设置 → 编辑」中调整。被回收时监听终止，再次打开将收到最新快照。无需常驻进程或轮询。

### 3.1 向 AI Hub 投递草稿

LightningText Build 49 起，API v2 的工具和文档编辑器可以请求 `aihub.compose`。在第 1 节示例的 `manifest.json` 中改为 `"permissions": ["aihub.compose"]`，在 `index.html` 的脚本标签前加入 `<button id="compose">在 AI Hub 中查看草稿</button>`，将以下代码放在 `app.js` 末尾。

```js
document.querySelector('#compose').onclick = async () => {
  try {
    await LT.aiHub.compose({title: '核对周报', text: '请帮我检查这份周报中的日期。'})
  } catch (error) {
    document.querySelector('#count').textContent = error.message
  }
}
```

重新打包安装，在权限审核时勾选「在 AI Hub 中创建草稿」。该权限默认关闭，随时可在插件设置中撤销。旧版宿主会拒绝含未知权限的清单。此权限不提供 `LT.ai`、对话读取、发送或授权能力。

- 在插件就绪且处于当前窗口的活动标签时调用。成功返回的 Promise 解析为 `true`，仅表示宿主已接收草稿。当前窗口会打开或切换到 AI Hub。原有会话保留自己的草稿。若是尚未创建会话的新草稿，将先询问是否替换。
- 正文 `text` 必须是非空白字符串，最多 512 KiB，不允许 NUL。可选标题 `title` 为单行纯文本，最多 512 字节，不能有控制字符。大小按 UTF-8 计算。
- 标题立即显示。草稿保存在当前标签中，可随页面回收与重新加载恢复。用户首次发送时才在所选主机创建会话，未提供标题或标题为空白时沿用正文前 60 字的规则。投递本身不会向远端或模型发送正文，也不自动批准任何操作。
- 缺少声明、授权或活动页面时返回 `PERMISSION_DENIED`。字段错误返回 `INVALID_REQUEST`，超限返回 `REQUEST_TOO_LARGE`，AI Hub 已停用或不可用返回 `AI_HUB_UNAVAILABLE`，窗口尚有待接收内容时返回 `AI_BUSY`。

#### Build 68 起预选工作目录、Harness 和模型

AI Hub 1.32.0 支持三个可选字段，可以单独使用，也可以组合使用。沿用 API v2 和 `aihub.compose` 权限。下面的示例从当前项目和用户在插件中填写的模型 ID 创建草稿。先在插件中添加 `<input id="model" placeholder="Codex 模型 ID（可选）">`，再替换上例的投递调用。

```js
const cwd = LT.environment.project?.path
const model = document.querySelector('#model').value.trim()
await LT.aiHub.compose({
  title: '检查当前改动',
  text: '请检查本次改动并列出需要补测的场景。',
  ...(cwd ? {cwd} : {}),
  harness: 'codex',
  ...(model ? {model} : {})
})
```

| 字段 | 值与行为 |
|---|---|
| `cwd` | 当前 AI Hub 主机上的绝对目录路径，最多 1024 字节。使用单个 `/` 分隔路径，不接受 `.`、`..` 路径段、`~` 或文件 URL。允许末尾的 `/`。已登记目录和默认目录直接选中。新目录需要用户确认，本机通过文件夹选择框添加，远程主机通过添加项目对话框确认。 |
| `harness` | 最多 64 字节，使用小写字母、数字、点、下划线和短横线。当前内置 ID 为 `codex`、`dsh`、`dsh-desktop`、`qoder`、`antigravity`、`opencode`、`claude`、`pi`。只指定 Harness 时沿用该工具的模型偏好。 |
| `model` | 模型 ID，最多 256 字节，区分大小写。指定 Harness 时仅在其目录中匹配。单独指定时需在可见 Harness 中唯一匹配。默认思考强度沿用该模型的偏好。 |

三个字段都必须是非空、无控制字符的单行字符串。Harness 和模型 ID 不允许首尾空白。使用当前选中的主机，插件不能切换主机、指定权限模式、直接启动任务或获取可用目录和模型列表。连接远程主机时请使用远端路径，本机项目路径不会自动映射到远端。

若目录未登记、Harness 被隐藏或缺失、模型不匹配或存在重名，AI Hub 保留正文并提示用户选择，解决前禁止发送。目录和模型可以分别修改。延迟加载的模型会在发现后重新匹配，用户的手动选择优先。Promise 成功仅表示接收草稿，不保证预选已完成。

Build 49–67 仅支持 `title` 和 `text`，遇到新字段返回 `INVALID_REQUEST`。如需支持旧版本，请在用户知情时改用基础字段。未知字段（包括 `host`、`mode`、`send`）仍会被拒绝。

### 3.2 在默认浏览器中打开网页

从 Build 70 起，所有网页工具和编辑器（API v1、v2）都可在当前标签页加载完成后调用 `LT.openWebLink(url)`。无需新增清单字段或申请 `network`。在第 1 节的工具页面添加 `<button id="help">帮助</button>`，在外部脚本中绑定点击事件。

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

- 旧版宿主没有此方法。仅接受带主机名的 HTTP 或 HTTPS 网址，最多 8192 个 UTF-8 字节。禁止用户名、密码、空白、控制字符和反斜杠。请对查询参数编码。
- 第三方插件每次请求都会显示插件名称、ID 和完整网址，用户确认后才会交给默认浏览器。内置插件直接打开。插件页面保持原位，无法读取网页内容。不要把私密信息放入网址。
- 成功时 Promise 返回 `{opened:true}`。地址无效、插件未启用或页面未就绪、非活动时返回 `PERMISSION_DENIED`。确认窗口忙碌返回 `BUSY`，取消或确认时页面已失效返回 `CANCELLED`，浏览器打开失败返回 `OPEN_FAILED`。
- 文本命令使用同名同步方法，见第 10.2 节。此接口不授予 AI Hub 会话访问权限。

## 4. HTTP 请求

在清单中设置 `"permissions": ["network"]`。安装时只显示一个 HTTP/HTTPS 授权项，默认不勾选。授权后可访问任意 HTTP 或 HTTPS URL，包括本机和内网。插件可以发送它获得的数据，明文 HTTP 有泄露风险，建议优先使用 HTTPS。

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

| 调用 | 行为 |
| --- | --- |
| `LT.http.get(url, options)` | GET 查询，可传 `params`、`headers`、`signal` |
| `LT.http.post(url, data, options)` | 将 data 编码为 JSON，默认 Content-Type 为 application/json |
| `LT.http.request({url,method,params,headers,body,data,signal})` | 支持 GET、HEAD、POST、PUT、PATCH、DELETE、OPTIONS。body 是 UTF-8 字符串，data 优先 |

结果包含 `status`、`ok`、小写键的 `headers`、原始文本 `body` 和 `data`。JSON 自动解析，其他 UTF-8 返回文本。非 2xx 响应仍返回结果，重定向不会自动跟随。网络错误、权限不足或取消时 Promise 拒绝。

请求由宿主的独立网络服务执行，网页仍禁止直接跨站访问。服务不共享浏览器登录态，无持久 Cookie 或凭据缓存。需要认证时自行提供合法的请求头。只将 API 响应作为数据处理，显示文本请用 `textContent`。

## 5. 本地命令

在 API v2 清单中声明 `"permissions": ["commands"]`，然后在 `commands` 数组中列出需要的程序或固定操作。两种形式可以混用。安装时每项默认不勾选，用户可在「设置 → 插件 → 配置…」随时撤销。可选的 `required: true` 表示必须授权后才能打开插件。未勾选的可选项不会阻止插件启动。

### 5.1 按程序授权

以下字段可合并到工具插件清单。程序名就是调用名。每个程序只声明一次，`description` 用来向用户解释用途。

```json
{
  "permissions": ["commands"],
  "commands": [
    {"executable":"git", "description":"查看当前项目的提交历史", "required":true}
  ]
}
```

**只向可信插件授权。** 勾选后，宿主以当前用户身份在沙箱外执行该程序。插件可传入任意参数，程序可以使用本地文件、环境变量、登录凭据和网络，也可能调用其他程序。说明文字不限制实际用途。例如，授予 Git 权限也允许插件调用 Git 的写操作。未勾选 HTTP 权限时，程序本身仍可联网。授权按插件保存，对打开的所有项目生效。

- `executable` 只能是文件名，长度 1 至 80 位，以英文字母或数字开头，其余字符可用英文字母、数字和 `_ . + -`。不接受路径。可选 `description` 为 1 至 160 个字符。请勿混入固定操作的 `id`、`name`、`arguments`、`parameters` 或 `workingDirectory`。
- 安装界面显示解析后的可执行文件路径。宿主查找应用的 `PATH` 和常用目录，包括 `/opt/homebrew/bin`、`/usr/local/bin`、`~/.local/bin` 和 `~/bin`。用户也可选择同名可执行文件。宿主不加载交互式 Shell 配置。常见 Shell、脚本解释器和提权工具不能直接勾选。
- 授权绑定所选入口文件。调用前校验解析路径、文件身份和 SHA-256。入口被替换、移除或发生变化时，调用会以 `CLI_CHANGED` 失败。请在插件配置页重新核对路径并勾选。校验范围仅限入口文件，不包含其依赖、脚本解释器和项目配置。
- `LT.commands.run(executable, args, { stdin, signal })` 接受字符串数组，省略 `args` 表示无参数。最多 1024 项，UTF-8 总长不超过 128 KiB，禁止空字符 U+0000。宿主直接传入参数，不拼接 Shell 命令。空格、通配符和 `$HOME` 按字面传入。工作目录取调用时的项目根目录，无项目时使用系统临时目录。插件不能通过调用选项指定其他路径或环境变量。
- 返回值为 `{ exitCode, stdout, stderr }`。输出按 UTF-8 解码。非零退出码也会返回结果，启动失败、未授权或取消会使 Promise 拒绝。只在插件页面可见时发起请求。

下面的 Git 历史工具需要在 HTML 中提供 `<pre id="history"></pre>`。打开或切换项目时更新最近 20 条提交，项目名称和路径可从同一个对象读取。

```js
const output = document.querySelector('#history')
let request
const stop = []
async function refreshHistory() {
  request?.abort()
  if (LT.environment.activeTab.id !== LT.tabId) return
  const project = LT.environment.project
  if (!project) {
    output.textContent = '请先打开项目文件夹'
    return
  }
  output.textContent = project.name + ' · 正在读取…'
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

### 5.2 沙箱内的固定操作

已有的固定操作声明和授权继续有效，不会自动获得按程序授权。只需要下表中的固定功能时，优先使用这种形式。每项提供唯一的 `id`、说明 `name`、程序名和参数数组。调用时使用操作 ID，第二个参数传命名参数对象。

```json
{
  "permissions": ["commands"],
  "commands": [
    {"id":"count","name":"统计行数","executable":"wc","arguments":["-l"]},
    {"id":"git-log","name":"最近提交","executable":"git","workingDirectory":"workspace",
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

每个操作由用户单独授权。`required: true` 表示该操作必须获准才能打开插件。宿主与独立沙箱进程分别校验参数，禁止 Shell 表达式、任意路径、未声明的参数和脚本解释器。未支持的操作置灰并标出风险。用户无需额外批准工作区。固定操作在无网络授权的沙箱进程中执行。

参数占位符必须占用完整的参数位置。可变参数为整数，必须指定 1 到 10000 内的上下限。目前支持下列操作。

| 程序 | 允许的参数 |
| --- | --- |
| `wc` | `-c`、`-l`、`-w`、`-m` |
| `sort` / `uniq` | sort 支持 `-f -r -n -u`，uniq 支持 `-c -i -u -d`，每个选项单独填写 |
| `head` / `tail` | 可指定 `-n` 和行数 |
| `base64` | 编码，或用 `-D` 解码。输出按 UTF-8 读取 |
| `uname` / `sw_vers` | uname 支持 `-m -r -s`，sw_vers 支持 `-productVersion` 或 `-buildVersion` |
| `git status` | `--short`、`--porcelain`、`--branch`、`-s`、`-b` |
| `git log` | 可选 `--oneline`，随后可选 `-n` 和数量，默认 100 条 |
| `git diff` | `--stat`、`--name-only`、`--cached`、`--shortstat` |

Git 在当前项目根目录运行，需要系统开发工具。项目必须有本地 `.git` 目录。含外部过滤器、配置引用等不支持的仓库会被拒绝。其余工具在隔离目录运行，输入通过 `stdin` 传入。省略 `workingDirectory` 时自动选择 Git 的 `workspace` 或其他命令的 `isolated`。

### 5.3 资源限制和取消

同一插件最多并发 4 个 HTTP 请求和 2 个命令。可信程序和固定操作共用这 2 个名额。单次超时 30 秒，HTTP 请求体和响应体各限 10 MiB，命令输入限 1 MiB，标准输出与错误输出合计限 10 MiB。两种 API 都接受 `AbortController` 的 `signal`。页面隐藏或关闭、插件停用或撤权时会取消相关请求。授权可以在配置页随时更改。升级有权限的 ZIP 时需重新授权。

常见错误包括 `PERMISSION_DENIED`、`INVALID_PARAMETER`、`NO_PROJECT`、`UNSUPPORTED_REPOSITORY`、`TOOL_UNAVAILABLE`、`CLI_CHANGED`、`NETWORK_ERROR`、`BUSY`、`RESPONSE_TOO_LARGE`、`CANCELLED` 和 `TIMEOUT`。建议先完成页面初始化，再异步获取数据。

## 6. 文档编辑器

将 `kind` 设为 `editor`，声明如下字段。后缀使用小写，不带开头的点，最多 16 个。普通格式按最长后缀匹配。ZIP 不能占用已注册的格式或 txt、json、md、html、xml、drawio、drawio.xml 等保留后缀。宿主只把以 .drawio 或 .drawio.xml 结尾的文件交给内置流程图插件，即使其他插件声明了更长的复合后缀。

```json
{
  "document": {
    "extensions": ["example", "example.json"],
    "defaultExtension": "example",
    "encoding": "utf-8"
  }
}
```

页面内放置一个 `<textarea id="content"></textarea>`，并加载本地脚本。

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

- 从 Build 21 起，打开文件时，宿主会先检查二进制控制字符。含 NUL、DEL 或其他 C0 控制字符（Tab、换行、换页和回车除外）的 UTF-8 文件会在 Hex 模式打开，即使后缀匹配编辑器插件。清单、权限和 SDK 不变。
- 每个页面注册一次。回调可以返回 Promise。`mode` 为 `new`、`open`、`restore`。传入的 `text` 是当前文档的完整 UTF-8 内容，工具的 `tool` 为 true。
- 每次编辑、撤销或重做后调用 `LT.changed()`。宿主立即给当前插件的标签加上已修改标记。快照内容与已保存版本一致时，宿主会清除标记。`kind: "tool"` 不支持文档修改标记、保存或草稿恢复。
- `snapshot({reason})` 返回完整字符串，普通插件的文档和快照按 UTF-8 编码后最多 16 MiB。内置流程图的兼容处理见第 7.1 节。原因有 `open`、`checkpoint`、`hide`、`save`。检查点保留输入法状态，保存时提交编辑。若无法提供一致内容，请抛出异常以阻止写入。
- 可选回调有 `undo`、`redo`、`copy`、`cut`、`paste`、`selectAll`、`findReplace`、`saved({revision})` 和 `dispose()`。销毁通知只尽力发送，持久化请依赖快照。

### 6.1 自动快照与恢复

当前活动标签调用 `LT.changed()` 后，SDK 等待约 1 秒再请求一次 `checkpoint`，期间的多次修改会合并。宿主把快照留在内存中，按约 2 秒的间隔合并会话写入。空闲时没有周期性快照，会话内容和状态都没变时跳过写盘。

切换标签时，宿主可请求一次 `hide` 快照。分屏切换焦点时，SDK 也会收集原标签尚未提交的编辑。非活动标签不启动 1 秒计时器。后台调用 `LT.changed()` 仍会标记修改，切回该标签后才自动补取快照。保存、关闭、回收页面或退出时可立即请求快照。外部程序修改了文件时，宿主也可能在重新加载前请求一次 `checkpoint`。

未保存内容保存在 `~/.lightning-text/session.json` 的 `entries[].draft` 中。`pluginID` 标识插件，`text` 保存完整内容。草稿未加密。重启时，可用的编辑器插件通过 `open({mode: "restore", text})` 收到草稿，包括已有编辑但从未保存过的新文档。插件不可用时按文本恢复。宿主不会自动保存网页中的光标位置、缩放和撤销历史。进程突然终止或断电时，最近一次写盘之后的编辑可能丢失。

### 6.2 保存时序

用户按 ⌘S 时，宿主通常向当前运行的编辑器请求 `snapshot({reason: "save"})`，然后处理目标路径、冲突检查和文件写入。快照生成期间若再次调用了 `LT.changed()`，SDK 会重试一次。若版本仍在变化、快照失败、超限或等待超时，宿主会中止本次保存，保留未保存的修改。宿主等待快照的时间上限约为 3 秒。

`save` 表示宿主需要完整内容。另存为、关闭确认和退出时保存会话也可能使用这一原因，用户随后可能取消操作。请让 `snapshot` 只负责生成内容，避免在其中写文件或向远端提交。隐藏或已释放的编辑器可能直接使用宿主缓存的快照。

写盘成功且编辑器仍在运行、版本号仍匹配时，SDK 调用可选的 `saved({revision})`。取消、失败或仅写入恢复会话时不会调用它。普通插件依赖宿主的保存菜单和快捷键，没有单独的取消或失败回调。内置脑图和流程图的保存请求分别见第 7 节和第 7.1 节。

## 7. 分发与兼容性

源代码中的 `plugins/<名称>/manifest.json` 定义官方插件。构建脚本将官方资源和索引放入应用包。内置插件在「设置 → 插件」可选跟随默认、启用、停用，固定状态独立。默认启用不会在启动时创建 WebView。

内置脑图位于 `plugins/mind_map`，使用 Mind Elixir 6.0.3（MIT）。支持 `.mindmap`、`.mindmap.json`。可配置新建中心主题与初始缩放。「重做」右侧可切换五种布局，选择随文件保存。双击节点编辑，Tab 添加子节点，回车添加同级节点，⌘S 保存。节点最多 10000 个、深度最多 128，不支持内嵌 HTML、外链或图片。

从 Build 22 开始，内置脑图 1.7.0 新建时默认选择「从左到右」。已有文件和恢复的草稿沿用原布局，未记录方向的旧文件仍按双向展开显示。

在画布上或编辑节点时按 ⌘S，脑图通过 `LT.requestSave()` 请求宿主保存。首次保存由用户选择路径。只有已就绪且处于活动标签页的内置脑图和流程图可调用此方法，其他调用同步抛出 `PERMISSION_DENIED`。宿主再次检查来源和当前标签，忽略隐藏页面和正在提交快照时的请求。调用不传入路径或内容，写入成功以 `saved({revision})` 回调为准。API 版本、清单权限和文件格式不变。

内置脑图自 1.4.0（API v2）起在「导出」中提供 PNG、SVG、单页 PDF、Markdown 大纲和「复制为图片」。例如新建脑图、按 Tab 添加节点，再选「导出 → PNG 图片」，可预览尺寸并在系统面板选择位置。导出包含折叠分支，不改变源文件及撤销记录。

仅内置脑图的 `open` 收到 `exportMap(format, content)`。宿主只接受当前窗口活动脑图发出的请求。格式为 `md`、`svg`、`pdf`、`png` 或 `copy`。前两项传 UTF-8 文本，PDF 传 SVG 供宿主渲染，后两项传 Base64 PNG。内容上限 32 MiB。成功返回 true，取消返回 false。权限不符、参数错误、超限、目标文件已打开、渲染失败、写入失败或剪贴板失败分别拒绝请求并报告 `PERMISSION_DENIED`、`INVALID_REQUEST`、`REQUEST_TOO_LARGE`、`DOCUMENT_CONFLICT`、`INVALID_CONTENT`、`WRITE_FAILED` 或 `COPY_FAILED`。插件不能指定路径。清单仍为 `permissions: []`，不增加第三方 SDK 权限，也不改变脑图版本或旧文件读取方式。

用户插件位于 `~/.lightning-text/plugins/<id>/<version>/`，元数据、授权和配置保存在 `registry.json`。更新和卸载前关闭对应标签。卸载保留用户文档和本地日志。插件不可覆盖内置 ID。

右键点击标签栏的插件图标，选择「禁用」即可移除图标，选择「查看配置」可进入该插件的设置页。可在「设置 → 插件」重新启用。按住图标 3 秒，看到高亮后再拖动，松手保存位置。拖出图标区域松手可取消。重启后恢复排列，未固定或空间不足的插件在「…」中。

ZIP 最多包含 2048 项，压缩及展开后的总量各限 32 MiB，单文件限 16 MiB，清单限 32 KiB。支持普通存储和 Deflate 压缩。相对路径禁止上级目录和符号链接。HTML、JS、CSS、字体和图片均须随包提供。网页脚本使用单独的本地文件。WebView 禁止外部脚本、内联脚本和直接访问任意本地文件。已授权的本地程序拥有第 5 节所述的独立访问能力。

### 7.1 内置流程图插件

`plugins/draw_io` 使用 API v2，ID 为 `org.lightningtext.drawio`，类型为 `editor`，默认启用。插件声明的 `permissions` 为空。宿主负责文档读写、外部修改冲突检查和草稿恢复。画图不需要目录读取、网络、命令授权或首次下载。

- 在「设置 → 插件」或图标右键菜单里打开配置。字符串 `pageName` 控制新图第一页的名称，默认为空，使用当前界面语言的默认页名。已有文件保持原页名。
- 支持 UTF-8 的 `.drawio` 和 `.drawio.xml`，默认保存为 `.drawio`。可读取压缩页和多页图。未编辑时保留原始 XML，修改后写出展开的 XML。普通 `.xml`、未通过图形结构检查的文件以及禁用插件后打开的图形文件均按源码处理。
- 取消固定可以隐藏快捷图标并保留文件关联。禁用后不能新建或可视化打开图形，重新启用即可恢复。旧版隐藏按钮的偏好迁移为取消固定，原有图标顺序保留。旧会话的 `draft.diagram` 仍可恢复，新草稿采用 `pluginID` 和 `text`。插件不可用时两种草稿均保留可编辑的 XML。
- 适配器通过 `LT.register` 注册。画布发出 `autosave` 时缓存最新 XML，内容变化才调用 `LT.changed()`。自动检查点直接使用缓存。保存、隐藏、退出和检测到外部修改而准备重新加载前，宿主要求提交正在输入的节点文字。宿主已持有相同版本时，可以省去重复传输 XML。
- 新建流程图，拖入矩形并双击输入文字。直接点击标签栏的眼睛图标，即可在原画布中只读预览尚未保存的内容。预览支持缩放、适应窗口和多页切换。按 Esc、点击画布上的关闭按钮或再次点击眼睛图标即可返回编辑。预览不会自动保存文件或打开新分栏。

宿主仅对随应用签名打包的这个编辑器开启以下兼容能力。ZIP 清单不能申请这些能力，也不能通过声明相同 ID 获得它们。

- `editor.html` 可以嵌入固定的本地 `index.html` 画布。宿主按需解压随包提供的 DEFLATE 资源，只向顶层页面注入 SDK。普通插件仍禁止 iframe。
- 图形文件展开后可能超过 16 MiB。该编辑器沿用原画图功能的文档大小处理，仍受可用内存和保存等待时间限制。ZIP 大小限制、普通插件文档上限和 `LT.fs` 的读取限制均保持不变。
- 内置适配器通过 `invokeAction(name)` 将宿主编辑命令转给画布。用户点击画布内的保存按钮时，适配器调用 `LT.requestSave()` 请求正常保存流程。它不接收路径和文件内容，也不表示保存成功。普通插件、未就绪或非活动页面调用会同步抛出 `PERMISSION_DENIED`。宿主另行核验来源和当前标签，忽略隐藏页面或正在提交快照时发出的请求。
- 仅当前已就绪的内置流程图编辑器接收宿主的 `togglePresentation` 命令。SDK 调用适配器的 `togglePresentation(report)`，由它在演示画布打开和关闭时分别调用 `report(true)`、`report(false)`。SDK 将布尔状态通过内部 `presentation` 事件的 `visible` 字段发回宿主。打开超时会复位按钮，用户可以重试。其他插件的请求会被忽略。此功能不新增清单字段、权限、公共 SDK 接口或错误码，已有 API v1 和 v2 插件无需更改。

### 7.2 内置 HTTP 工具 Postman

`org.lightningtext.postman` 是 LightningText 内置的 API v2 工具，清单为 `kind: "tool"`、`entry: "index.html"`、`defaultEnabled: true`、`defaultPinned: false`、`permissions: ["network"]`。不声明文档格式、命令或文件系统权限。通过标签栏的「… → Postman」或「设置 → 插件 → Postman → 打开」启动。在同一窗口再次打开会回到已有标签。

1. 在环境选择器旁点设置按钮，新建一个名为 Demo 的环境，添加变量 `baseUrl`，值为 `https://postman-echo.com`，保存并使用。
2. 选择 GET，输入 `{{baseUrl}}/get?name=LightningText`。在「测试」添加状态码等于 200 和 JSON 值 `$.args.name` 等于 `LightningText` 两项检查。这个示例会向公共服务发送请求，请勿附加密钥。
3. 点击「发送」或按 ⌘Return。首次发送会打开原生授权面板，需勾选 HTTP/HTTPS 并保存。授权适用于所有 HTTP/HTTPS 地址，可随时在插件配置中撤销。实际发送仍走第 4 节的 `LT.http.request`，沿用第 5.3 节的取消、大小和超时限制。
4. 保存请求时填写名称和集合。再次选择该请求时，如当前未选择环境，会使用保存时的环境。切换环境可以复用同一套参数、请求体和测试条件。

请求集合和环境显式保存到 `~/.lightning-text/plugins/.postman.json`，上限 4 MiB，文件权限为 0600。此文件为明文，同一账号下的程序和备份工具仍可能读取。认证值和标为私密的变量默认仅在当前标签内使用，勾选「记住」后才随相应配置写入文件。取消勾选并保存即可移除文件中的相应值。普通变量、地址、请求体和自定义字段请勿直接填入敏感内容，建议通过 `{{token}}` 引用私密变量。导出的集合不含环境、认证密钥和脚本。分享前仍请检查地址、参数和正文。

SDK 只给该内置工具的 `open` 传入内部 `workspace` 方法。它支持加载及保存固定配置文件、打开网络授权窗口和写入剪贴板，不提供任意路径读写或读取剪贴板的能力。宿主核验内置身份、页面和当前标签。授权取消返回 false，跨插件访问返回 `PERMISSION_DENIED`。配置冲突返回 `CONFLICT`，文件过大返回 `REQUEST_TOO_LARGE`，文件损坏或读写错误返回 `STORAGE_ERROR`。隐藏该工具时 `session()` 返回当前标签的内存草稿，供释放 WebKit 后重新加载，关闭即丢弃。普通工具的保存行为及 API v1、v2 公共接口保持兼容。

### 7.3 内置工具「时间与编码转换」

`org.lightningtext.converter` 使用 API v2，清单为 `kind: "tool"`、`entry: "index.html"`、`defaultEnabled: true`、`defaultPinned: false`、`permissions: []`。它没有文档类型、配置文件、命令、网络或文件权限。通过标签栏「… → 时间与编码转换」打开，同一窗口内再次打开会回到原标签。

- 在「时间戳」中输入 `1700000000123`，ISO 8601 结果为 `2023-11-14T22:13:20.123Z`。自动识别时，11 位及以上的整数按毫秒处理。可手动指定秒、毫秒或日期格式。
- 「时区」默认选中上海（`Asia/Shanghai`）。未注明时区的日期按所选时区解析。Unix 时间戳、UTC 日期以及带 `Z` 或偏移量的时间保持原来的时刻，只转换显示。夏令时跳过的时间会报错，重复的时间取较早一次。关闭后不保存时区选择。
- 在 Base64 左侧输入 `hello`，右侧显示 `aGVsbG8=`。也可在右侧粘贴内容解码。URL 支持组件和表单模式，十六进制支持连续字符或空格分隔。原文限制为 1 MiB 的 UTF-8 文本，编码输入最多 4,194,304 个 UTF-16 代码单元。
- 首次打开显示时间戳。点击 Base64，再切换到文本标签后返回、关闭重开工具或重启应用后再次打开，均会显示 Base64。宿主只在本机偏好设置中保存最近选中的页面。输入和转换结果不写入配置、历史、日志或会话草稿。关闭标签或宿主释放网页后清空输入。只有用户点击复制按钮才会将对应内容写入系统剪贴板。

以下参数只传给该内置工具的 `open(options)`，不属于公共 SDK。清单字段、插件权限、公共 API 和其他插件行为不变。

- `selectedMode` 为上次选中的页面，缺失或无效时回退到 `time`。`rememberMode(mode)` 仅接受 `time`、`base64`、`url`、`hex`。宿主忽略无效值和其他插件的同名事件，不向插件开放通用偏好读写接口。
- `copyResult(text)` 异步返回写入是否成功，不提供剪贴板读取。宿主检查内置身份和活动页面，跨插件或非活动标签请求返回 `PERMISSION_DENIED`，参数不是字符串或超过 16 MiB 时返回 `REQUEST_TOO_LARGE`。

### 7.4 内置 Git 历史

在可信的 Git 仓库中，右键点击已保存的文件或文件夹，选择「显示 Git 历史」。文件夹面板按目录筛选提交与变更文件。双击本地文件可进入单文件面板。宿主按需加载应用包内的原生面板。Git 历史始终启用，不显示标签栏图标，设置中也没有开关。历史面板使用系统 Git 读取历史，经确认后可在本地提交单个已保存的文件。侧边栏的「Git」标签支持选择仓库、逐个或批量暂存与取消暂存，并在确认后提交整个暂存区。Git 可能执行仓库配置的钩子脚本。

这项集成不增加公开的清单字段、SDK 方法、权限或错误码。ZIP 插件无法使用其私有宿主接口，也不能通过 SDK 执行 Git。

### 7.5 内置工具「超级小Q」

`org.lightningtext.superq` 是离线 API v2 工具，清单使用 `kind: "tool"`、`entry: "index.html"`、`defaultEnabled: false`、`defaultPinned: false` 和 `permissions: []`。在「设置 → 插件」显式启用后，从标签栏「…」打开。跟随默认或停用都会关闭入口。只有打开工具时才加载压缩脚本和 WebGL 场景。

宿主仅向此内置工具的 `open` 提供 `progress` 和 `saveProgress({open, done, hi, muted, shards, language, records})`。关卡编号从 0 到 31，`open` 是最远解锁关，`done` 是已通关编号数组，`hi` 是非负 32 位有符号整数最高分，`muted` 是静音布尔值。可选的 `shards` 是长度为 32 的整数数组，每项取值 0 至 7，低三位从左到右依次对应关内三枚星芒。例如 `[5, ...Array(31).fill(0)]` 表示第一关已取得第一和第三枚。旧存档缺省时按全零读取，省略此字段的写入保留已有收藏。记录保存在本机，重复写入时按位合并星芒、合并已通关关卡并保留最高分和最远进度。隐藏标签时 SDK 调用本工具的 `suspend()` 暂停游戏。其他插件的同名事件和无效进度被忽略。没有新增公开清单字段、权限、错误码或 ZIP 插件接口。

可选的 `language` 取 `zh`（默认）或 `en`，仅在主动切换语言时传入。可选的 `records` 包含 32 个对象，例如 `{cs: 2400, score: 12000}` 表示 24 秒和 12,000 分。`cs` 为 1 至 99,999,999 的整数，单位为百分之一秒。`score` 是非负 32 位有符号整数。没有记录时使用 `{cs: 0, score: 0}`。每关分别保留最短正用时与最高分。旧存档兼容，写入时省略可选字段会保留已有值，无效值会导致整次写入被忽略。独立网页版使用浏览器本地存储，与插件存档分开。复活灯只在本轮有效。

## 8. 插件调试日志

API v2 的工具和编辑器均可通过 `LT.log` 请求宿主写本地日志，无需新增权限或修改清单。在插件页面可见时调用。兼容较早的宿主时，可先检查 `LT.log` 是否存在。

```js
async function reportLoad(nodeCount, elapsedMs) {
  if (!LT.log) return
  const saved = await LT.log.debug('读取完成', { nodeCount, elapsedMs })
  if (!saved) return
  if (elapsedMs > 1000) await LT.log.warn('读取较慢', { elapsedMs })
}
```

| 调用 | 适用场景 |
| --- | --- |
| `LT.log.debug(message, context?)` | 调试信息、计数和耗时 |
| `LT.log.info(message, context?)` | 初始化或操作完成 |
| `LT.log.warn(message, context?)` | 已处理的异常或降级 |
| `LT.log.error(message, context?)` | 失败原因或错误码 |

- `message` 为非空字符串。可选的 `context` 是可用 JSON 表示的值，建议使用只含必要字段的对象。四个方法均异步返回 `Promise<boolean>`。写入成功返回 `true`，数据无效、页面不可用、超限或写入失败时返回 `false`。不要在保存文档时依赖日志写入结果或反复重试。
- 宿主使用调用页面对应的插件 ID 和版本，固定写入 `~/.lightning-text/logs/plugins/<插件ID>/plugin.log`。同一插件的多个标签共用一个文件，不同插件互相隔离。接口不接受文件路径，也不提供读取日志的能力。插件首次写入时才需要创建日志目录。
- 右键点击图标，选择「查看配置 → 显示日志」即可在 Finder 中定位当前文件。也可在「设置 → 插件 → 配置…」进入同一页面。日志为 UTF-8 JSON Lines，每条记录一行，包含 UTC 时间、级别、插件版本、消息和可选上下文。消息中的换行会转义。
- 单条记录含时间戳等全部字段及行尾换行最多 16 KiB。每个插件每秒最多接收 100 条，宿主最多同时处理 128 条。写入会在后台串行完成，不占用 HTTP 或命令的并发名额。
- 当前日志追加下一条会超过 1 MiB 时，宿主先将 `plugin.1.log` 移为 `plugin.2.log`，再将当前文件移为 `plugin.1.log` 并新建 `plugin.log`。每个插件最多保留 3 份，共约 3 MiB。可手动删除不再需要的日志。

记录示例

```json
{"time":"2026-01-01T12:00:00.000Z","level":"debug","version":"1.0.0","message":"读取完成","context":{"nodeCount":12,"elapsedMs":45}}
```

**隐私提示**　宿主仅处理插件主动提交的日志，不转存网页控制台、文档、配置、请求或命令输出。日志为本机明文，宿主不会自动识别消息中的敏感数据。请在调用前移除令牌、密码、用户内容、完整路径和服务响应。

## 9. 只读文件访问 LT.fs

API v2 的工具和编辑器可以在清单中申请以下权限，安装时默认不勾选。旧版宿主无法识别这项新权限。已有插件只处理通过 `open` 传入的文档时，仍然无需额外申请权限。

```json
{
  "permissions": ["filesystem.read"]
}
```

用户在安装页或「设置 → 插件 → 查看配置」勾选「读取项目文件」后，插件可以列出、读取和监听当前项目目录的内容，包括未在编辑器中打开的文件。单独打开文件时，文件所在目录也可能成为项目根目录。插件读取的是磁盘版本，不包含其他标签尚未保存的编辑。授权按插件保存，切换项目后适用于新项目。升级 ZIP 需要重新授权。

`LT.fs` 没有写入、删除、重命名和执行程序的接口。HTTP 和命令需要单独授权。**同时允许读取文件和访问网络时，插件可以将本地内容发送到外部服务器。** 第 5 节的可信程序也有独立的本机访问能力。

### 9.1 目录与路径

默认根目录为 `LT.environment.project` 对应的目录。路径使用相对路径，例如 `data/report.json`。根目录写作 `.`。不接受绝对路径、空路径、空路径段、内嵌的 `.`、`..` 或空字符。宿主不展开通配符、环境变量或 `~`，拒绝经过符号链接的访问。目录枚举跳过符号链接和特殊文件。

访问项目以外的目录时，在用户点击按钮后调用 `pickDirectory()`。宿主会显示插件名称、标识和系统文件夹选择框。选中后返回只读对象 `{id, name}`。将整个对象作为 `options.root` 传入其他方法。插件不能以绝对路径自行指定授权目录。没有打开项目时也可以选择文件夹。

```js
async function chooseFolder() {
  const root = await LT.fs.pickDirectory()
  const files = await LT.fs.list('.', { root, extensions: ['json'] })
  const first = files[0]
  if (first) return LT.fs.readJSON(first.path, { root })
}
```

所选目录仅对当前插件页面有效，最多同时保留 8 个。关闭或回收页面、切换项目、禁用插件或撤权时，临时目录、分页游标和监听全部失效。不能把目录标识保存在配置或文档中供其他页面使用。切换项目后通过 `projectChanged` 获取新项目并重新订阅。

### 9.2 读取和分页

以下方法均返回 Promise。在可见页面中调用。除 `unwatch` 外，可以在最后一个参数中传入 `{signal: controller.signal}`，通过 `AbortController` 取消正在等待的请求。每个插件最多同时有 4 个文件请求，独立于 HTTP 和命令。文件操作在后台执行。一般请求超时 30 秒，选择目录最多等待 5 分钟。

| 方法 | 返回值及参数 |
|---|---|
| `LT.fs.pickDirectory(options?)` | 在活动标签弹出目录选择框，返回临时目录对象 |
| `LT.fs.list(path?, options?)` | 一页条目数组，默认列出根目录。数组属性 `nextCursor` 指向下一页，结束时为 `null` |
| `LT.fs.stat(path?, options?)` | 单个文件或目录的元数据，默认查询根目录 |
| `LT.fs.readText(path, options?)` | UTF-8 字符串，保留原有换行 |
| `LT.fs.readJSON(path, options?)` | 读取 UTF-8 文本，跳过开头的 BOM 并用 `JSON.parse` 解析 |
| `LT.fs.readBytes(path, options?)` | `Uint8Array`，适合二进制文件和任意分块 |
| `LT.fs.watch(path, callback, options?)` | 监听已存在的文件或目录，返回当前页面内的订阅 ID |
| `LT.fs.unwatch(id)` | 结束订阅。成功返回 `true`，已取消或未知 ID 返回 `false` |

`stat` 和 `list` 的条目均为 `{name, path, type, size, modifiedAt}`。其中 `path` 相对于授权根目录，可以直接传给读取方法。`type` 是 `file` 或 `directory`。`size` 是字节数，目录的大小不包含子文件总量。`modifiedAt` 是 Unix 毫秒时间戳。

- `list` 默认只列一层，隐藏以点开头的条目。可用 `recursive: true` 递归、`includeHidden: true` 显示点文件。递归最多同时遍历 32 层目录。非空 `extensions` 只返回匹配的文件，后缀不带开头的点，忽略大小写，最多 64 个，每个最多 64 个 UTF-8 字节。目录顺序随文件系统而定，扫描期间文件可能发生变化。
- `limit` 默认 500，范围 1 至 1000。每次最多检查 4096 个目录项，过滤后可能得到空页。以 `nextCursor` 判断是否还有下一页。下一次传相同的目录和 `root`，并设置 `cursor`。游标沿用初次调用的过滤条件，只能使用一次，30 秒未使用就失效。每个页面最多保留 4 个未完成的遍历。
- 三个读取方法均支持 `offset` 和 `length`，单位为字节。默认从 0 开始，读至文件末尾。一次最多读取 8 MiB。超过文件尾只返回实际读取的内容。分块时如果可能切断 UTF-8 字符，请使用 `readBytes` 和流式 `TextDecoder`。JSON 片段必须自身构成完整 JSON。

```js
const header = await LT.fs.readBytes('data/sample.bin', { offset: 0, length: 64 })
const details = await LT.fs.stat('data/sample.bin')
```

### 9.3 示例：汇总多个 JSON 文件

在第 1 节示例的清单里加入文件读取权限，在 HTML 的脚本前放置 `<button id="refresh">刷新</button><div id="chart"></div>`，并用下面的代码替换 `app.js`。打开一个含 `data` 子目录的项目，每个 JSON 文件形如 `{"value":42}`。示例只在页面打开或点击刷新时读取数据。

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

### 9.4 文件变更通知

每个页面最多同时监听 8 个路径。目录默认递归，传入 `{recursive: false}` 只监听该目录和直接子项。宿主使用 macOS FSEvents 合并短时间内的变化，不做定时扫描。单文件监听也能识别原子替换。非活动标签暂停监听，重新激活后收到一次 `rescan`，此时应重新读取相关数据。切换项目后原订阅已失效。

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

事件为 `{type, path}`。类型包括 `created`、`modified`、`removed` 和 `rescan`。路径相对于授权根目录。变更通知用于提示重新读取，不能依赖事件顺序或用它逐条还原操作历史。重命名、原子替换可能合并为修改或删除和新增。系统丢失事件或一次超过 256 个路径时，宿主会用 `rescan` 提示刷新。取消已建立的监听请调用 `unwatch`。

### 9.5 错误处理

请求失败时可以检查 `error.message`。常见值如下。

| 错误 | 含义 |
|---|---|
| `PERMISSION_DENIED` | 未获授权、临时目录失效、页面不可用或访问被拒绝 |
| `NO_PROJECT` | 未打开项目，也未传入已选目录 |
| `INVALID_PARAMETER`、`INVALID_CURSOR` | 路径、参数或分页游标无效 |
| `NOT_FOUND`、`NOT_FILE`、`NOT_DIRECTORY` | 路径不存在或类型不符 |
| `FILE_TOO_LARGE`、`TOO_DEEP` | 默认读取剩余内容超过上限，或递归目录层数过多 |
| `INVALID_UTF8`、`INVALID_JSON` | 内容无法按要求解析 |
| `READ_FAILED`、`WATCH_FAILED` | 读取失败或无法建立监听 |
| `BUSY` | 达到资源上限，或当前无法显示选择框 |
| `CANCELLED`、`TIMEOUT` | 用户取消、操作被中断或请求超时 |

## 10. 处理型插件与文本命令 · API v4

文本命令只响应用户在普通文本编辑器中触发的菜单或快捷键。示例「Markdown 排版」可添加和移除引用、包裹行内代码、根据标题插入目录。它是独立安装包，源码在 `plugins/examples/markdown_polish/`。1.0 的 DMG 附有 `markdown_polish.zip`。也可以从项目根目录打包。

```sh
python3 src/mac/tools/pack_plugin.py plugins/examples/markdown_polish "$TMPDIR/markdown_polish.zip"
```

进入「设置 → 插件 → 安装 ZIP」，核对每条命令的读取范围，勾选「读取和修改当前文本」。授权针对整个插件的当前版本，包含清单中列出的全文命令。未授权、必填配置缺失、停用或卸载时，菜单与快捷键均不可用。更新 ZIP 需要更换版本号并重新授权。

选中两段文字，右键点其中一段，选择「Markdown 排版 → 添加引用」，两个选区会一起加上引用标记。也可从工具菜单调用或按 ⌃⌘B。按 ⌘Z 可一次撤销。选中旧目录，再右键选择「插入目录」，插件根据全文标题和主选区的起始列替换旧目录。可在插件设置里调整目录深度。

**兼容性**　已有 v3 插件可继续使用原有菜单、快捷键和选区 API。需要下文标注 v4 的接口时，将 `apiVersion` 升至 4 并提高插件的 `version`。旧版应用会拒绝安装 v4 包。v3 命令不能声明 `contextMenu`。网页插件继续使用原来的 SDK。

### 10.1 最小示例

把以下两个文件直接放在 ZIP 根目录。`manifest.json` 声明宿主可以显示的命令，`commands.js` 提供同名处理函数。可用第 10 节的打包命令替换源目录和输出名。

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

- `textCommands` 声明 1–32 个命令。`id` 以英文字母开头，其余可用英文字母、数字、点、下划线、连字符，总长至多 64，不能重复或使用 `constructor`、`prototype`、`__proto__`。`title` 必填，`titleZh` 可选，标题须为 1–80 个字符的非空白文本，不含控制符。
- `scope` 默认为 `selection`，只能读取或修改同一选区内的连续范围，空选区只能在光标处插入。`document` 可读取和修改当前文档全文。命令可以读取本插件按第 3 节定义的 `settings`。禁止 `icon`、`document` 清单字段、`actions`、`commands` 和 `defaultPinned: true`。权限只能是 `text.edit`。
- `contextMenu`（v4）是可选布尔值。设为 `true` 时，命令同时出现在「工具 → 插件名」和普通文本编辑区的「右键 → 插件名」下。省略或设为 `false` 时保留工具菜单和可选快捷键。右键点在任一已有选区内保留全部选区和原主选区，点在选区外将光标移到点击处。展开菜单不读取正文、不执行插件，也不改变授权范围。预览、十六进制、富文本和网页编辑器不提供此入口。
- `shortcut` 可省略。小写 `cmd` 加上 `ctrl`、`shift`、`alt` 中至少一个，末尾为单个小写英文字母，用 `+` 连接，修饰键不可重复。应用已有菜单快捷键优先，插件间重复时按菜单顺序保留第一个，其他命令仍可从菜单使用。系统级快捷键可能优先。
- 入口是一个不超过 256 KiB 的 UTF-8 `.js` 文件。仅在触发时启动一次性沙箱进程，使用 JavaScriptCore。通过 `LT.register({ ... })` 注册同步处理函数。每次调用都从新的环境开始，处理函数不返回值。没有 DOM、模块加载、计时器、网络、文件、剪贴板、终端、项目路径、其他标签信息或网页 SDK。不能使用异步函数。只安装可信来源的插件。

### 10.2 当前文本 API

从 Build 70 起，v3、v4 命令可调用一次 `LT.openWebLink('https://example.org/guide')`。方法同步返回 `undefined`，沿用 `text.edit` 清单和第 3.2 节的地址限制。旧版宿主可用 `typeof LT.openWebLink === 'function'` 检测。仅在命令成功且编辑环境仍有效时，宿主才处理打开请求。无效地址或未捕获的重复调用错误会使整条命令失败。用户取消打开或浏览器打开失败不会撤销已完成的文本编辑。

`view` 是命令开始时的快照。偏移量是从 0 开始的 UTF-16 码元索引，与 JavaScript `String.length` 一致，范围左闭右开。换行在文档中以 LF 表示。所有编辑使用同一份原始坐标，读取不包含本次尚未提交的写入。

| 成员 | 行为 |
| --- | --- |
| `view.size`、`view.syntax`、`view.settings` | 文档长度、语法名、含默认值的配置快照 |
| `view.selections` | 数组，每项含 `start`、`end`、`anchor`、`head`、`text`。反向选择时 `anchor > head` |
| `view.primaryIndex`、`view.primary` | 主选区的数组索引和对应项 |
| `view.text` | 全文命令得到字符串，选区命令得到 `null` |
| `view.scope`（v4） | 本次命令的实际范围，`"selection"` 或 `"document"` |
| `view.lineCount`、`view.lineEnding`、`view.isUntitled`（v4） | 逻辑行数（含末尾空行）、保存时的换行符字符串（`"\n"`、`"\r\n"` 或 `"\r"`）、文档是否尚无文件路径 |
| `s.startPosition`、`s.endPosition`（v4） | 每个选区 `s` 按文档顺序排列的起止位置，均为 `{line, column}`。起点包含，终点不包含 |
| `s.anchorPosition`、`s.headPosition`、`s.isEmpty`（v4） | 选择时的固定端、移动端及是否为空。反向选择时固定端在后，空选区的两端位置一致，`s.text` 为 `""` |
| `view.substr(start, end)` | 读取允许范围中的字符串 |
| `view.replace(start, end, text)` | 用字符串替换指定范围 |
| `view.insert(at, text)`、`view.erase(start, end)` | 在指定位置插入字符串、删除范围 |
| `view.replaceSelections((text, index) => string)` | 逐个处理全部选区，包括空光标，回调必须返回字符串 |
| `view.replaceSelection(index, text)`（v4） | 替换一个选区。索引从 0 开始，传入 `view.primaryIndex` 即修改主选区。空选区会在光标处插入 |
| `view.setText(text)`（v4） | 仅限全文命令，替换整个编辑缓冲区。相同文本跳过写入。建议单独调用，仍需用户保存到磁盘 |

**坐标示例**　行、列从 1 开始，列按 UTF-16 码元计数，制表符计 1 列，自动换行不增加行号。在 `😀ab\n中x` 中反向选中 `ab\n中`，`start = 2`、`end = 6`，`startPosition` 为第 1 行第 3 列，`endPosition` 为第 2 行第 2 列。此时 `anchor = 6`、`head = 2`。用偏移量切片，用行列描述位置。

全文命令同时收到全文和所有选区的文本。例如以下函数可以作为 `scope: "document"` 的命令注册。它用主选区所在行的缩进包裹选中的多行文本，文档的其他内容保持不变。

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

直接修改快照字段不会写回。多个编辑须起点不同、互不重叠，边界不可拆开 UTF-16 代理对。宿主复核整批编辑，统一换行，调整选区并创建一个撤销步骤。没有编辑时不创建撤销步骤。

### 10.3 限制与失败

- 最多 1024 个选区、1024 处编辑。选区模式的选区总长度或全文模式的文档长度上限为 2,097,152 个 UTF-16 码元。写入总长度也受同一上限约束。单向 JSON 消息不超过 10 MiB。大文件仍可对小选区执行命令。
- 选区命令调用 `setText` 会抛出 `Document scope required`，无效选区索引会抛出 `Invalid selection`。未捕获异常会取消整批写入。入口脚本安装后被改动、命令未注册、返回非 undefined 值、结果格式错误、范围越界或编辑冲突均会拒绝整批结果。执行约 3 秒超时，宿主另有进程终止保护。状态栏提示失败、超时或超过限制，不把插件输出作为错误消息执行。
- 同一窗口一次只运行一条文本命令。输入法组字、非文本视图或编辑器失焦时不能发起。等待期间可继续编辑，结果到达时若文档、版本、选区、焦点、语言模式或插件授权已变化，宿主丢弃结果。撤销权限、禁用、更新或卸载会同步刷新菜单。

## 11. 内置 AI Hub 与权限边界

AI Hub 是随应用签名分发的 API v2 工具，默认启用并显示图标。清单使用 `id: org.lightningtext.ai`、`kind: tool`、`entry: index.html`、`defaultEnabled: true`、`defaultPinned: true`、`permissions: []`。安装 ZIP、复制清单或声明同名 ID 都不能获得内置权限。公共协议仍为 API v4，已有插件无须修改。

仅启用并打开内置 AI Hub 时，宿主才为它的主页面提供 `LT.ai`。其他插件中该值为 `undefined`，伪造原生请求会收到 `PERMISSION_DENIED`。可在第 1 节的示例工具中用 `LT.log.info(String(typeof LT.ai))` 检查隔离效果。官方源码见 [aihub](https://github.com/liangliangpan/lightning-text/blob/main/plugins/aihub/manifest.json)。

- `LT.ai.request(action, options)` 返回 Promise。`state`、`history` 和 `stats` 返回本地数据，`create`、`send`、`cancel`、`approve` 管理会话与授权。`LT.ai.on(callback)` 订阅消息、状态、用量、授权和可见性变化，返回取消订阅函数。该通道属于内置实现，不接受任意命令或 SQL。
- 工作目录可选 default、当前项目和用户通过 `pickDirectory` 选择的目录。侧栏预览接口 `preview` 按会话目录读取不超过 1 MiB 的 UTF-8 文本，拒绝越界、符号链接和远程 URL。Markdown 转为页面节点，原始 HTML 按文本显示。用户还可以主动选择文件、附加编辑器内容或 Git 差异，在发送前查看和编辑。对比和新建标签都不改写源文档。
- 内置 AI Hub 在完整回复下方调用 `LT.ai.request("insert", {text: "# Hello", preview: true})`，新建未保存的 Markdown 标签页并进入预览。按 Esc 可编辑原文。从 Build 71 起，完整的 Mermaid 代码块使用 `LT.ai.request("insert", {text: "graph LR; A-->B", syntax: "Mermaid", preview: true})` 打开图表预览，正文只含图表源码。其他代码块省略 `preview`，直接进入编辑模式。文本超过 2 MiB 时返回 `REQUEST_TOO_LARGE`。该选项无需新增权限。
- AI Hub、Markdown 和独立 Mermaid 预览共用随应用签名的离线 Mermaid 13。用 `mermaid` 围栏包裹 `graph LR; A-->B`，或在 `svg` 围栏中放入 `<svg width="20" height="20"><circle cx="10" cy="10" r="8"/></svg>`。也支持直接嵌入 SVG 和仅包含 SVG 的 XML、HTML 或无语言代码块。流式回复在段落完成后渲染。图形以图片显示，Mermaid 限 50,000 个 UTF-16 单元，输入 SVG 限 1,048,576 个单元。超限或语法错误时保留源码。渲染接口仅供内置页面使用，不增加公共 API 或第三方权限。
- 工作目录约束用于 AI Hub 的预览和会话选择。外部 CLI 按自身配置执行，可能联网和访问文件。只在可信目录使用，逐项检查代理提出的授权。Codex 使用 app-server，DeepSeek Harness、DSH Desktop、Qoder 和 Antigravity 使用 ACP。登录与额度由各 CLI 管理。
- 历史、会话标识、工作目录、分组、已建会话草稿和模型选项存入 `~/.lightning-text/aihub/workspace.sqlite3`。本地数据库未加密。删除会话仅清理本地副本。单条发送与草稿上限 512 KiB，最多同时处理 8 个请求回合。首次打开会话默认读取最近 60 条记录。Build 70 起，每次点击「加载更早的消息」向本机或远程主机请求最多 200 条，`before` 不含当前最早记录。本机每页文本上限 768 KiB，长消息和远端限制可能使实际条数更少。
- 失败时请求会拒绝并返回错误，例如 `AI_DIRECTORY_REQUIRED`（目录无效）、`AI_PROVIDER_UNAVAILABLE`（CLI 不可用）、`AI_BUSY`（忙）、`AI_PERMISSION_EXPIRED`（审批失效）、`AI_LIMIT`（超限）或 `AI_STORAGE_ERROR`（本地存储错误）。停用插件会断开当前客户端，未完成的请求可收到 `SERVICE_CLOSED`。

### 11.1 AI Hub 1.2 的私有接口

目录为 `plugins/aihub`，名称和标签标题均为 AI Hub。沿用原 ID 以保留启用和固定状态。首次启动助手时，如果目标数据库不存在，将从同级 `ai/workspace.sqlite3` 导入一致快照，保留旧库。以下操作仅适用于已启用且随应用签名的内置工具，第三方插件权限不变。

- `state` 和 `stats` 的 `providers` 仅列出可在本机找到的 CLI。`antigravity` 先检查 `~/Applications` 和 `/Applications` 下 Antigravity、Antigravity IDE 和 Gemini 应用包内的 `agy`，找不到时再从 PATH 中的绝对路径和 `~/.local/bin`、`~/.gemini/bin` 等位置查找环境中的 `agy`，跳过指向旧版编辑器启动器的链接。检查可执行文件路径时不会启动或安装 CLI。需要连接时运行 [`agy acp`](https://antigravity.google/docs/cli/acp/)。卸载后仍可读历史，`history` 可能不含 `provider` 字段。对此智能体调用 `create` 返回 `AI_PROVIDER_UNAVAILABLE`。
- 用户点击「连接 Antigravity」后，`antigravityLogin` 在独立 ACP 连接上检查 `authMethods`，仅在支持时使用 `authenticate` 的 `oauth-personal`。不传入聊天内容、工作目录或记忆。页面读取 `providers[].signingIn` 并接收 `{type:"antigravityLogin",success:true|false}`。重复请求或正在执行该智能体的任务时返回 `AI_BUSY`。授权失败或超时不会自动重发消息。已有 CLI 凭据可直接复用。模型、思考强度和模式按会话返回的配置提供。第三方 SDK 和权限保持不变。
- 用户点击「连接 Qoder」后，`qoderLogin` 由本机 Qoder CLI 打开浏览器。状态在 `providers[].signingIn` 中，结束事件为 `{type:"qoderLogin",success:true|false}`。重复请求返回 `AI_BUSY`，找不到 CLI 返回 `AI_PROVIDER_UNAVAILABLE`。授权不授予模型额度，页面不接收登录凭证。
- `memoryTree` 返回配置根目录、直接子文档名和被引用的文件名（`root`、`children`、`linked`）。`readMemory` 与 `openMemory` 用 `key` 指定 `Agents.md` 或 `memory/writing.md`，分别读取 UTF-8 正文和在编辑器中打开。只接受本用户的单链接普通文件，拒绝符号链接、子路径穿越和远程地址。索引和单篇文档各限 64 KiB。
- 每轮附带 AI Hub 身份、管理规则、主索引和参考目录绝对路径。Codex 在创建或恢复线程时接收开发者指令，Qoder 桌面内置 CLI 追加系统指令。标准 ACP 把规则放在用户正文前的独立文本块。每轮单独传入最新索引数据。详细资料可由智能体在已有权限内按需读取，或用独立的 `@memory/writing.md` 指定，显式引用总计限 64 KiB。注入内容不自动写入 SQLite 聊天记录或导出，但 CLI 及模型服务可能留存。文档内容不赋予工具权限。
- 仅当用户明确要求更新全局记忆时，智能体按现有权限先直接编辑 AI Hub 记忆，再按相同规则更新当前 Harness 自身的用户级全局记忆。少于 60 字的记忆追加到主文件。60 字及以上的记忆按主题新建或复用 Markdown 文档，在主文件中写明相对链接和适用场景。智能体应分别核实结果，说明不支持或无权限的部分。该指令不增加插件权限。
- 无法直接编辑 AI Hub 时，仍可用带标签的 Markdown 围栏提出修改。`aihub-memory` 追加简短偏好。`aihub-note` 的首行如 `[写作](memory/writing.md)`，后续正文追加到该文档，新主题自动加入索引。`aihub-forget` 精确匹配并移除索引中的唯一一行。文档名建议使用小写英文字母、数字、连字符和下划线，首字符为字母或数字，主名最长 64 字符，扩展名为 `.md`。
- `saveMemory` 接受 `{kind,text}`，其中 `kind` 为 `memory`、`note` 或 `forget`。文档建议上限 16 KiB，其余 4 KiB。宿主显示原生确认框，取消返回空对象，成功返回 `{saved:true}`，重复内容返回 `{saved:false}`。有未保存的记忆改动时返回 `MEMORY_CONFLICT`。格式错误返回 `AI_INVALID_REQUEST`，文件不安全、编码错误或超限返回 `AI_MEMORY_ERROR`。
- 打开、刷新、保存或发送时检查索引。移除最后一个引用后，仅将身份未变、曾被跟踪的对应文档移至系统废纸篓。索引缺失时不执行批量清理。可在「全局记忆」中用铅笔编辑主文件，保存一条相对链接后刷新，再点开该文档并用 **@** 引用。
- 会话执行或等待授权时显示旋转图标，未读结果显示圆点。会话字段 `unread` 为最后一条未读消息的序号，已读时为零。页面显示结果后调用 `markRead`，传入 `{id,through}`。旧的已读通知、翻页和导出均不会清除新回复的未读状态。

同一窗口只保留一个 AI Hub 标签。相同用户和配置目录下的多个 LightningText 进程通过本机 Unix 域套接字连接同一助手。文件锁覆盖助手的整个生命周期。请求按连接返回，会话事件在各个客户端同步。关闭标签不会取消执行中或等待授权的回合。新标签会优先恢复本窗口上次使用的活动会话，其次是等待授权或其他运行中的会话。默认情况下，所有客户端断开、任务结束且手机共享停止后，助手和受管 CLI 自动退出。第三方插件没有套接字或新的 SDK 权限。

### 11.2 AI Hub 1.4 协作接口

仅限随应用签名的 `org.lightningtext.ai`。清单继续使用 API 2、`permissions: []` 和 `defaultEnabled: true`，不向第三方插件公开 `LT.ai` 或后台连接。新会话默认关闭协作，升级保留已有会话的协作设置。SQLite 在原库内增加智能体、限制、任务快照与会话关联，子会话默认不出现在主列表。

- 页面通过 `LT.ai.request` 调用 `agentList`、`agentSave`、`agentDelete`、`agentLimits`。保存字段为可选的 `id`、唯一的 `name`、`description`、`prompt`、`provider`、`model`、`effort`、`access`（`read-only`、`workspace-write` 或 `full-access`）和 `enabled`。新建本机角色默认使用 `full-access`，编辑时省略权限则保留原值。模型、强度和 Prompt 可为空字符串。构建号 46 默认使用 `{parallel:6,global:8,perTurn:16,timeout:900}`。`agentLimits` 接收正整数，上限分别为 8、12、32、7200（超时单位为秒）。保留已保存的限制，8 个主会话名额单独计数。
- 同一主会话下的完全访问子任务可在同一目录并行，请分配不同文件。其他写入任务遇到目录重叠时串行。`taskList` 和 AI Hub CLI（`run --async`、`tasks`、`status`）的排队任务可返回 `queueReason`，取值为 `parallel`（会话并发）、`global`（全局并发）、`workspace`（目录写入冲突）、`stopping`（等待停止）。旧客户端可忽略该字段。清单 API 和权限不变。
- `create` 可带 `agents` ID 数组。`team` 用 `{id,agents}` 更新会话，两类列表都为空时禁止新委派。`agentRun` 用 `{id,agents,query}` 提交用户确认的任务，返回 `ids`。`taskList` 按父会话 ID 返回最近 512 项。按子会话 ID 使用 `history`、`approve`、`cancel` 或 `promoteTask`。新增 `agents`、`task`、`taskFinished` 事件，沿用消息和授权事件。进程异常终止时，重启将未完成任务标记为中断，不重发。
- 可在设置中建立 `Review` 角色，选择工作目录后输入 `/Review 审查改动`，确认后在右侧查看结果。勾选协作后，主智能体可在获准执行命令的环境中运行 `aihub run Review '审查改动'`。支持 `--stdin`、`--async`、`--timeout`、`--json`，`--cwd` 必须指向当前工作目录。`agents`、`tasks` 列出允许范围，`status ID`、`wait ID`、`result ID`、`cancel ID` 操作本会话任务。CLI 不安装到系统 PATH，普通终端没有会话授权。
- 仅持有当前主进程会话凭据的活动轮次可调用受限接口。Codex 新线程支持动态工具，旧线程按需连接本地标准输入输出适配器。ACP 通过上下文块携带协作指令。任务接收角色 Prompt、任务内容、工作目录及全局记忆，可能跨服务商耗费额度。只读保护约束子进程在本地工作目录的直接写入，不承诺隔离外部服务。无权委派返回 `AI_COLLAB_DENIED`，重名返回 `AI_AGENT_EXISTS`，等待超时返回 `AI_TIMEOUT`。队列与每轮上限沿用 `AI_LIMIT`。

### 11.3 临时智能体与续聊

从构建号 28 起，AI Hub 默认启用并固定图标。流程图和脑图均使用 `defaultEnabled: true`、`defaultPinned: false`。已保存的显式偏好优先。主应用按需启动 AI Hub，公共 SDK、插件权限与第三方接口保持不变。

- `create` 和 `team` 可在 `agents` 数组之外传入 `temporary` 和 `access`。例如在已安装 DSH 的配置中使用 `{id, agents:[], temporary:[{provider:"dsh",model:"",effort:""}], access:"read-only"}`。空字符串跟随默认值，显式组合必须可用。每个 Harness 的每个模型仅选一种强度，最多选择 64 个临时组合。临时组合不写入预定义角色。权限还可选 `workspace-write`。从构建号 45 起，省略权限时，新草稿和完全访问的主会话默认为 `full-access`，其余主会话默认为 `read-only`。CLI 和内置工具使用已确认的角色或团队权限，续接须匹配原有授权。仅当所有已选提供方均返回 `fullAccessMode` 时，才可显式使用 `full-access`，允许在工作区外写入及免确认执行命令。
- `team` 的空 `id` 仅保存草稿选择偏好。`agentList.recent` 供下次打开面板时确认。`taskList` 同时返回当前 `team` 和 `temporary`。临时编号如 `t1` 仅在主会话内有效。取消授权会阻止新任务。模型消失或强度不可用时返回 `AI_PROVIDER_UNAVAILABLE`。
- 在已授权的主会话内运行 `aihub agents` 查看可用项。选择 DSH 默认模型后，可使用 `aihub run --harness dsh --title '审查' --json '检查改动'`。显式组合加上 `--model ID --effort LEVEL`，也可直接用 `aihub run --temp t1 '检查改动'`。角色名、编号、完整组合与续聊参数互斥，不能通过命令覆盖权限。错误组合或越权返回 `AI_COLLAB_DENIED`，冲突参数返回用法错误或 `AI_INVALID_REQUEST`。
- 同步与异步调用都返回每轮的 `taskId` 和跨轮稳定的 `sessionId`。通过 `tasks` 或 `status ID` 找回编号，再运行 `aihub run --resume-session-id SESSION_ID '按刚才的建议修改'`。也支持 `--resumeSessionId`。内置工具使用 `{op:"run",resumeSessionId:"SESSION_ID",query:"继续修改"}`。仅允许同一主会话、同一工作目录、原角色与授权配置恢复。上一轮仍在执行时返回 `AI_BUSY`，不支持恢复时返回 `AI_RESUME_UNAVAILABLE`。历史任务独立保留，仅最近一轮可以移为独立会话。移出后主会话失去续聊权。

### 11.4 AI Hub 1.5 标签恢复、运行模式与流式输出

私有接口沿用 API 2 清单、权限与第三方访问限制。窗口恢复只记录 AI Hub 标签和本地会话 ID。ID 为空时显示新对话，停用插件时跳过该标签。恢复历史不会重新发送请求。

- `state` 和 `stats` 的 `chatModes` 列出主会话模式。完全访问使用 `mode: "full-access"`，空字符串使用智能体默认模式。子任务权限继续按上节单独配置。
- Codex 使用 `danger-full-access` 和 `never`。Qoder 需返回 `yolo` 等对应的 ACP 模式。DSH 仅在当前进程设置 `DSH_PERMISSION_MODE`。Antigravity 使用 `agy acp --dangerously-skip-permissions`。变更进程启动权限时需要恢复原生会话。无法续聊或应用模式时会报错。不会修改 CLI 的持久配置。
- 在可信目录中让智能体列出文件并总结。每条 `message` 替换相同序号的内容。除正文和工具记录外，还可收到 `commentary`、`summary` 和 `plan` 角色。临时 `activity` 事件包含阶段和输出字节数。重连时 `history` 可包含 `activity` 和 `activeSeq`。只使用公开摘要，不保存原始推理和命令输出。

### 11.5 AI Hub 1.6 工作目录、置顶和对话分支

沿用 API 2 清单、SDK 和权限。以下字段和操作仅限内置 AI Hub，不向第三方插件开放。

- 新建对话时，目录菜单首项为 `default`。私有 `state.defaultDirectory` 返回 `~/Documents/aihub/` 的绝对路径。`create` 省略 `cwd` 时使用此目录，首次使用时才创建。目录不可用时返回 `AI_DEFAULT_DIRECTORY`，可在菜单中另选目录。已有会话的 `cwd` 保持不变。
- 置顶后，同一会话 ID 同时出现在顶部和原工作区或分组中。折叠分组不影响顶部入口，取消置顶只移除顶部入口。内置 AI Hub 可用 `LT.ai.request('movePin',{_host:active,id,target,after:false})` 将置顶的 `id` 移至同一 Host 的已置顶 `target` 之前，传 `after:true` 移到之后。成功返回 `{}`。`state.sessions` 中的可选 `pinRank` 从 0 开始，数值小的排在前面。顺序按 Host 保存在本机，拖动不改变分组、最近会话或更新时间。参数无效或两 ID 相同返回 `AI_INVALID_REQUEST`，缺失置顶项返回 `AI_NOT_FOUND`，Host 切换或掉线时返回 `AI_HOST_CHANGED` 或 `AI_HOST_OFFLINE`。旧版无排序字段时沿用原顺序，第三方插件权限不变。
- 向智能体提问两次，在第一条已完成回复下点击「从此处分支对话」。新会话只显示截至该回复的历史，点击分支来源可以返回。成功完成时，`done.forkableSeq` 标记可分支的最终回复，历史记录中对应消息含 `forkable`。调用 `fork` 并传入 `{id,seq,title}`，返回 `{id,resetAccess}`。无效的分支点返回 `AI_INVALID_REQUEST`。新会话的 `forkSource` 和 `forkSeq` 分别表示来源会话和分支内的本地分界序号。
- 分支保留目录、分组、智能体、模型和思考强度，旧记录采用原会话最后保存的配置。分支继承原会话当前的完全访问设置，协作授权仍需单独选择。创建分支不发送请求。首次续聊时，Codex 优先使用经校验的原生分支，无法验证分界或使用其他智能体时，在新会话中将此前记录作为引用上下文提供。引用超过 16 MiB 时返回 `AI_BRANCH_TOO_LARGE`，本地历史仍可查看。
- 点击「资源与额度」标题或箭头可切换紧凑视图。内置 AI Hub 通过 `LT.ai.request('usageCollapsed',{collapsed:true})` 保存本机布局，`recall` 返回 `usageCollapsed`。默认展开。无效参数返回 `AI_INVALID_REQUEST`。折叠时显示最少的有效剩余额度，缺失时显示短横线。
- 拖动侧栏或预览面板的分隔线，松开后通过私有操作 `paneWidth` 保存 `{pane,width}`。仅接受 `sidebar` 或 `preview`，宽度为 0 到 65535 的整数，0 恢复默认值。非法参数返回 `AI_INVALID_REQUEST`。`recall.paneWidths` 返回保存的宽度，配置保存在本机应用偏好中。
- 悬停智能体可查看 CPU 使用率、驻留内存和已上报的额度详情。进度条显示 `quotas[].remaining`，重置时间使用本地时间。
- 从构建号 45 起，`LT.ai.request('stats',{refresh:true})` 在本机手动刷新时清空安装路径和归档检测缓存，返回已检测的提供方和 `rescanned:true`，并异步探测模型。旧服务可能不返回该字段。远端刷新沿用所选主机的列表。清单和权限不变。
- `dsh` 依次查找用户和系统应用目录下 DeepSeek Harness.app 的内置命令及全局 `dsh`。续接会话时采用同一规则，不回退到 DSH Desktop。`dsh-desktop` 单独检测 DSH Desktop.app 内置命令或带有 `@deepseek-ai/dsh/lib/bin.js` 的 Electron 运行时，使用该产品的 `~/Library/Application Support/dsh-desktop/harness/`。两者独立保存模型默认值，共用 DSH 的启动参数、提问和压缩事件。可在 `create` 中使用 `{provider:"dsh-desktop",cwd:directory}`，其中 `directory` 为已登记目录。未安装时不列出，创建会话返回 `AI_PROVIDER_UNAVAILABLE`。
- 点击回复中的本地文档链接时，私有 `openDocument` 接受 `{id,path,preferPanel}`。Markdown 默认在 LightningText 窗口中预览，按 Option 点击可在工作目录内使用右侧预览。HTML 交给系统默认浏览器。其他本地文件在目录内沿用 `preview`，目录外由原生窗口打开。独立打开仅返回 `{opened:true}`，不向页面返回文件内容。远程地址和无效目标返回 `PERMISSION_DENIED` 或 `READ_FAILED`，启动失败返回 `OPEN_FAILED`。原有读取、附加上下文与对比权限保持不变。
- 从构建号 31 起，新建主会话预选 `defaultChatMode`。省略 `create.mode` 时使用 `full-access`，可无需逐次确认执行命令、联网和跨目录写入。明确传入空字符串可选用智能体默认模式。现有会话、分支和子任务均不自动提权。Qoder 未提供兼容模式时停止发送并显示原因。
- 仅内置 AI Hub 的 `LT.ai.fonts` 提供只读的 `{editor,ui}`。界面字号或编辑器字号变化时，`LT.ai.on` 收到 `{type:"fonts",fonts}`。输入框中按 ⌘+、⌘− 或 ⌘0 可调用原生字号命令。私有 `adjustFont` 仅接受当前 AI Hub 的 `step` 参数 `larger`、`smaller` 或 `reset`，非法值返回 `AI_INVALID_REQUEST`。第三方插件权限不变。

### 11.6 AI Hub 1.7 模型发现与账号状态

以下私有操作仅供内置 AI Hub 使用。清单、公共 SDK 和第三方插件权限保持不变。

- 打开 AI Hub，无需发送消息。页面先显示缓存选项，随后调用 `LT.ai.request('stats',{refresh:true,automatic:true})`。手动刷新时省略 `automatic`。普通 `stats` 只读状态。收到 `state` 事件后重新读取 `providers`。`discovering` 为真表示正在等待新列表。查询失败或返回空列表时保留缓存。部分 CLI 只返回 `currentModel`。
- Codex 使用 `model/list`。其余已安装的 CLI 可能需要在空临时目录中[创建 ACP 会话](https://agentclientprotocol.com/protocol/session-setup)，可能在原生工具中留下空会话。查询时 AI Hub 不发送提示词、记忆、工具授权或登录请求，也不在本地数据库中创建对话。DSH 合并桌面版中受支持的自定义模型和 ACP 返回的模型。
- Qoder 和 Antigravity 的 `checkingLogin` 表示正在检查登录状态。`signedIn` 未提供时表示状态未知。账号资料不会传给页面。登录成功后重新读取模型，认证失败时恢复连接按钮。
- 打开 AI Hub 并选择 Antigravity。授权、创建 ACP 会话、对话或额度查询成功后，`signedIn` 为真，连接按钮隐藏。收到 ACP 的 `Authentication required`（`-32000`）时恢复按钮。单纯的额度查询失败不会清除登录状态。重新启动后台服务后，通过已有的发现请求重新确认登录，无需保存凭证或额外的轮询。
- [Antigravity CLI 1.5.22 及以上版本](https://antigravity.google/docs/cli/reference/) 支持 `agy usage --json`。额度窗口含 `label`、剩余百分比 `remaining` 及可选的重置时间 `reset`（Unix 秒）。版本不支持、数据无效或未提供剩余比例时不显示对应进度条。额度信息不写入数据库。

### 11.7 AI Hub 1.8 运行中追加指令

仅内置 AI Hub 的私有通道支持此操作，公共 SDK 和插件权限保持不变。

- 在主会话中发出一项任务，智能体工作时输入补充要求并按回车。例如先让它列出三种方案，再追加“只保留离线方案”。Shift + 回车换行，方形停止按钮保留未发送的草稿。等待授权时请先处理请求。
- 页面调用 `LT.ai.request('send', {id, text, steer: true})`，可同普通消息传入 `typed` 标明附件前的手写内容。服务接受后将用户消息写入历史，返回成功表示本地已接收。后续事件继续使用原会话 ID，投递失败会显示错误。未传 `steer` 的重叠发送仍返回 `AI_BUSY`。
- 初始化中的消息会随首条请求发出。Codex 使用 `turn/steer` 并核对轮次 ID。声明 `_meta.steering.supported` 的 ACP 智能体使用 `_session/steering`。普通 ACP 会先取消当前回复，收到结束确认后在同一原生会话继续，可能中断工具执行。若发送时本轮已经完成，则按普通消息处理。
- 追加不会切换模型、工作目录、授权策略或协作范围。单条上限 512 KiB，每个会话最多待投递 8 条、合计 2 MiB，超过限制返回 `AI_LIMIT`。等待授权或正在停止时返回 `AI_BUSY`。子任务拒绝主会话追加操作，返回 `AI_COLLAB_DENIED`。

### 11.8 AI Hub 1.8 模型菜单与附件

- 新会话的模型菜单读取 `state.providers`，展示来源图标、名称和模型。搜索会覆盖所有可用来源，已绑定会话只显示原智能体的模型。界面更新不改变公共 SDK、清单或插件权限。
- 点击输入栏的 **+**，在系统窗口中多选文件。仅内置 AI Hub 可调用 `LT.ai.request('pickAttachments')`。取消返回空对象。成功返回的 `files` 每项含 `name`、`kind`、`text`。小型 UTF-8 文件用 `text` 类别，超过 480 KiB 的文本和其他二进制文件用 `path` 类别。可解码的图片用 `image` 类别，包含本地路径及缩放后的 `mimeType` 和 Base64 `data`。大于 24 MiB 或 6400 万像素的图片只发送路径。
- 普通发送和运行中追加的 `send` 都接受可选的 `images: [{mimeType, data}]`，支持 PNG 和 JPEG。Codex 接收图片数据 URL，ACP 仅在协商出 `promptCapabilities.image` 时收到图片块。图片路径随正文发送，历史、导出、重试和恢复的草稿只保留文字。可通过 `providers[].images` 查看协议能力，具体模型可能另有限制。
- 每次最多选择 8 个文件，每条消息正文最多 512 KiB，图片编码合计最多 2 MiB。选择超限返回 `ATTACHMENT_LIMIT`，读取失败返回 `READ_FAILED`。无效图片参数或超限请求返回 `AI_INVALID_REQUEST`、`AI_LIMIT` 或 `REQUEST_TOO_LARGE`。

### 11.9 AI Hub 1.9 交互提问与消息时间

以下操作仅供内置 AI Hub 使用，公共 SDK、清单字段和插件权限保持不变。

- 对话或子任务中的 `permission` 事件和历史查询结果可包含 `permission.kind === 'question'`。以 Codex 的 Green 选项为例，可调用 `LT.ai.request('answer',{id, requestId:permission.id, decision:'accept', values:[['Green','']]})`。每题依次传入选项标签和补充说明。自定义回答时将标签留空，填写说明。没有 RPC 编号的后续问题通过原会话的新消息或追加指令回答。
- ACP 和 MCP 表单按字段顺序传入字符串数组，选填项可传空数组。服务端校验并转换布尔值、数字和数组。Antigravity 的交互选择使用原选项 ID。传入 `cancel` 跳过问题，表单还可用 `decline` 拒绝。工具授权仍走 `approve`。不支持 URL 表单。问题已处理、取消或服务退出后，请求失效。
- 在运行中的 DeepSeek Harness 或 DSH Desktop 任务里，智能体有权执行命令时可调用 `aihub ask '选择颜色？' 绿色 蓝色 --json`。省略选项可自由填写。该本地命令不授予委派权限，请勿用于凭据或工具授权。如果无法执行命令，仍可在对话里直接提问。
- 过期、重复或类型不匹配的请求返回 `AI_PERMISSION_EXPIRED`。字段无效返回 `AI_INVALID_REQUEST`。回答超过 64 KiB 返回 `AI_LIMIT`。本地命令忙碌或未授权可返回 `AI_BUSY` 或 `AI_COLLAB_DENIED`。
- 用户消息的 `sentAt` 为 Unix 时间戳（秒）。完成回复的 `done.timing` 可包含 `seq`、`sentAt` 和耗时 `elapsed`（秒）。查询历史和创建分支时保留这些可选值。中途追加指令沿用本轮计时。旧记录缺失的值不返回。

### 11.10 AI Hub 1.10 按模型选择 Qoder 思考强度

仅内置 AI Hub 使用此扩展。API 2 清单、公共 SDK 和插件权限保持不变。

- 在模型菜单中选择 Qoder 的 **Ultimate**。若 `qoderModelFlag` 为真，页面可按需调用 `LT.ai.request('stats',{qoderModel:'ultimate'})`。模型必须在当前 Qoder 的 `models` 中，错误的模型名返回 `AI_INVALID_REQUEST`。返回的 `deferred` 为真表示本次未安排新的查询，例如已有查询在运行。
- 收到 `state` 事件后重新读取 `providers`。默认模型为 `preferredModel`。按模型 ID 从 `modelEfforts` 读取思考强度，空数组表示该模型未提供档位。查询可能在 Qoder 留下空会话，过程中不发送聊天内容。
- 支持 `--model` 的 Qoder CLI 仅为当前会话指定模型。更换模型时恢复原会话，发送前通过 ACP 设置所选强度。若 CLI 报告的档位不符，停止发送并提示刷新模型。

### 11.11 AI Hub 网页链接

点击回复中的 `[示例](https://example.org/guide?q=1#intro)` 或聚焦后按回车，AI Hub 通过第 3.2 节的公共接口打开链接。旧的 `LT.ai.request('openWebLink',{url})` 仍仅供内置 AI Hub 兼容使用。`preview` 和 `openDocument` 仍只处理本地文件。代码、远程图片和原始 HTML 保持为文本。

### 11.12 AI Hub 后台服务与自动睡眠

仅内置 AI Hub 可调用这些私有操作。API 2 清单、公共 SDK 和第三方权限不变。

- 在「AI Hub → 设置 → 后台服务」选择「执行任务或开启手机共享时」，页面发送 `LT.ai.request('serviceSettings',{sleepMode:'sharing'})`。传入空对象读取当前值。支持 `off`（默认）、`tasks`（执行任务）、`sharing`（执行任务或手机共享开启，包括等待重连）、`always`（服务运行期间）。`acOnly` 为布尔值，默认开启。使用电池、备用电源或无法确认供电状态时，开启此限制的服务允许系统自动睡眠。
- 独立发送 `{keepAlive:true}` 可让服务随应用启动并在应用退出后继续运行。默认关闭。防睡眠策略不会自行启动服务。后台常驻关闭时，最后一个客户端断开、手机共享停止且任务结束后，服务自动退出。
- 返回 `{keepAlive,sleepMode,acOnly,sleepStatus}`，变更事件另带 `type:'serviceSettings'`。`sleepStatus` 为 `idle`、`active`、`battery` 或 `error`。仅 `active` 表示服务已请求阻止空闲睡眠，屏幕仍可关闭或锁定。策略值无效或同一请求混合修改常驻和电源策略时返回 `AI_INVALID_REQUEST`，写入失败可返回 `AI_STORAGE_ERROR`。旧服务未提供 `sleepMode` 时页面禁用该选项。
- 本机「后台服务 → Paseo Server」通过 `LT.ai.request('remoteStatus',{publicOnly:true})` 读取状态。响应不含配对码、链接或密码。`autoResume` 表示是否随应用或 AI Hub 重启恢复，`restoring` 表示正在读取凭据。收到 `remote` 事件时重新读取。服务启动后不会因手机空闲而停止。
- `remoteStatus` 新增 `devices` 数组，与 `connections` 对应，每条已认证连接一行。服务端提供 `authMethod`（`password`）、`access`（`restricted` 或 `full-access`）和 `connectedAt`（Unix 秒）。可选的 `name`、`platform`、`deviceModel`、`osName`、`osVersion`、`clientType`、`appKind`、`appVersion`、`browserName` 是客户端自报文本，仅用于显示。收到 `remote` 事件时重新请求公开状态。旧后台可能只返回数量。设备列表仅存内存，无需新权限。
- 首次启动需在「手机配对」确认权限。`remoteStart` 使用 `{scope:'allProjects',fullAccess:false,remember:true}` 可记住受限配对。页面默认勾选记住配对，临时配对不跨进程保存。`remoteStop` 立即断开手机、取消恢复并禁用自动启动，保留配对和常驻偏好。
- 停止后，若 `savedFullAccess` 是布尔值，可用 `{scope:'allProjects',resumeSaved:true,fullAccess:savedFullAccess,publicOnly:true}` 调用 `remoteStart` 复用原权限。权限不符返回 `AI_INVALID_REQUEST`，凭据缺失或损坏返回 `AI_PAIRING_MISSING` 或 `AI_PAIRING_INVALID`。并发修改可能返回 `AI_BUSY`。旧版无此字段时，请通过「手机配对」启动。`remoteForget` 仍需在停止后按对应权限单独确认。

### 11.13 AI Hub 1.11 主智能体和 Paseo Host

以下操作仅限内置 AI Hub。API 2 清单和第三方权限保持不变。旧版后台不支持 Host 切换，升级时需一起重启后台。

- 在「设置 → 智能体管理」创建角色，点击角色旁的加号，或在输入框下方选择主智能体。`agentSave` 接受 `profileMode`，`create` 接受 `leadAgent` 和可选的 `profileRevision`。已有会话保留 `profileName` 和创建时的角色指令。角色指令不随历史返回。允许 Full Access 的共享支持双向同步已启用的 Paseo Agent Profiles。
- `LT.ai.request('hostList',{})` 返回 `{active,hosts}`，变动事件为 `{type:'hosts',active,hosts}`。每项含 `id,name,status,connected,latencyMs` 和可选错误码。状态为 `connected`、`connecting`、`offline` 或 `auth`。未连接时延迟为空。本机 ID 为 `local`。
- AI Hub 1.13 的快捷菜单使用同一份 Host 列表和 `hostSwitch` 操作，只展示本机及在线可用的主机。内置页面的 `remember` 用 `_host` 和 `id` 更新本机的上次会话选择。`recall` 返回可选的 `lastChats`，按 Host ID 映射到会话 ID，空字符串表示未选择。该映射不含消息、草稿或凭据，移除主机时一并清除对应项。恢复时仅打开目标主机仍列出的会话。旧版本未提供映射时沿用页面内的会话记录。
- 从构建号 42 起，远端 `providers[].defaultChatMode` 优先选择该 Host 明确提供的完全访问模式。此时 `fullAccessMode` 是服务端原生模式 ID（例如 `full-access` 或 `bypassPermissions`）。远端新会话省略 `create.mode` 时优先沿用角色的显式模式，否则使用可用的完全访问模式。明确的模式选择优先。无此权限的主机沿用其默认值。现有会话不会自动提权。
- 每台主机以未归档主会话为单位，依次判断 `asking`、待授权或排队、执行中或活动子任务、`unread`，每个会话只计一次。`asking` 表示有可回答的问题，工具审批不会设置此标记。搜索时可请求 `state` 并传入 `{query:"release",includeActivity:true}`，可选的 `taskSessions` 提供未经过搜索筛选的任务摘要，不含提问和消息正文。没有此字段时使用 `sessions`。
- 会话行和任务菜单根据会话自己的 `provider` 显示图标。`teamed` 非零或有活动子任务时显示团队图标。AI Hub 通过 Paseo 快照的可选 `labels["lightningtext.team"]` 传递字符串 `"true"`，不需要传递团队配置。未提供该标记的服务器沿用 Harness 图标。
- 例如使用 `hostAdd` 和 `{name:'Demo',address:'ws://127.0.0.1:6767'}` 登记本机上的 Paseo 服务，按需传入 `password`。支持受保护的 v2 配对链接、二维码文字、WSS 及回环 WS。连接信息保存在用户私有文件中，未加密，列表和事件不含地址和密码。最多登记 16 个远端。`hostEdit` 另传 `id` 并重新输入连接信息。`hostRename` 接受 `{id,name}`。`hostReconnect`、`hostDelete`、`hostSwitch` 接受 `{id}`。只能选择已连接项，移除前须先切换到其他项。
- 切换后给 `state`、`history`、`create`、`send`、`agentList` 等操作传入 `_host:active`。远端会话事件带相同字段。旧请求省略该字段时仍使用本机。远端新增项目用 `addDirectory` 和 `{_host:active,path:'/srv/project'}`，本机仍使用 `pickDirectory`。远端配置、历史和记忆由目标服务管理。远端无法访问本机文件接口。
- 配对密码缺失返回 `AI_HOST_PASSWORD_REQUIRED`，密码不匹配返回 `AI_HOST_AUTH`。发送密码前 WebSocket 握手被拒绝（HTTP 401/403）返回 `AI_HOST_UPGRADE_REJECTED`。其他连接错误包括 `AI_HOST_ADDRESS`、`AI_HOST_SECURITY` 和 `AI_HOST_PROTOCOL`。重名或重复地址返回 `AI_HOST_DUPLICATE`，无效名称返回 `AI_HOST_NAME`。其他错误包括 `AI_HOST_ACTIVE`、`AI_HOST_OFFLINE`、`AI_HOST_TIMEOUT`、`AI_HOST_CHANGED`、`AI_HOST_PROFILE_CHANGED`、`AI_HOST_UNSUPPORTED`、`AI_LIMIT` 和 `AI_STORAGE_ERROR`。掉线时暂停发送，不自动重发。

### 11.14 AI Hub 定时任务

- 在内置 AI Hub 的「定时任务」页面选择任务。列表调用 `LT.ai.request('schedule',{_host:'local',op:'list'})`，返回 `{schedules}`。远端使用当前 Host ID，沿用第 11.13 节的访问限制。API 2、第三方权限和清单不变。
- `op` 可为 `list`、`inspect`、`logs`、`create`、`update`、`pause`、`resume` 或 `delete`。除列举和创建外均传 `scheduleId`。状态为 `active`、`paused` 或 `completed`。详情和编辑结果的 `schedule` 包含 `runs`，日志返回 `{runs}`，删除返回 `{scheduleId}`。保存、启停和删除可附 `expectedUpdatedAt`。本机在写入时校验，旧版远端先查询再比较。收到 `{type:'schedules'}` 时可刷新列表。
- 创建时传入非空 `prompt` 和 `target`，例如 `{type:'agent',agentId:session.id}`。也可使用 `{type:'new-agent',config:{provider:'codex',cwd:state.defaultDirectory,modeId:'read-only',archiveOnFinish:false}}`。工作目录须已登记。目标类型和已有会话不可更换。修改新会话配置时仅传 `newAgentConfig` 中有变化的字段。
- `cadence` 可取 `{type:'every',everyMs:3600000}` 或 `{type:'cron',expression:'0 9 * * 1-5',timezone:'Asia/Shanghai'}`。间隔至少一分钟，Cron 缺省时区为 UTC。可选 `name`、`maxRuns` 和 RFC 3339 格式的 `expiresAt`。页面使用 `runOnCreate:false`。本机最多保存 100 个任务，每个保留最近 20 条运行记录。
- 联系不到服务器或不支持时不会转到本机。任务错误包括 `AI_SCHEDULE_CADENCE`、`AI_SCHEDULE_TIMEZONE`、`AI_SCHEDULE_TARGET`、`AI_SCHEDULE_EXPIRED`、`AI_SCHEDULE_CONFLICT`、`AI_SCHEDULE_NOT_FOUND` 和 `AI_BUSY`。本机暂停保留当前运行，运行中不能编辑或删除。手机访问需要完全访问共享。

### 11.15 AI Hub 1.12 的 Harness 偏好与压缩状态

仅内置 AI Hub 可调用，清单 API 2、第三方权限和 SDK 保持兼容。使用 `hostList` 返回的当前 Host ID。从构建号 47 起，`hidden:true` 同时隐藏该 Host 用量列表、对话模型选择器和搜索结果中的对应 Harness。Host 仍返回全部已安装的提供方，已绑定的会话沿用原 Harness 和模型。以下示例隐藏第一项 Harness 并保留模型偏好。

```js
const {active} = await LT.ai.request('hostList', {})
const state = await LT.ai.request('state', {_host: active})
const {items, revision} = state.harnessSettings
const first = state.providers[0]
if (first) {
  const old = items[first.id] ?? {model:'', byModel:{}}
  items[first.id] = {...old, hidden:true}
  await LT.ai.request('harnessSettings', {_host:active, revision, items})
}
```

- `items` 按 Harness ID 索引，值为 `{hidden,model,byModel}`，空模型表示跟随 Harness。`byModel` 按模型 ID 保存可选 `effort`、`context` 和 `compact`。后两项只用于本机的明确模型。本机 Codex 接受正整数 Token 数，分别为窗口和自动压缩阈值。ACP 仅接受模型提供的选项值或实际布尔开关。通过 `providers[].modelControls[model]` 查看已上报的选项。
- 本机的明确模型还可按能力指定启动参数。DSH 的 `windowModels` 列出可设置 `windowTokens` 的模型（整数，1024 至 2147483647）。DSH 支持 `autoCompact` 布尔值和整数百分比 `compactPercent`（17 至 99，关闭自动压缩时省略）。例如 `{"windowTokens":400000,"autoCompact":true,"compactPercent":77}`。小窗口或高阈值可能降低输出与摘要预算。
- Qoder 的 `windowTokens` 可填 200000、400000、1000000，以模型和套餐支持为准。Antigravity 的 `compactAt` 接受字符串，例如 `"80%"`、`"400000"`、`"800K"`、`"0.5M"`，需要 agy 1.5.32 或更高版本。百分比为 1 至 100 的整数，Token 数为正整数。
- `windowTokens` 与 `context` 互斥，`autoCompact` 与 `compact` 互斥。优先使用 ACP 已提供的选项。参数只传给对应模型的独立进程，省略则沿用原配置。远端 Host 不接受这些参数。旧版服务可能返回 `AI_INVALID_REQUEST`。权限与清单保持不变。
- 保存时全量替换当前 Host 在本机的偏好，返回更新后的 `{items,revision}` 并发送 `state` 事件。偏好不会上传到远端。并发修改返回 `AI_DEFAULTS_CHANGED`，需重新读取。其他错误包括 `AI_INVALID_REQUEST`、`AI_LIMIT`、`AI_HOST_CHANGED`、`AI_HOST_OFFLINE`、`AI_STORAGE_ERROR`。旧版没有该字段时保留 Harness 默认行为。
- 桌面端在新建普通对话时明确传入模型和思考强度，本机会话保存当前模型的上下文配置快照。压缩事件为 `{type:'compaction',id,active}`。重新进入运行中的对话时，读取 `history` 的可选 `compacting`。结束时清除指示。压缩摘要不进入对话。

### 11.16 AI Hub 1.16 会话交接、任务与诊断

以下接口仅供内置 AI Hub 使用。清单、公共 SDK、权限和第三方插件兼容性不变。升级到 Build 48 时请一并重启旧版后台。本机 `state.continuity` 为 `true` 时支持交接和恢复。旧版缺失该标记时，界面会提示 `AI_RESTART_REQUIRED`。远端缺少与原会话匹配的受限模式且可能提升权限时，交接会提示 `AI_MODE_UNAVAILABLE`。

- 本机对话的 `fork` 保留原会话**当前**的完全访问设置。兼容字段 `resetAccess` 为 `false`。跨 Harness 时另传 `provider`、`model`、`effort` 及审核后的 `handoff` 字符串（最多 512 KiB）。仅复制这段引用，目录和分组保留，目标使用自己的模型配置和全局记忆。创建分支不会发送消息。不可用或隐藏的目标、无法提供完全访问的目标分别返回 `AI_PROVIDER_UNAVAILABLE`、`AI_COLLAB_DENIED`、`AI_FULL_ACCESS_UNAVAILABLE`。在 ACP 协商阶段仍可能因权限不兼容而中止。Paseo 远端改用 `create`，传入目标的原生权限 ID 和 `draft`，草稿只留在本机连接缓存，断开后可能丢失。
- 本机 `history` 传入 `{id,brief:true}`，返回 `{status,native,messages}`，包括任务目标、近期请求、工具结果与计划的有限摘录。可选 `before` 不含边界消息。`send` 携带 `recovery:{through}` 仅在失败或中断状态且最后序号仍匹配时续接。传入 `recovery.context` 改为用这段可编辑摘要启动新线程。过期返回 `AI_RECOVERY_STALE`，原生续接不可用时返回 `AI_RESUME_UNAVAILABLE`。不自动重发，原草稿保持不变。
- 通过 `hostList` 获取主机 ID。调用 `LT.ai.request('hostTasks',{id:'local'})` 或传入在线主机 ID，获得 `{sessions}`。响应只含任务摘要，不切换主机。离线返回 `AI_HOST_OFFLINE`。本机子任务阻塞时，主会话可带 `childRequest`。主会话不在运行且子任务均在排队时返回 `queuedOnly:true`。AI Hub 主机可用 `labels["lightningtext.status"]` 补充 `queued` 或 `interrupted`。接收 `state` 事件时按 `_host` 更新相应主机。切换仍须使用 `hostSwitch`。
- `taskScope` 的 `onlyCurrentHost` 和 `taskNotifications` 的 `enabled` 均为布尔值，默认关闭。`recall` 返回 `onlyCurrentHost` 和 `taskNotifications`。首次开启通知会请求系统权限。拒绝会返回 `AI_NOTIFICATIONS_DENIED`。仅在桌面进程连接时可发通知，不含消息或文件信息。
- 本机 `LT.ai.request('stats',{_host:'local',diagnose:'codex',test:true})` 会尝试刷新指定 CLI 的连接、模型和版本。省略 `test` 读取已有结果。`path`、`bundled` 表示入口和来源，`provider` 可报告 `version`、`probeStatus`、`checkedAt` 和 `quotaAt`（Unix 秒）。运行中或正在登录返回 `AI_BUSY`，安装缺失返回 `AI_PROVIDER_UNAVAILABLE`。远端使用已有的 `stats` 刷新目录，不执行本机 CLI。

### 11.17 AI Hub 1.17 草稿标题

第 3.1 节的投递请求通过窗口内的 `compose` 事件和一次性 `pending` 交接给内置 AI Hub。宿主设置 `newChat: true`。内置页面通过 `remember` 和 `recall` 保存、恢复当前标签的 `draftTitle` 和 `draft`，页面重载时有效。未发送的新草稿不会写入 `lastChats`、会话数据库或退出恢复文件。首次手动发送时，`create` 使用该标题。创建失败保留草稿。第三方插件不能直接调用这些私有操作。

内置 AI Hub 的 `tool` 消息现在可以包含 DeepSeek Harness 和 DSH Desktop 的入参和文本结果预览。它们按调用编号关联，长内容会截断，并以纯文本显示。旧记录仍可阅读。第三方插件不能通过 `aihub.compose` 读取工具预览或对话。

### 11.18 AI Hub 1.18 本地 Token 统计

- 内置 AI Hub 的用量标题旁新增 Token 统计入口，仅本机可用，远端 Host 不显示。页面提供今日、7 天、30 天和全部时间段，可按 Harness 筛选、切换按对话或按模型查看，点击顶部指标打开按 Harness 的分布弹窗，并可导出 CSV。页面不估算或显示费用。API 2 清单、第三方权限和 SDK 保持不变。
- 导出 CSV 使用已有的本机 `export` 操作，额外传入可选的 `filename` 作为保存面板的默认文件名。文件名需为 1 至 80 个字符的普通文件名，不含路径分隔符、冒号或控制字符；省略或无效时仍使用 `Conversation.md`。用户仍可在保存面板中修改路径和文件名，取消时返回 `{}`。
- 页面按需调用 `LT.ai.request('tokenUsage',{range:'7d'})` 读取本机统计。`range` 为 `today`、`7d`、`30d` 或 `all`，默认 `7d`；可选 `harness` 为 `codex`、`dsh` 或 `dsh-desktop`，省略或传空字符串表示全部。无效参数及旧版后台返回 `AI_INVALID_REQUEST`，页面提示刷新。
- 响应包含 `range`、`harness`、`bucket`（`hour`、`day` 或 `week`）、`generatedAt`、`summary`、`previous`、`harnesses`、`buckets`、`harnessSeries`、`conversations`、`models` 和 `unsupported`。`summary`、`buckets`、`conversations`、`models` 均按当前范围和 Harness 筛选；`harnesses` 与 `harnessSeries` 始终按 `codex`、`dsh`、`dsh-desktop` 顺序返回全部三项。`total` 始终等于 `input + output`，`cached` 是 `input` 的子集。`previous` 为上一同长度周期的计数，`all` 或无上期数据时为 `null`。
- `summary` 含 `input`、`cached`、`output`、`total`、`turns`、`sessions`、`calls`；`harnesses` 每项另含 `id` 和 `calls`。`buckets` 每项按本地时间 `key` 聚合，含 `input`、`cached`、`output`、`total` 和 `turns`：`today` 为 24 个整点（`YYYY-MM-DD HH`），`7d`、`30d` 为 7 或 30 个自然日（`YYYY-MM-DD`），`all` 为从最早一周周一到当前周的周一日期，无记录时为空数组。`conversations` 按 `total` 降序最多 200 条，含 `id`、`harness`、`title`、`model`、`updated`、`turns`、`input`、`cached`、`output`、`total`；`models` 最多 200 条，含 `harness`、`model`、`turns`、`sessions`、`input`、`cached`、`output`、`total`、`updated`。
- 仅累计 Codex、DeepSeek Harness 和 DSH Desktop 上报的用量；`unsupported` 固定为 `["qoder","antigravity"]`，页面对两者显示未上报而不是 0。统计写入本机数据库且不依赖会话表，删除或归档会话保留已有统计。旧会话不回溯，1.18 起产生的新用量才开始累计。
- 统计响应和页面仅在本机可用，远端 Host 不转发此操作。本机 Antigravity 启动时优先使用已安装 Antigravity App 内的 `agy`，其次 `PATH` 中的 `agy`，最后才使用 `~/.gemini/bin/agy`。从图形界面启动且缺少代理环境变量时，AI Hub 会解析系统 PAC 并为 `agy` 传入代理。

### 11.19 AI Hub 1.19 Antigravity Token 统计

本地 Antigravity 的 Token 用量纳入既有统计页面。API 2 清单、第三方权限和 SDK 保持不变；当前清单版本为 `1.19.0`，没有新增清单字段或权限。

```js
const {summary, unsupported} = await LT.ai.request('tokenUsage', {range:'7d', harness:'antigravity'})
if (unsupported.includes('qoder')) {
  // Qoder 当前没有逐轮明细。
}
```

- `tokenUsage` 的 `harness` 额外接受 `antigravity`。`harnesses` 与 `harnessSeries` 始终按 `codex`、`dsh`、`dsh-desktop`、`antigravity` 顺序返回全部四项；`unsupported` 固定为 `["qoder"]`，页面仅对 Qoder 显示未上报而不是 0。旧版后台仍把 `antigravity` 视为无效筛选并返回 `AI_INVALID_REQUEST`，需与新版后台一起使用。
- Antigravity CLI 1.6.1 在 ACP `session/prompt` 结果中上报该轮累计的 `usage`。AI Hub 仅在轮次成功结束时记录一次：输入为未缓存输入、缓存读取和缓存写入之和，缓存读取是输入的子集，输出包含思考 Token。此前已有的 Antigravity 轮次不会回溯，升级后产生的新轮次才开始累计。统计仍写入本机数据库，删除或归档会话保留已有记录；`summary`、`buckets`、`conversations`、`models` 和 CSV 导出字段不变。
