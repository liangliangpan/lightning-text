'use strict'

const $ = id => document.getElementById(id)
// Capture the visible host at dispatch. Discard late replies, including a
// previous connection to the same server, before they can modify the page.
let pageHost = 'local', hostEpoch = 0, hostOnline = false, initialized = false
let profileSupport = true, continuity = false, tokenSupport = true
const isRemoteHost = () => pageHost !== 'local'
const hostDrafts = new Map()
async function api(action, options = {}) {
  const global = action.startsWith('host') || ['paneWidth','usageCollapsed','taskScope','taskNotifications','adjustFont','recall'].includes(action)
  const epoch = hostEpoch
  if (!global) options = {...options,_host:pageHost}
  for (const key in options) if (options[key] === undefined) delete options[key]
  try {
    const result = await LT.ai.request(action, options)
    if (!global && epoch !== hostEpoch) throw Error('AI_HOST_CHANGED')
    return result
  } catch (e) {
    if (!global && epoch !== hostEpoch) throw Error('AI_HOST_CHANGED')
    throw e
  }
}
const t = (en, cn) => LT.locale === 'zh-Hans' ? cn : en
const words = {
  pad:['Notes','便笺'], sharedPad:['Shared scratchpad','共享便笺'], appendPad:['Append to shared scratchpad','追加到共享便笺'],
  fileActions:['File actions','文件操作'], folderActions:['Folder actions','文件夹操作'],
  reveal:['Reveal in Finder','在 Finder 中显示'], copyPath:['Copy File Path','复制文件路径'],
  workspaceFiles:['Files','文件'], refreshFiles:['Refresh files','刷新文件'], saveCopy:['Save a copy…','另存到本机…'],
  addToDraft:['Add to message','添加到当前消息'], searchFiles:['Find files in project','在项目中查找文件'],
  AI_FILE_ACCESS:['Check the project path and Full Access on the Host.','请检查项目路径及 Host 的完全访问权限。'],
  AI_FILE_MISSING:['File not found.','文件不存在。'],
  AI_FILE_CHANGED:['File changed. Open it again.','文件已更改，请重新打开。'],
  AI_FILE_LIMIT:['This file or directory exceeds the limit (4 MiB per file).','文件或目录过大，单个文件上限为 4 MiB。'],
  AI_HOST_PROFILE_CHANGED:['This agent changed on another client. Select it again.','其他客户端已更改此智能体，请重新选择。'],
  AI_HOST_UNSUPPORTED:['This Host does not support that action.','当前 Host 不支持此操作。'],
  AI_HOST_OFFLINE:['Host disconnected. Reconnect or select another host.','Host 已断开，请重连或切换 Host。'],
  AI_HOST_PROTOCOL:['Cannot load this Paseo host. Check the server version.','无法载入此 Host，请检查 Paseo 服务端版本。'],
  AI_HOST_TIMEOUT:['The Host did not respond in time.','Host 响应超时。'],
  fork:['Branch chat from here','从此处分支对话'],
  AI_NOTIFICATIONS_DENIED:['Allow notifications for LightningText in System Settings.','请在系统设置中允许 LightningText 发送通知。'],
  AI_RESTART_REQUIRED:['Restart the older AI Hub service to use this feature.','请先重启旧版 AI Hub 后台服务。'],
  AI_MODE_UNAVAILABLE:['This host has no matching restricted access mode.','此主机未提供匹配的受限权限模式。'],
  AI_RECOVERY_STALE:['Task changed. Check its latest state before continuing.','任务已变化，请查看最新状态后再继续。'],
  AI_FULL_ACCESS_UNAVAILABLE:['This harness does not advertise Full Access.','当前 Harness 未报告完全访问能力。'],
  AI_BRANCH_TOO_LARGE:['Branch history exceeds the transfer limit. Nothing was sent.','分支历史超过传输上限，未发送消息。'],
  start:['New chat','新对话'], newGroup:['New group','新建分组'], search:['Search conversations','搜索会话'],
  conversations:['Conversations','会话列表'],
  sidebarWidth:['Conversation list width · Double-click to reset','会话栏宽度 · 双击恢复默认'],
  previewWidth:['Side panel width · Double-click to reset','右侧面板宽度 · 双击恢复默认'],
  resources:['Usage & quota','资源与额度'], refresh:['Refresh models and usage','刷新模型和用量'], export:['Export chat','导出会话'],
  tokenStats:['Token statistics','Token 统计'],
  preview:['File preview','文件预览'], older:['Load earlier messages','加载更早的消息'], latest:['Jump to latest','回到最新消息'],
  attachFiles:['Attach images or files','添加图片或文件'],
  ATTACHMENT_LIMIT:['Up to 8 files, 512 KB of text and 2 MB of encoded images. Try fewer files.','最多 8 个文件、512 KB 文本和 2 MB 编码图片，请减少附件。'],
  welcome:['What would you like to work on?','今天想做点什么？'], attach:['Add context','添加上下文'],
  back:['Previous file','上一个文件'], source:['View source','查看源码'], close:['Close','关闭'], cancel:['Cancel','取消'],
  provider:['Harness','智能体'], cwd:['Working directory','工作目录'], model:['Model','模型'], effort:['Reasoning','思考强度'],
  mode:['Mode','运行模式'], copy:['Copy','复制'], insert:['Open in a new tab','在新标签页中打开'],
  diff:['Compare with editor','与编辑器对比'], retry:['Send again','再次发送'], stop:['Stop','停止生成'],
  send:['Send','发送'], rename:['Rename','重命名'], del:['Delete','删除'], ok:['Save','保存'],
  file:['Current file','当前文件'], selection:['Selection','选中内容'], git:['Git changes','Git 更改'],
  tabs:['Open tabs','已打开的标签页'], pick:['Choose file…','选择文件…'],
  reconnect:['Try again','重试'], SERVICE_UNAVAILABLE:['Cannot start the AI service','无法启动 AI 服务'],
  SERVICE_CLOSED:['The AI service has stopped','AI 服务已停止'],
  NO_DOCUMENT:['Open a text document first','请先打开文本文档'], NO_SELECTION:['Select text in the editor first','请先在编辑器中选择文本'],
  NO_GIT_DIFF:['No Git changes available','没有可用的 Git 更改'], NO_DIRECTORY:['Choose a working directory','请选择工作目录'],
  INVALID_UTF8:['The file is binary or not UTF-8','文件是二进制或非 UTF-8 格式'], NOT_FOUND:['File not found','文件不存在'],
  FILE_TOO_LARGE:['The file or selection is too large','文件或选区过大'], READ_FAILED:['Cannot read this file','无法读取文件'],
  PERMISSION_DENIED:['Cannot access this file.','无法访问该文件。'],
  OPEN_FAILED:['Could not open this document or link.','无法打开此文档或链接。'],
  DOCUMENT_CONFLICT:['A tab already has that file open','此文件已在其他标签页打开'],
  REQUEST_TOO_LARGE:['Content exceeds 2 MB','内容超过 2 MB'], DRAFT_TOO_LARGE:['Shorten the message or remove context to stay under 512 KB.','请精简消息或移除上下文，使总大小不超过 512 KB。'],
  memory:['Memory','全局记忆'], reloadMemory:['Refresh memory','刷新记忆'], editMemory:['Open in editor','在编辑器中打开'],
  referenceMemory:['Reference in this message','在当前消息中引用'], openMemory:['Global memory · Agents.md is shared on every send','全局记忆 · 每次发送都会共享 Agents.md'],
  note:['Save shared note','保存记忆文档'], forget:['Review removal','确认移除'],
  remember:['Save to global memory','记入全局记忆'],
  MEMORY_CONFLICT:['Save your memory edits first.','请先保存尚未完成的记忆编辑。'],
  AI_MEMORY_ERROR:['Check memory files. Use regular UTF-8 files up to 64 KiB.','请检查记忆文件，需为不超过 64 KiB 的 UTF-8 普通文件。'],
  AI_RESUME_UNAVAILABLE:['Cannot resume this session. Use a history summary instead.','无法续接此会话，请使用历史摘要继续。'],
  AI_COLLAB_DENIED:['Delegation is not allowed for this session.','该会话未授权此协作任务。'],
  AI_AGENT_EXISTS:['Choose a different agent name.','智能体名称已存在，请更换名称。'],
  AI_ARCHIVE_STALE:['The workspace archive has changed. Reopen the list and try again.','工作区归档已变更，请重新打开列表后重试。'],
  AI_PAIRING_STORAGE:['Cannot access the local pairing file. Check ownership and permissions.','无法访问本地配对文件，请检查文件所有者和访问权限。'],
  AI_PAIRING_INVALID:['The profile or stored pairing changed. Forget this pairing and pair again.','配置或配对凭据已改变，请忘记此配对后重新配对。'],
  AI_PAIRING_MISSING:['No local pairing file found. Pair this Mac again.','找不到本地配对文件，请重新配对这台 Mac。'],
  AI_REMOTE_UNAVAILABLE:['Could not create secure pairing keys.','无法生成安全配对密钥。'],
  AI_INVALID_REQUEST:['Invalid request','无效请求'], AI_NOT_FOUND:['Conversation or file not found','未找到会话或文件'],
  AI_DEFAULT_DIRECTORY:['Cannot use ~/Documents/aihub/. Check permissions or choose another directory.','无法使用 ~/Documents/aihub/，请检查访问权限或选择其他目录。'],
  AI_WORKTREE_MISSING:['Worktree missing or replaced. Restore it or reset the binding.','工作树已移除或被替换，请恢复目录或重置绑定。'],
  AI_BUSY:['A reply is still in progress','会话仍在运行中'], AI_DIRECTORY_REQUIRED:['Choose a working directory','请选择工作目录'],
  AI_PROVIDER_UNAVAILABLE:['Harness unavailable','智能体不可用'], AI_LIMIT:['Content too large or limit reached','内容过大或达到上限'],
  AI_PERMISSION_EXPIRED:['This request has expired or was already answered','此请求已过期或已处理'], AI_STORAGE_ERROR:['Cannot access local history','无法访问本地历史记录']
}
const word = key => Object.hasOwn(words, key) ? t(...words[key]) : key
const paths = {
  compose:'M13 4H6a2 2 0 0 0-2 2v12a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-7M17.8 3.3a2.05 2.05 0 0 1 2.9 2.9l-9.4 9.4-3.7.8.8-3.7zM16.5 4.6l2.9 2.9',
  computer:'M3 4h18v13H3zM12 17v3m-5 0h10',
  phone:'M8 2h8a2 2 0 0 1 2 2v16a2 2 0 0 1-2 2H8a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2ZM11 18.5h2',
  question:'M5 18.5a9 9 0 1 1 4 2L4 22l1-3.5ZM9.5 9a2.5 2.5 0 1 1 4 2l-1.5 1.2V14M12 17h.01',
  shield:'M12 3 4 6v6q0 6 8 10 8-4 8-10V6zM9 12l2 2 4-5',
  download:'M12 3v12m-5-5 5 5 5-5M4 16v5h16v-5',bars:'M4 20v-4m5 4v-8m5 8V8m5 12V4',
  image:'M3 4h18v16H3zM3 17l6-6 4 4 3-3 5 5M15 8h.1',
  // OpenAI Blossom belongs to OpenAI. Official vector at https://openai.com/brand/
  codex:'M508.749 317.399C516.777 287.314 508.991 253.884 485.389 230.282C461.788 206.681 428.36 198.895 398.273 206.923C376.231 184.928 343.39 174.956 311.148 183.596C278.906 192.234 255.45 217.292 247.36 247.361C217.291 255.451 192.233 278.91 183.595 311.149C174.957 343.391 184.927 376.232 206.924 398.274C198.896 428.359 206.683 461.789 230.284 485.391C253.885 508.992 287.313 516.779 317.401 508.75C339.442 530.745 372.286 540.717 404.525 532.079C436.767 523.441 460.223 498.384 468.313 468.315C498.383 460.224 523.44 436.766 532.078 404.526C540.716 372.285 530.747 339.443 508.749 317.402V317.399ZM470.899 244.776C486.892 260.77 493.488 282.601 490.687 303.412L415.577 260.046C412.411 258.218 408.509 258.218 405.345 260.046L317.401 310.82V277.526C317.401 275.191 318.652 273.005 320.676 271.837L387.644 233.174C414.178 218.353 448.346 222.223 470.901 244.776H470.899ZM357.837 311.144L398.275 334.491V381.185L357.837 404.532L317.398 381.185V334.491L357.837 311.144ZM264.776 269.693C265.207 239.305 285.644 211.649 316.453 203.393C338.3 197.54 360.505 202.744 377.127 215.573L302.014 258.937C298.848 260.764 296.898 264.144 296.898 267.798V369.346L268.065 352.699C266.043 351.531 264.776 349.353 264.776 347.017V269.691V269.693ZM203.391 316.454C209.244 294.608 224.854 277.978 244.276 269.999V356.73C244.276 360.384 246.226 363.763 249.392 365.591L337.337 416.365L308.503 433.013C306.481 434.181 303.961 434.188 301.939 433.02L234.971 394.357C208.868 378.789 195.138 347.261 203.391 316.454ZM244.775 470.9C228.781 454.906 222.186 433.075 224.986 412.264L300.096 455.63C303.263 457.457 307.164 457.457 310.328 455.63L398.273 404.856V438.149C398.273 440.485 397.022 442.671 394.997 443.839L328.029 482.502C301.495 497.322 267.327 493.452 244.772 470.9H244.775ZM450.897 445.982C450.466 476.371 430.029 504.027 399.22 512.283C377.373 518.136 355.168 512.932 338.547 500.102L413.659 456.738C416.826 454.911 418.775 451.532 418.775 447.877V346.329L447.609 362.977C449.631 364.145 450.897 366.323 450.897 368.659V445.985V445.982ZM512.282 399.221C506.429 421.068 490.819 437.697 471.397 445.676V358.946C471.397 355.292 469.448 351.912 466.281 350.085L378.336 299.311L407.17 282.663C409.192 281.495 411.712 281.487 413.734 282.655L480.702 321.318C506.805 336.887 520.536 368.415 512.282 399.221Z',
  // Compact silhouettes for 14–17 px: the whale's belly and eye are cutouts.
  dsh:'M1 10.4C1 6 4.5 3.8 9 4.5q2.1-1 3.7-.5-1.3 1.1-.3 1.9c2.3 1.2 3.2 3.1 5.3 3.6l.4-1.3Q15.3 6 16.5 2.9c1.6 1.6 3 1 3.6 3 1.2-1.3 2-.6 3.5-1.8q-.1 4-3.6 4.7-.4 4.4-3.3 7.1l2.4 1.1c.7.4.5 1.1-.3 1.2l-3.6.2C9.6 23.3 1 18.3 1 10.4Zm1.8-.9c0 3.4 2.5 7.6 6.3 7.9q-.8-1.4-.4-2.2c1.6.1 3.6 3.1 6.3 2.8C11.6 16.4 9.5 9.5 2.8 9.5Zm9.2 1.3a1.1 1.1 0 1 0 2.2 0 1.1 1.1 0 1 0-2.2 0Z',
  qoder:'M11.6 21.1 4.9 17.7A4.5 4.5 0 0 1 2.5 13.7V10C2.5 4.6 8.1 1 12.2 3L19 6.4M10 17C10 13 9.5 9.9 13.7 7.2 17.5 4.8 21.5 6.8 21.5 10.9V20a1.35 1.35 0 0 1-2 1.2l-1.7-.9C13.3 22.7 10 21 10 17ZM14.6 6.7v3.4q0 4.2-4.6 6.7',
  opencode:'M4 2.5h16v19H4zM9 8h6v8H9zM10 12h4M10 14h4',
  claude:'M12 2v20M2 12h20M7 3.34l10 17.32M3.34 7l17.32 10M3.34 17 20.66 7M7 20.66 17 3.34',
  pi:'M3 18V6h18v12h-5V10H8v8H3zM12 13v5',
  antigravity:'M2 18C7 18 7 5 12 5s5 13 10 13M4 18c4-1 5-6 8-6s4 5 8 6',
  fork:'M6 8v8m0-8a2.5 2.5 0 1 1 0-5 2.5 2.5 0 0 1 0 5Zm0 8a2.5 2.5 0 1 0 0 5 2.5 2.5 0 1 0 0-5Zm0 0c0-6 12 0 12-8m0 0a2.5 2.5 0 1 1 0-5 2.5 2.5 0 0 1 0 5Z',
  settings:'M10 3h4l.6 2.6 2.4 1.3 2.6-.7 2 3.5-1.9 1.9v1.9l1.9 1.8-2 3.5-2.7-.7-2.3 1.3L14 22h-4l-.6-2.6-2.3-1.3-2.7.7-2-3.5 1.9-1.8v-1.9L2.4 9.7l2-3.5 2.6.7 2.4-1.3ZM15.5 12.5a3.5 3.5 0 1 1-7 0 3.5 3.5 0 1 1 7 0',
  team:'M3 20v-2q0-5 6-5t6 5v2M13 7a4 4 0 1 1-8 0 4 4 0 1 1 8 0M16 4a3 3 0 0 1 0 6m1 3q5 0 5 6',
  pad:'M5 3h14a2 2 0 0 1 2 2v10l-6 6H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2ZM15 21v-6h6M7 8h10M7 12h6',
  sliders:'M4 6h6m4 0h6M4 12h11m4 0h1M4 18h2m4 0h10M10 4v4m5 2v4m-6 2v4',
  book:'M3 5q5-2 9 1 4-3 9-1v14q-5-2-9 1-4-3-9-1ZM12 6v14',
  add:'M5 12h14M12 5v14',close:'M6 6l12 12M6 18 18 6',left:'M3 4h18v16H3zM9 4v16',right:'M3 4h18v16H3zM15 4v16',
  star:'M10 3c1 6 2 8 8 9-6 1-7 3-8 9-1-6-2-8-8-9 6-1 7-3 8-9ZM19 2v6m-3-3h6',
  reveal:'M3 18V5h7l2 3h9v4M3 18h7m9-2a3.5 3.5 0 1 1-7 0 3.5 3.5 0 0 1 7 0Zm-1 2.5 3.5 3.5',
  folder:'M3 5h7l2 3h9v11H3z',folderPlus:'M3 5h7l2 3h9v11H3zM12 11v5m-2.5-2.5h5',
  file:'M5 3h9l5 5v13H5zM14 3v6h5M9 13h6m-6 4h6',tabs:'M3 4h18v16H3zM3 9h18M10 4v5',
  chip:'M5 5h14v14H5zM9 9h6v6H9zM9 2v3m6-3v3M9 19v3m6-3v3M2 9h3m-3 6h3M19 9h3m-3 6h3',
  code:'m8 6-6 6 6 6m8-12 6 6-6 6',search:'M17 10A7 7 0 1 1 3 10a7 7 0 0 1 14 0Zm-2 5 6 6',
  refresh:'M20 10a8 8 0 1 0-1 7M20 4v6h-6',export:'M5 10H3v11h18V10h-2M12 15V2m-5 5 5-5 5 5',
  at:'M16 12a4 4 0 1 1-8 0 4 4 0 1 1 8 0Zm0-4v6c0 5 5 1 5-2a9 9 0 1 0-4 7.5',
  down:'M12 4v16m-6-6 6 6 6-6',up:'M12 20V4m-6 6 6-6 6 6',stop:'M6 6h12v12H6z',
  selection:'M5 4H2v4m0 8v4h4m12 0h4v-4m0-8V4h-4M9 8h6m-3 0v8m-2 0h4',
  back:'m15 6-6 6 6 6',next:'m9 6 6 6-6 6',menu:'M5 12h.4m6.4 0h.4m6.4 0h.4',
  git:'M7 3v13M5 18a2 2 0 1 0 4 0 2 2 0 1 0-4 0Zm2-4c0-6 10-1 10-7m-2-2a2 2 0 1 0 4 0 2 2 0 1 0-4 0Z',
  copy:'M9 9h11v12H9zM5 15H3V3h11v2',diff:'M9 6h12m-4-4 4 4-4 4M15 18H3m4 4-4-4 4-4',
  pin:'M7 4h10M9 4v6l-4 5h14l-4-5V4M12 15v6',edit:'M4 16 17 3l4 4L8 20l-5 1zm10-10 4 4',
  del:'M4 6h16M9 6V3h6v3M6 6l1 15h10l1-15M10 10v7m4-7v7',
  padEye:'M2 12Q12-4 22 12Q12 28 2 12ZM15 12a3 3 0 1 1-6 0a3 3 0 1 1 6 0',
  clip:'M20 11 11 20a6 6 0 0 1-8-8l9-9a4 4 0 1 1 6 6l-9 9a2 2 0 0 1-3-3l9-9',
  history:'M3 5v5h5M3.4 10a9 9 0 1 1 1 6M12 7v5l3 2',
  archive:'M3 4h18v5H3zM5 9v11h14V9M10 13h4',check:'M4 12l5 5L20 6'
}
function el(tag, style, body) {
  const node = document.createElement(tag)
  if (style) node.className = style
  if (body) node.textContent = body
  return node
}
function icon(name) {
  const ns = 'http://www.w3.org/2000/svg'
  const svg = document.createElementNS(ns, 'svg')
  svg.setAttribute('viewBox',name === 'codex' ? '0 0 716 716' : '0 0 24 24')
  svg.setAttribute('aria-hidden','true')
  const path = document.createElementNS(ns, 'path')
  path.setAttribute('d',paths[name])
  if (name === 'menu') path.setAttribute('stroke-width',3)
  svg.append(path)
  return svg
}
function tip(node, text) {
  node.title = text
  node.setAttribute('aria-label',text)
}
let notification
function notify(message) {
  $('notice').textContent = message
  $('notice').hidden = false
  clearTimeout(notification)
  notification = setTimeout(() => $('notice').hidden = true,5000)
}
function report(error) { if (error.message !== 'AI_HOST_CHANGED') notify(word(error.message || String(error))) }
const attempt = fn => (...args) => Promise.resolve().then(() => fn(...args)).catch(report)
function button(symbol, label, run, show = false) {
  const btn = el('button')
  if (symbol) btn.append(icon(symbol))
  if (show) btn.append(el('span','',label))
  if (label) tip(btn,label)
  btn.onclick = attempt(run)
  return btn
}
function theme({dark, colors}) {
  const root = document.documentElement
  root.classList.toggle('dark',dark)
  for (const [variable,key] of Object.entries({bg:'background',ink:'foreground',side:'panelBackground',accent:'accent'}))
    root.style.setProperty('--'+variable, colors[key] || '')
}

let visible = true, sessions = [], groups = [], providers = [], directories = [], defaultDirectory = ''
let current = null, draftTarget, draftTitle = '', permission = null, selected = {}, loading = false, submitting = false
let generation = 0, stateRequest = 0, stateTimer, statsTimer, draftTimer
let loadingHost = false, hostChangedDuringLoad = false
let permissionBusy = false, atIndex = null, composing = false, queuedCompose = false
let messages = new Map(), attachments = [], files = [], file = null, raw = false, previewCounter = 0
const settings = ['provider','cwd','model','effort','mode']
const collapsed = new Set(['archived','recent'])
const narrow = () => window.innerWidth <= 680
const nameOf = path => path?.split('/').filter(Boolean).pop() || path
const busy = session => ['running','waiting'].includes(session?.status)
const selectedProvider = () => providers.find(p => p.id === selected.provider)
const fullAccess = (p,mode) => mode==='full-access' || !!mode && mode===p?.fullAccessMode
const loginAction = p => p?.id === 'qoder' ? 'qoderLogin' : p?.id === 'antigravity' ? 'antigravityLogin' : null
const edited = () => settings.reduce((a,k) => ({...a, [k]:selected[k]||''}), {groupId:selected.groupId || '',leadAgent:current ? undefined : selected.leadAgent,profileRevision:!current && selected.leadAgent ? selected.profileRevision : undefined})
const modelOptions = () => ({model:selected.model||'',effort:selected.effort||'',mode:selected.mode||''})
// Persist edits immediately so a phone can use the next-turn configuration
// even when the desktop has not sent another message yet.
let pendingOptions = 0, optionSequence = 0
function saveOptions() {
  remember()
  if (!current || busy(current)) return
  const id = current.id
  const token = pendingOptions = ++optionSequence
  api('update',{id,...modelOptions()}).catch(report).finally(() => {
    if (token === pendingOptions) {
      pendingOptions = 0
      refreshSoon()
    }
  })
}
const workingDir = s => s?.workingDir || s?.cwd
const hasWorktree = s => !!s && (workingDir(s) !== s.cwd || !!s.projectGroup ||
  (isRemoteHost() && groups.some(g => g.id===s.groupId && g.worktree)))
function syncOptions(row) {
  if (row && row.id===current?.id && workingDir(row)!==workingDir(current)) {
    const browsing = !$('preview').hidden && (!$('fileTree').hidden || file?.workspace)
    explorer.reset()
    file = null
    files = []
    selected.cwd = workingDir(row)
    if (browsing) queueMicrotask(() => { if (current?.id===row.id) explorer.show() })
  }
  if (!row || row.id!==current?.id || pendingOptions || submitting) return
  for (const key of ['model','effort','mode']) selected[key] = row[key] || ''
  if (!isRemoteHost() && selected.mode && selected.mode===selectedProvider()?.fullAccessMode) selected.mode = 'full-access'
}
function closeMenu() {
  $('menu').hidden = true
  $('menu').replaceChildren()
  atIndex = null
}
function menu(anchor, rows, keyboard = false) {
  const box = $('menu')
  closeMenu()
  for (const [symbol,label,run] of rows) {
    const item = button(symbol,label,() => {
      const at = atIndex
      closeMenu()
      return run(at)
    }, true)
    if (symbol === 'del') item.className = 'error'
    item.setAttribute('role','menuitem')
    box.append(item)
  }
  box.hidden = false
  const rect = anchor.getBoundingClientRect?.() || anchor
  box.style.left = Math.max(4,Math.min(rect.left,innerWidth-box.offsetWidth-5))+'px'
  const below = rect.bottom+4
  const above = rect.top-box.offsetHeight-4
  box.style.top = Math.max(4,below+box.offsetHeight < innerHeight ? below : above)+'px'
  if (keyboard) box.firstElementChild.focus()
}
function ask(title, value, action, question = '', inspect = false, accept = '') {
  const remove = !!question
  $('dialog').classList.toggle('edit', inspect)
  $('inspection').hidden = !inspect
  $('inspection').value = inspect ? value : ''
  $('dialog').onclose = () => {
    if ($('dialog').open) return // A queued close can arrive after a quick reopen.
    $('inspection').value = ''
    $('accept').onclick = null
  }
  $('dialogTitle').textContent = title
  $('question').hidden = !remove
  $('question').textContent = question
  $('entry').hidden = remove || inspect
  $('entry').value = inspect ? '' : value
  $('accept').textContent = accept || word(remove ? 'del':'ok')
  $('accept').onclick = attempt(() => {
    const result = inspect ? $('inspection').value : $('entry').value.trim()
    if (!remove && !result.trim()) return
    $('dialog').close()
    return action(result)
  })
  $('dialog').showModal()
  if (remove) $('dismiss').focus()
  else if (inspect) $('inspection').focus()
  else $('entry').select()
}
function editGroup(group, session) {
  ask(group ? word('rename') : word('newGroup'),group?.name||'',async name => {
    const result = await api('group',{id:group?.id,name})
    collapsed.delete('g'+result.id)
    if (session) await change(session,{groupId:result.id})
    else refreshSoon()
  })
}
async function change(session, patch) {
  await api('update',{id:session.id,...patch})
  if (current?.id === session.id) Object.assign(current,patch)
  refreshSoon()
}
function sessionMenu(s,anchor) {
  const move = groupId => {
    if (groupId) collapsed.delete('g'+groupId)
    return change(s,{groupId})
  }
  const rows = [
    ['edit',word('rename'),() => ask(word('rename'),s.title,title => change(s,{title}))],
    ['team',t('Multi-agent collaboration…','多 Agent 协作…'),() => crew.chooseTeam(s)],
    ['pin',s.pinned ? t('Unpin','取消置顶') : t('Pin','置顶'),() => change(s,{pinned:!s.pinned})],
    ['folder',t('Move to group…','移动到分组…'),() => menu(anchor,[
      ['folderPlus',word('newGroup'),() => editGroup(null,s)],
      ['folder',t('Group by directory','按工作目录分组'),() => move('')],
      ...groups.map(g => [g.id === s.groupId ? 'check':'folder',g.name,() => move(g.id)])
    ])],
    ['archive',s.archived ? t('Restore','恢复') : t('Archive','归档'),() => change(s,{archived:!s.archived})],
    ['del',word('del'),() => ask(word('del'),'',async () => {
      await api('delete',{id:s.id})
      if (current?.id === s.id) { reset(); remember() }
      refreshSoon()
    },t('Delete chat history for ','删除此会话的历史记录 ')+'“'+s.title+'”？')]
  ]
  if (!isRemoteHost() && hasWorktree(s) && !busy(s)) {
    rows.splice(-2,0,['git',t('Return to project directory','恢复项目目录'),async () => {
      await api('update',{id:s.id,resetWorktree:workingDir(s)})
      refreshSoon()
    }])
  }
  menu(anchor,isRemoteHost() ? rows.filter(([key])=>!['team','folder'].includes(key)) : rows)
}
const folderLabel = path => !isRemoteHost() && path === defaultDirectory ? 'default' : nameOf(path)
function relativeTime(updated,now) {
  const seconds = now - updated
  if (seconds < 60) return t('now','刚刚')
  if (seconds < 3600) return Math.floor(seconds/60)+'m'
  if (seconds < 86400) return Math.floor(seconds/3600)+'h'
  const days = Math.floor(seconds/86400)
  if (days < 30) return days+'d'
  return days < 365 ? Math.min(11,Math.floor(days/30))+'mo' : Math.floor(days/365)+'y'
}
// One minute tick for the visible list, including copies in pinned and recent.
let ageTimer
function scheduleAges(update = false) {
  clearTimeout(ageTimer)
  const list = $('sessions')
  if (!visible || $('sidebar').hidden || !list.querySelector('.age')) return
  const now = Date.now()
  if (update) for (const age of list.querySelectorAll('.age')) {
    const label = relativeTime(Number(age.dataset.updated),now/1000)
    if (age.textContent !== label) age.textContent = label
  }
  ageTimer = setTimeout(()=>scheduleAges(true),60000-now%60000)
}
// Keep native clicks for opening chats and operating the row buttons. Once
// dragging starts, keep the same DOM under the pointer across streaming updates.
let cancelPinMove
function bindPinMoves() {
  const list=$('sessions')
  list.addEventListener('pointerdown', e=>{
    const row=e.target.closest('.pinned > .row')
    if (!row || e.button!==0 || e.ctrlKey || e.target.closest('.menu,.pinChat') ||
        cancelPinMove || row.parentElement.childElementCount<2) return
    const pins=row.parentElement, id=e.pointerId
    let target, after, active=false, x=e.clientX, y=e.clientY, frame
    const listeners=new AbortController()
    const options={capture:true,signal:listeners.signal}
    function aim() {
      cancelAnimationFrame(frame)
      const box=list.getBoundingClientRect(), area=pins.getBoundingClientRect()
      const inside=x>=box.left && x<=box.right && y>=box.top-8 && y<=box.bottom+8
      const hit=Math.max(area.top+1,Math.min(area.bottom-1,y))
      const next=inside && Math.abs(hit-y)<12 ?
        document.elementFromPoint(box.left+16,hit)?.closest('.pinned > .row') : null
      if (next!==target) {
        target?.classList.remove('pinBefore','pinAfter')
        target=next
        if (target && target!==row) {
          after=!!(row.compareDocumentPosition(target) & Node.DOCUMENT_POSITION_FOLLOWING)
          target.classList.add(after?'pinAfter':'pinBefore')
        }
      }
      const step=y<box.top+20 && list.scrollTop>0 ? -6 :
        y>box.bottom-20 && area.bottom>box.bottom ? 6 : 0
      if (inside && step) frame=requestAnimationFrame(()=>{ list.scrollTop+=step; aim() })
    }
    function finish(drop) {
      listeners.abort()
      cancelAnimationFrame(frame)
      cancelPinMove=null
      if (!active) return
      if (list.hasPointerCapture(id)) list.releasePointerCapture(id)
      const commit=drop && target && target!==row
      if (commit) {
        if (after) target.after(row)
        else target.before(row)
      }
      target?.classList.remove('pinBefore','pinAfter')
      row.classList.remove('movingPin')
      pins.classList.remove('sorting')
      // A pointer-up can be followed by a click on the original title.
      const swallow=event=>{ event.preventDefault(); event.stopImmediatePropagation() }
      list.addEventListener('click',swallow,true)
      setTimeout(()=>list.removeEventListener('click',swallow,true),0)
      if (!commit) return renderSessions()
      api('movePin',{id:row.dataset.id,target:target.dataset.id,after})
        .catch(report).finally(()=>refreshSoon(0))
    }
    const cancel=()=>finish(false)
    window.addEventListener('pointermove',event=>{
      if (event.pointerId!==id) return
      x=event.clientX; y=event.clientY
      if (!active) {
        if (Math.abs(y-e.clientY)<4) return
        if (!row.isConnected) return cancel()
        active=true
        cancelPinMove=cancel
        try { list.setPointerCapture(id) } catch {}
        row.classList.add('movingPin')
        pins.classList.add('sorting')
      }
      event.preventDefault()
      aim()
    },options)
    window.addEventListener('pointerup',event=>{
      if (event.pointerId!==id) return
      if (active) { x=event.clientX; y=event.clientY; aim() }
      finish(true)
    },options)
    window.addEventListener('pointercancel',event=>{ if (event.pointerId===id) cancel() },options)
    list.addEventListener('lostpointercapture',event=>{ if (event.target===list && event.pointerId===id) cancel() },options)
    window.addEventListener('blur',cancel,{signal:listeners.signal})
    window.addEventListener('keydown',event=>{ if (event.key==='Escape') cancel() },options)
  })
}
// Session rows, pickers, quota, schedules and settings all reuse the same paths.
const harnessGlyphs=new Map()
function harnessIcon(provider,session=false) {
  const id=provider==='dsh-desktop' ? 'dsh' : provider
  if (!['codex','dsh','qoder','antigravity','opencode','claude','pi'].includes(id)) {
    const fallback=session ? el('i','harnessInitial',Array.from(id||'?')[0].toUpperCase()) : icon('chip')
    fallback.dataset.harness=id
    return fallback
  }
  if (!harnessGlyphs.has(id)) {
    const glyph=icon(id), path=glyph.firstElementChild
    path.id='harness-'+id
    $('harnessSymbols').append(path)
    const use=document.createElementNS(glyph.namespaceURI,'use')
    use.setAttribute('href','#'+path.id)
    glyph.append(use)
    harnessGlyphs.set(id,glyph)
  }
  const result=harnessGlyphs.get(id).cloneNode(true)
  result.dataset.harness=provider
  return result
}
function sessionIcon(s) {
  if (!s.teamed && !s.jobs) return harnessIcon(s.provider,true)
  const glyph=icon('team')
  glyph.classList.add('teamGlyph')
  return glyph
}

// One entry per chat, independent of pinned, recent and workspace copies.
// The existing state subscription drives this view, including remote hosts.
const taskSummary = (() => {
  const root=$('taskSummary'), menu=$('taskMenu')
  const tabs=[...root.querySelectorAll('[data-bucket]')]
  let active, unfiltered, buckets, signature
  const labels=()=>[t('Waiting','待回答'),t('Running','运行中'),t('Review','待查看'),t('Approval / queued','待授权 / 排队')]
  function close(focus=false) {
    if (!active) return
    active.setAttribute('aria-expanded','false')
    if (focus) active.focus({preventScroll:true})
    active=null
    signature=''
    menu.hidden=true
    menu.replaceChildren()
  }
  const sources=taskSources(render)
  async function activate(id,host) {
    if (!active || loading || submitting) return
    const row=buckets[active.dataset.bucket].find(s=>s.id===id && (s.host||pageHost)===host)
    if (!row) return
    close()
    if (host!==pageHost) return sources.activate(host,id)
    if (!hostOnline) return
    const epoch=hostEpoch
    if ($('search').value) {
      toggleSearch(false)
      clearTimeout(stateTimer)
      await refresh()
    }
    if (epoch!==hostEpoch || !sessions.some(s=>s.id===id)) return
    collapsed.delete(row.groupId?'g'+row.groupId:row.cwd)
    await openSession(id)
    if (epoch!==hostEpoch || current?.id!==id) return
    if (row.childRequest && !isRemoteHost()) crew.showTask(row.childRequest)
    renderSessions()
    $('sessions').querySelector('.row.active')?.scrollIntoView({block:'nearest'})
  }
  function draw() {
    const rows=buckets[active.dataset.bucket]
    const label=active.querySelector('span').textContent
    const next=JSON.stringify([label,current?.id,sources.key(),rows.map(s=>[s.host,s.id,s.title,s.provider,s.cwd,s.groupId,s.status,s.teamed,s.jobs,s.queuedOnly,s.childRequest])])
    if (signature===next) return
    signature=next
    const focused=menu.contains(document.activeElement), id=document.activeElement?.dataset.key
    const scroll=menu.scrollTop
    const body=document.createDocumentFragment()
    body.append(el('strong','',label+' · '+rows.length))
    sources.scopeControl(body)
    if (!rows.length) body.append(el('p','',t('No tasks here','暂无任务')))
    const workspace=new Map(groups.map(g=>[g.id,g.name]))
    for (const s of rows) {
      const title=s.title||s.provider
      const host=s.host||pageHost, origin=hosts.online().find(h=>h.id===host)
      const item=button('',title,()=>activate(s.id,host))
      item.dataset.host=host
      item.dataset.key=JSON.stringify([host,s.id])
      item.dataset.id=s.id
      item.setAttribute('role','menuitem')
      item.setAttribute('aria-current',String(host===pageHost && s.id===current?.id))
      item.tabIndex=-1
      const glyph=sessionIcon(s)
      const text=el('span')
      const detail=[sources.multiple() && origin && hosts.name(origin),taskLabel(s),
        (host===pageHost && workspace.get(s.groupId))||folderLabel(s.cwd||''),providers.find(p=>p.id===s.provider)?.name||s.provider
      ].filter(Boolean).join(' · ')
      text.append(el('b','',title),el('small','',detail))
      tip(item,title+' · '+detail)
      item.append(glyph,text)
      body.append(item)
    }
    menu.setAttribute('aria-label',label)
    menu.replaceChildren(body)
    menu.scrollTop=scroll
    if (focused) ([...menu.querySelectorAll('button')].find(b=>b.dataset.key===id)||menu.querySelector('button')||active).focus({preventScroll:true})
  }
  function render() {
    buckets={waiting:[],running:[],review:[],blocked:[]}
    for (const s of sources.rows(unfiltered||sessions)) {
      if (s.archived) continue
      if (s.asking) buckets.waiting.push(s)
      else if (s.status==='waiting' || queuedTask(s) || s.childRequest) buckets.blocked.push(s)
      else if (busy(s) || s.jobs) buckets.running.push(s)
      else if (s.unread) buckets.review.push(s)
    }
    const names=labels()
    tabs.forEach((b,i)=>{
      const rows=buckets[b.dataset.bucket]
      if (unfiltered || sources.multiple()) rows.sort((a,b)=>b.updated-a.updated)
      if (b.dataset.bucket==='blocked') {
        b.hidden=!rows.length
        if (b.hidden && b===active) close()
        const queued=rows.filter(queuedTask).length
        names[i]=[rows.length>queued && t('Approval ','待授权 ')+(rows.length-queued),queued && t('Queued ','排队中 ')+queued].filter(Boolean).join(' · ')
      }
      const count=b.dataset.bucket==='blocked' ? '›' : String(rows.length)
      const label=b.querySelector('span'), number=b.querySelector('b,em')
      if (label.textContent!==names[i]) label.textContent=names[i]
      if (number.textContent!==count) number.textContent=count
    })
    if (active) draw()
  }
  function bind() {
    for (const b of tabs) {
      b.setAttribute('aria-controls','taskMenu')
      b.setAttribute('aria-haspopup','menu')
      b.setAttribute('aria-expanded','false')
      b.onclick=()=>{
        if (active===b) return close(true)
        close()
        hosts.closeMenu()
        closeMenu()
        active=b
        b.setAttribute('aria-expanded','true')
        menu.hidden=false
        render()
        menu.scrollTop=0
        menu.querySelector('button')?.focus({preventScroll:true})
      }
    }
    root.addEventListener('keydown',e=>{
      if (!active) return
      if (e.key==='Tab') return close(true)
      if (!['ArrowUp','ArrowDown','Escape','Home','End'].includes(e.key)) return
      e.preventDefault()
      e.stopPropagation()
      if (e.key==='Escape') return close(true)
      const items=[...menu.querySelectorAll('button')]
      const i=items.indexOf(document.activeElement), n=items.length
      if (n) items[e.key==='Home'?0:e.key==='End'?n-1:(i+n+(e.key==='ArrowDown'?1:-1))%n].focus()
    })
    document.addEventListener('pointerdown',e=>{ if (!root.contains(e.target)) close() })
    window.addEventListener('blur',()=>close())
  }
  return {bind,render,close,sources,source:rows=>{unfiltered=rows}}
})()
function renderSessions() {
  taskSummary.render()
  if (cancelPinMove) return
  const now = Date.now()/1000
  const list = $('sessions')
  const sections = new Map()
  const section = (key,title,symbol,group) => {
    if (!sections.has(key)) sections.set(key,{title,symbol,group,items:[]})
    return sections.get(key)
  }
  section('pinned',t('Pinned','置顶'))
  const recent = []
  // A paired AI Hub reports the true checkout to Paseo, with the original
  // workspace as a display hint. Keep the actual workspace ID for requests.
  const projectGroups = new Set(groups.map(g=>g.id))
  const linked = new Set(sessions.filter(s=>s.projectGroup && s.projectGroup!==s.groupId && projectGroups.has(s.projectGroup)).map(s=>s.groupId))
  for (const g of groups) if (!linked.has(g.id)) section('g'+g.id,g.name,'folder',g)
  for (const s of sessions) {
    if (s.archived) continue
    // The store already orders the unique session list by last activity.
    if (recent.length < 7) recent.push(s)
    if (s.pinned) sections.get('pinned').items.push(s)
    const group = sections.get('g'+s.projectGroup) || sections.get('g'+s.groupId) || section(s.cwd,folderLabel(s.cwd),'folder')
    group.items.push(s)
  }
  // Keep projects visible before their first conversation, including projects
  // created on another client. Search results stay limited to matching chats.
  if (!$('search').value.trim()) {
    for (const path of [defaultDirectory,...directories]) {
      if (path && (!isRemoteHost() || !groups.some(g=>g.cwd===path || g.projectDir===path))) section(path,folderLabel(path),'folder')
    }
  }
  if (recent.length && !$('search').value.trim()) section('recent',t('Recent','最近会话'),'history').items = recent
  const archived = sessions.filter(s => s.archived)
  if (archived.length) section('archived',t('Archived','归档'),'archive').items = archived
  const body = document.createDocumentFragment()
  for (const [key,part] of sections) {
    const {group,items,title,symbol} = part
    let rows = body
    if (key === 'pinned') {
      if (!items.length) continue
      items.sort((a,b)=>(a.pinRank??Infinity)-(b.pinRank??Infinity))
      rows = el('div','pinned')
      rows.setAttribute('role','group')
      rows.setAttribute('aria-label',title)
      body.append(rows)
    } else {
      if (key === 'recent') {
        rows = el('div','recent')
        rows.setAttribute('role','group')
        rows.setAttribute('aria-label',title)
        body.append(rows)
      }
      const head = el('div','heading')
      const toggle = button('next',title,() => {
        if (collapsed.has(key)) collapsed.delete(key)
        else collapsed.add(key)
        renderSessions()
      })
      if (key.startsWith('/')) toggle.title = key
      toggle.setAttribute('aria-expanded',String(!collapsed.has(key)))
      toggle.append(icon(symbol),el('span','',title))
      head.append(toggle)
      if (symbol === 'folder') {
        const add = button('add',t('New chat in ','在此新建对话 · ')+title,() => {
          if (loading || submitting) return
          collapsed.delete(key)
          // A named group can span several working folders. Do not guess between them.
          const folders = group && !$('search').value.trim() ? new Set(items.map(s=>s.cwd)) : null
          const folder = group?.cwd || (group ? (folders?.size === 1 ? items[0].cwd : defaultDirectory) : key)
          newSession(folder || defaultDirectory,group?.id)
        })
        add.className = 'menu addChat'
        head.append(add)
      }
      if (group && !isRemoteHost()) {
        const actions = button('menu',word('rename'),() => menu(actions,[
          ['edit',word('rename'),() => editGroup(group)],
          ['del',word('del'),() => ask(word('del'),'',async () => {
            await api('deleteGroup',{id:group.id})
            refreshSoon()
          },t('Remove this group and keep its chats?','移除此分组并保留会话？'))]
        ]))
        actions.className = 'menu'
        head.append(actions)
      }
      rows.append(head)
      if (collapsed.has(key)) continue
      if (!items.length) body.append(el('div','note',t('No conversations','暂无会话')))
    }
    for (const s of items) {
      const row = el('div','row'+(s.id === current?.id?' active':''))
      row.dataset.id = s.id
      const open = button('',s.title,() => openSession(s.id),true)
      open.title = [s.title,s.provider,workingDir(s),new Date(s.updated*1000).toLocaleString()].join('\n')
      if (hasWorktree(s)) {
        const mark = icon('git')
        mark.classList.add('worktree')
        open.append(mark)
        open.title = t('Git worktree','Git 工作树')+' · '+open.title
      }
      if (s.forkSeq) open.prepend(icon('fork'))
      const badge=el('i','sessionBadge')
      badge.setAttribute('aria-hidden','true')
      badge.title=s.teamed || s.jobs ? t('Multi-agent chat','多智能体会话') :
        providers.find(p=>p.id===s.provider)?.name || s.provider
      badge.append(sessionIcon(s))
      if (s.asking) {
        const mark = icon('question')
        mark.classList.add('needsAnswer')
        open.prepend(mark)
        open.title = t('Question','待回答')+' · '+open.title
        open.setAttribute('aria-label',t('Question','待回答')+' · '+s.title)
      } else if (['waiting','queued','interrupted','error'].includes(s.status) || s.childRequest || s.queuedOnly) {
        const mark=el('i','stateMark '+s.status,queuedTask(s) ? '…' : s.status==='error' ? '!' : 'Ⅱ')
        mark.setAttribute('aria-hidden','true')
        open.prepend(mark)
        open.title=taskLabel(s)+' · '+open.title
        open.setAttribute('aria-label',taskLabel(s)+' · '+s.title)
      } else if (busy(s) || s.jobs || s.unread) {
        const status = busy(s) || s.jobs ? t('Working','运行中') : t('Unread reply','未读回复')
        const mark = el('i',(busy(s) || s.jobs ? 'spinner ' : 'dot unread ')+s.status)
        mark.setAttribute('aria-hidden','true')
        open.prepend(mark)
        open.title = status+' · '+open.title
        open.setAttribute('aria-label',status+' · '+s.title)
      }
      const more = button('menu',t('Chat actions','会话操作'),() => sessionMenu(s,more))
      more.className = 'menu'
      row.oncontextmenu = e => {
        e.preventDefault()
        sessionMenu(s,{left:e.clientX,top:e.clientY,bottom:e.clientY})
      }
      // Build the shortcut only for the row under the pointer or keyboard
      // focus. A long chat list can have several copies of the same session.
      let pin
      row.onmouseenter = row.onfocusin = () => {
        if (pin) return
        pin = button('pin',s.pinned ? t('Unpin','取消置顶') : t('Pin','置顶'),() => change(s,{pinned:!s.pinned}))
        pin.className = 'pinChat'
        pin.setAttribute('aria-pressed',String(!!s.pinned))
        more.before(pin)
      }
      row.onmouseleave = row.onfocusout = e => {
        if (e.type === 'mouseleave' ? row.contains(document.activeElement) :
            row.matches(':hover') || row.contains(e.relatedTarget)) return
        pin?.remove()
        pin = null
      }
      const age = el('time','age',relativeTime(s.updated,now))
      age.dataset.updated = s.updated
      open.append(age,badge)
      row.append(open,more)
      rows.append(row)
    }
  }
  if (!sessions.length && $('search').value) body.append(el('div','note',t('No matches','无匹配结果')))
  list.replaceChildren(body)
  scheduleAges()
}

let monitorCollapsed=false, quotaExpiry
function activeQuotas(p) {
  const now=Date.now()
  return (p.quotas||[]).filter(q=>Number.isFinite(q.remaining) && (!q.reset || q.reset*1000>now))
}
function balance(quotas) {
  return quotas.length ? Math.round(Math.max(0,Math.min(100,...quotas.map(q=>q.remaining))))+'%' : '—'
}
function showMetricInfo(group,p) {
  const info = $('metricInfo')
  info.replaceChildren(el('strong','',p.name))
  const pair = (name,value,cls='') => {
    const line = el('div',cls)
    line.append(el('span','',name),el('b','',value))
    info.append(line)
  }
  if (isRemoteHost()) {
    pair(t('Models','模型数'),String(p.models?.length || 0))
  } else {
    pair(t('CPU usage','CPU 使用率'),p.cpu == null ? '—' : p.cpu.toFixed(1)+'%')
    pair(t('Resident memory','驻留内存'),p.memory == null ? '—' : Math.round(p.memory/1048576)+' MiB')
    info.append(el('small','',t('Only CLI processes started by AI Hub. One fully used core is 100%.',
      '仅统计 AI Hub 启动的 CLI 进程。单个核心满载为 100%。')))
  }
  const quotas = activeQuotas(p)
  if (quotas.length) {
    info.append(el('strong','quotaTitle',t('Quota · bars show remaining','额度 · 进度条表示剩余')))
    for (const item of quotas) {
      const left = Math.round(item.remaining)
      const label = item.label === 'primary' ? t('Primary','主要') : item.label === 'secondary' ? t('Secondary','次要') : item.label
      pair(label,t(left+'% remaining · '+(100-left)+'% used','剩余 '+left+'% · 已用 '+(100-left)+'%'),'balance')
      if (item.reset) {
        const when = new Date(item.reset*1000).toLocaleString(t('en','zh-CN'),{dateStyle:'medium',timeStyle:'short'})
        info.append(el('small','',t('Resets ','重置时间 ')+when+t(' (local)','（本地）')))
      }
    }
  } else info.append(el('small','quotaTitle',!isRemoteHost() && p.id === 'antigravity'
    ? t('Quota unavailable. Sign in with agy 1.5.22 or later and refresh.','额度不可用。请使用 agy 1.5.22 或更高版本登录后刷新。')
    : t('No quota data reported','未提供额度数据')))
  if (p.reason) info.append(el('small','',p.reason))
  info.hidden = false
  const box = group.getBoundingClientRect(), w = info.offsetWidth, h = info.offsetHeight
  // Keep all compact targets reachable and visible while moving between them.
  const anchor=monitorCollapsed ? $('monitor').getBoundingClientRect() : box
  const right=anchor.right+(monitorCollapsed?6:14)
  const beside = right+w+8 <= innerWidth
  info.style.left = (beside ? right : Math.max(8,Math.min(box.left,innerWidth-w-8)))+'px'
  info.style.top = Math.max(8,Math.min(innerHeight-h-8,beside ? box.bottom-h : anchor.top-h-6))+'px'
  info.dataset.provider = p.id
}
function hideMetricInfo() {
  $('metricInfo').hidden = true
}
function renderStats() {
  const stats = $('stats')
  const info = $('metricInfo')
  const shown = !info.hidden && info.dataset.provider
  hideMetricInfo()
  harnessPrefs.render()
  clearTimeout(quotaExpiry)
  let earliest=Infinity
  stats.classList.toggle('compact',monitorCollapsed)
  const toggle=$('toggleMonitor')
  toggle.setAttribute('aria-expanded',String(!monitorCollapsed))
  toggle.title=monitorCollapsed ? t('Expand · Lowest remaining quota shown','展开 · 当前显示最低剩余额度') : t('Collapse','折叠')
  const shownProviders=providers.filter(harnessPrefs.displayed)
  if (!shownProviders.length) {
    stats.replaceChildren(el('div','note',providers.length ? t('All hidden','全部已隐藏') :
      t('No harnesses detected','未检测到智能体')))
    clearTimeout(statsTimer)
    return
  }
  shownProviders.forEach((p,i) => {
    let group = stats.children[i]
    if (group?.dataset.provider !== p.id) {
      const next = el('div','metricGroup')
      next.dataset.provider = p.id
      next.tabIndex = 0
      next.setAttribute('role','group')
      next.setAttribute('aria-label',p.name)
      next.setAttribute('aria-describedby','metricInfo')
      if (group) group.replaceWith(next)
      else stats.append(next)
      group = next
    }
    const quotas=activeQuotas(p)
    for (const q of quotas) if (q.reset) earliest=Math.min(earliest,q.reset*1000)
    group.onmouseenter = group.onfocus = () => showMetricInfo(group,p)
    group.onmouseleave = group.onblur = hideMetricInfo
    if (monitorCollapsed) {
      const left=balance(quotas)
      group.setAttribute('aria-label',p.name+' · '+(left==='—' ? t('No quota data reported','未提供额度数据') :
        t(left+' remaining','剩余 '+left)))
      group.replaceChildren(harnessIcon(p.id),el('span',left==='—'?'unknown':'',left))
      return
    }
    group.setAttribute('aria-label',p.name)
    const row = el('div','metrics'+(p.available ? ' ready' : ''))
    const windows = el('div',quotas.length ? 'quotaWindows' : 'quotaWindows unknown')
    row.append(harnessIcon(p.id),el('i','dot'),el('b','',p.name),windows)
    if (!quotas.length) windows.textContent='—'
    for (const item of quotas) {
      const line = el('div',item.label?.length>4 ? 'quota long' : 'quota')
      const track = el('div','track')
      const fill = el('div')
      fill.style.width = Math.max(0,Math.min(100,item.remaining))+'%'
      track.append(fill)
      const label = el('span','',item.label)
      line.append(label,track,el('span','',Math.round(item.remaining)+'%'))
      windows.append(line)
    }
    group.replaceChildren(row)
  })
  if (visible && Number.isFinite(earliest)) quotaExpiry=setTimeout(renderStats,Math.min(2147483647,Math.max(1,earliest-Date.now()+1)))
  while (stats.children.length > shownProviders.length) stats.lastElementChild.remove()
  if (shown) Array.from(stats.children).find(g=>g.dataset.provider===shown)?.onmouseenter()
  clearTimeout(statsTimer)
  if (visible && (busy(current) || sessions.some(busy))) statsTimer = setTimeout(attempt(refreshStats),8000)
}
// Qoder advertises levels for just one model per ACP session. Discover
// selected models lazily, including those used by saved and temporary agents.
const effortLookups = new Set()
function loadEfforts(p,model) {
  if (p?.id!=='qoder' || !p.qoderModelFlag || !model || !p.models?.includes(model) ||
      p.discovering || p.signingIn || !visible || p.modelEfforts?.[model] || effortLookups.has(model)) return
  effortLookups.add(model)
  api('stats',{qoderModel:model}).then(result=>{
    if (result.deferred) effortLookups.delete(model)
  }).catch(()=>effortLookups.delete(model))
}
async function refreshStats(manual = false) {
  if (!visible || !hostOnline || $('refresh').disabled) return
  $('harnessRefresh').disabled = $('refresh').disabled = true
  try {
    const result = await api('stats',manual ? {refresh:true} : {})
    providers = result.providers
    $('teamDialog').redraw?.()
    if ($('manageService').getAttribute('aria-pressed') !== 'true') $('settingsContent').redraw?.()
    if (manual) effortLookups.clear()
    renderStats()
    controls()
    if (manual) await crew.load()
    return result
  } finally { $('harnessRefresh').disabled = $('refresh').disabled = false }
}
function usage() {
  const {used,size} = current || {}
  const valid = size > 0 && used >= 0 && used != null
  const percent = valid ? Math.min(100,100*used/size) : 0
  const label = valid
    ? t('Context used ','已用上下文 ')+percent.toFixed(1)+'%\n'+used.toLocaleString()+' / '+size.toLocaleString()+
      ' tokens\n'+t('Remaining ','剩余 ')+Math.max(0,size-used).toLocaleString()+' tokens'
    : t('No context usage reported','未报告上下文用量')
  const ring = $('usage')
  const compacting = busy(current) && current.compacting === true
  const detail = compacting ? t('Compacting context…','正在压缩上下文…')+'\n'+label : label
  ring.classList.toggle('compacting',compacting)
  ring.style.setProperty('--fill',percent+'%')
  ring.setAttribute('aria-label',detail)
  ring.firstElementChild.textContent = detail
}
function choose(key, rows, disabled) {
  const select = $(key)
  const item = rows.find(([id]) => id === selected[key]) || rows[0]
  if (!item) return
  const signature = JSON.stringify(rows)
  if (signature !== select.dataset.options) {
    select.dataset.options = signature
    select.replaceChildren(...rows.map(([id,name,,unavailable]) => {
      const opt = new Option(name,id)
      opt.disabled = !!unavailable
      return opt
    }))
  }
  select.value = item[0]
  select.disabled = disabled
  select.setAttribute('aria-label',word(key))
  select.previousElementSibling.textContent = item[2] || item[1]
  const parent = select.parentElement
  if (key==='cwd') {
    const symbol = hasWorktree(current) ? 'git' : 'folder'
    if (parent.dataset.icon!==symbol) {
      parent.dataset.icon=symbol
      parent.querySelector('svg')?.replaceWith(icon(symbol))
    }
  }
  parent.classList.toggle('locked',disabled)
  parent.tabIndex = disabled ? -1 : 0
  parent.setAttribute('aria-disabled',String(disabled))
  const title = key === 'cwd' && defaultDirectory && item[0] === defaultDirectory ? 'default · ~/Documents/aihub/' : item[1]
  parent.title = word(key)+' · '+title+(disabled && current && (key === 'provider'||key === 'cwd')
    ? t(' (locked for this chat)','（会话已绑定）') : '')
}
let progressTimer, activity
function updateProgress() {
  const bar = $('progress'), running = busy(current)
  bar.hidden = !running
  const compacting = running && current.compacting === true && current.status!=='waiting'
  bar.classList.toggle('compacting',compacting)
  clearTimeout(progressTimer)
  if (!visible || !running) return
  const elapsed = Math.max(0,Math.floor(Date.now()/1000 - current.updated)) || 0
  bar.querySelector('time').textContent = Math.floor(elapsed/60)+':'+String(elapsed%60).padStart(2,'0')
  const stage = current.status === 'waiting' ? 'waiting' : activity?.stage
  const label = stage === 'waiting' ? (permission?.kind==='question' ?
    t('Waiting for your reply','等待你回答') : t('Waiting for approval','等待授权')) :
    compacting ? t('Compacting context…','正在压缩上下文…') :
    stage === 'thinking' ? t('Thinking…','正在思考…') :
    stage === 'tool' ? t('Running tools…','正在执行工具…') :
    stage === 'output' ? t('Receiving output','正在接收输出')+' · '+Math.ceil(activity.bytes/1024)+' KB' :
    stage === 'writing' ? t('Writing…','正在回复…') :
    (selectedProvider()?.name || '') + t(' is working…',' 正在处理…')
  const text = bar.querySelector('span')
  if (text.textContent !== label) text.textContent = label
  progressTimer = setTimeout(updateProgress,1000)
}
// A plug-in suggests settings, never a host or access mode. Reconcile with
// the current catalog on refresh, including delayed discovery and recall.
// A user choice replaces that part of the suggestion permanently.
function overrideDraftTarget(key) {
  if (!draftTarget || current) return
  if (key==='cwd') delete draftTarget.cwd
  else if (key==='provider' || key==='model') {
    delete draftTarget.harness
    delete draftTarget.model
  }
}
function resolveDraftTarget(choices) {
  const review = $('draftReview')
  review.hidden = true
  if (current || !draftTarget) return
  const {cwd,harness,model} = draftTarget
  const warn = (key,message) => {
    review.dataset.field = key
    review.textContent = message
    review.hidden = false
  }
  if (cwd) {
    // Foundation exposes /var and /tmp where the local service returns
    // canonical /private paths. Never translate paths on remote hosts.
    const path = !isRemoteHost() && /^\/(?:var|tmp|etc)(?:\/|$)/.test(cwd) ? '/private'+cwd : cwd
    if (path===defaultDirectory || directories.includes(path)) {
      if (selected.cwd!==path) explorer.reset()
      selected.cwd = path
      selected.groupId = isRemoteHost() ? groups.find(g=>g.cwd===path)?.id || '' : ''
    } else warn('cwd',t('Confirm folder on this host · ','确认此主机上的目录 · ')+cwd)
  }
  if (!harness && !model) return
  const matches = choices.filter(p=>harness ? p.id===harness : p.models?.includes(model))
  const p = matches.length===1 ? matches[0] : null
  if (p && selected.provider!==p.id) {
    Object.assign(selected,{provider:p.id,mode:undefined,leadAgent:undefined})
    harnessPrefs.fresh()
  }
  if (!p || model && !p.models?.includes(model)) {
    if (review.hidden) warn('model', (matches.length>1
      ? t('Choose a harness for this model · ','多个 Harness 支持此模型，请选择 · ')
      : t('Unavailable on this host. Choose a model · ','此主机暂不可用，请选择模型 · '))+
      [harness,model].filter(Boolean).join(' / '))
  } else if (model && (selected.model!==model || selected.autoModel!==false)) {
    harnessPrefs.pick(p,model)
  }
}
function controls() {
  // Filter the composer, not the host catalog. A bound chat must never
  // switch providers when its harness is hidden or uninstalled.
  const choices = providers.filter(p => harnessPrefs.displayed(p) && (!current || current.provider===p.id))
  resolveDraftTarget(choices)
  let p = selectedProvider()
  if (!current && (p ? !harnessPrefs.displayed(p) : !selected.leadAgent)) {
    p = choices[0]
    selected = {cwd:selected.cwd,groupId:selected.groupId,provider:p?.id}
  }
  const lock = submitting || loading || !hostOnline
  const running = busy(current)
  if (running) $('messages').querySelector('.userMeta .retry')?.remove()
  harnessPrefs.apply(p)
  if (!running && !lock) loadEfforts(p,selected.model)
  // A remote catalog may start out incomplete. Follow it for a fresh
  // draft only, never for an existing chat or after a manual selection.
  if (!current && p && (selected.mode == null || isRemoteHost() && selected.autoMode && !selected.leadAgent)) {
    selected.mode = p.defaultChatMode || ''
    selected.autoMode = true
  }
  const dirs = [...new Set([defaultDirectory,selected.cwd,...directories].filter(Boolean))]
  const agents = p && choices.length ? choices.map(p => [p.id,p.name]) :
    [['',current ? t('Unavailable','不可用') : t('No harness','无可用智能体')]]
  choose('provider',agents,!!current || lock || !p)
  choose('cwd',[
    ...(!selected.cwd ? [['',t('Choose folder','选择目录'),'',true]]:[]),
    ...dirs.map(dir => [dir,!isRemoteHost() && dir === defaultDirectory ? 'default' : dir,folderLabel(dir)]),['+',t('Add directory…','新增目录…')]
  ],!!current || lock)
  for (const key of ['model','effort','mode']) {
    const opts = key === 'mode' ? p?.chatModes || p?.modes : key === 'effort' ? p?.modelEfforts?.[selected.model || p?.preferredModel] || p?.efforts : p?.[key+'s']
    // A live capability refresh can retire a cached model or change its reasoning options.
    if (opts?.length && selected[key] && !opts.includes(selected[key]) &&
        !(current?.forkSeq && selected[key] === current[key] && key !== 'mode')) selected[key] = ''
    const rows = [...new Set([...(opts||[]),selected[key]].filter(Boolean))]
      .map(s => [s,key === 'mode' && fullAccess(p,s) ? t('Full Access','完全访问 (Full Access)') :
        key === 'model' && Object.hasOwn(p?.modelLabels || {},s) ? p.modelLabels[s] : s])
    const preferred = key === 'model' ? p?.modelLabels?.[p?.preferredModel] :
      key === 'effort' && (!selected.model || selected.model === p?.preferredModel) ? p?.preferredEffort : ''
    const label = key === 'mode' ? t('Harness default','智能体默认模式') : t('Default ','默认')+word(key)+(preferred ? ' · '+preferred : '')
    const onlyFull = p?.id === 'pi' && key === 'mode' && opts?.length===1 && fullAccess(p,opts[0])
    const explicitMode = onlyFull || isRemoteHost() && key === 'mode' && selected.mode && opts?.includes(p.defaultChatMode)
    choose(key,explicitMode ? rows : [['',label,preferred || word(key)],...rows],lock || running || onlyFull || !opts?.length)
    if (!opts?.length) {
      const qoder = key==='effort' && p?.id==='qoder'
      $(key).parentElement.title = p?.discovering ? t('Loading options…','正在加载选项…') :
        qoder && (selected.model || p.preferredModel)==='auto' && p.models?.includes('ultimate') ?
          t('Auto manages reasoning. Choose Ultimate to adjust effort.','Auto 自动管理思考强度。选择 Ultimate 可手动调节。') :
        qoder ? t('No levels reported for this model. Choose another model or refresh.','该模型未返回思考档位，请切换模型或刷新。') :
        t('No options reported. Check sign-in and refresh models and usage.','智能体未返回选项。请检查登录状态并刷新模型和用量。')
    }
  }
  picker.sync(p,lock || running,choices)
  const mode = $('mode').parentElement
  mode.classList.toggle('elevated',fullAccess(p,selected.mode))
  if (fullAccess(p,selected.mode)) mode.title += t(
    ' · May run commands, access the network and modify files outside this folder without individual approvals.',
    ' · 可不经逐次确认执行命令、联网并修改工作目录外的文件。')
  const group = !current && groups.find(g=>g.id===selected.groupId)
  const title = current?.title || draftTitle || (group ? word('start')+' · '+group.name : word('start'))
  $('title').textContent = title
  $('title').title = title
  const login = $('signIn')
  // A restored chat can render before the initial discovery request starts.
  const checkingLogin = p?.signedIn == null && ($('reconnect').disabled || p?.checkingLogin)
  login.hidden = isRemoteHost() || !loginAction(p) || !p.available || p.signedIn === true || !!checkingLogin
  login.disabled = lock || running || !!p?.signingIn
  login.textContent = p?.signingIn ? t('Signing in…','等待授权…') : t('Sign in to ','连接 ')+(p?.name || '')
  tip(login,p?.id === 'antigravity' ? t('Continue with Google in your browser','在浏览器中使用 Google 账号授权')
    : t('Authorize Qoder in your browser','在浏览器中授权 Qoder'))
  $('export').disabled = !current || lock
  $('prompt').disabled = lock
  $('harnessConfig').disabled = $('hubSchedules').disabled = $('hubSettings').disabled = !hostOnline
  $('tokenStats').hidden = !tokenSupport
  $('tokenStats').disabled = !hostOnline || !tokenSupport
  $('contexts').inert = lock
  $('context').disabled = $('attachFiles').disabled = lock
  if (attachments.length) updateAttachmentLabels()
  $('newSession').disabled = $('compactNew').disabled = lock
  updateProgress()
  renderRecovery()
  $('stopTurn').hidden = !running
  $('stopTurn').disabled = lock
  tip($('send'),running ? t('Steer current task','追加指令') : word('send'))
  const native = p?.id === 'codex' || p?.steering
  $('hint').textContent = !hostOnline ? '' : permission?.kind==='question' ? t('⌘ Enter to submit answers','⌘ 回车提交回答')
    : current?.status === 'waiting' ? t('Handle the approval before sending','请先处理授权请求，再发送消息')
    : running ? native ? t('Enter to steer the current task','回车追加指令，继续当前任务')
      : t('Enter to interrupt this response and continue in the same chat','回车追加指令，将中断本轮回复并在原会话继续')
    : !p ? (current
    ? t('The original harness is missing. You can still read or export this chat.','原智能体未安装，仍可查看和导出此会话。')
    : providers.length && !choices.length ? t('Show a harness in Harness preferences to start a chat.','请在「Harness 设置」中显示至少一个 Harness 后再开始对话。')
    : t('Install a supported CLI, then refresh usage.','安装受支持的 CLI 后，请刷新用量。'))
    : !selected.cwd ? t('Choose a working directory to begin','请先选择工作目录')
      : current?.status === 'interrupted' ? t('Interrupted · Review progress before continuing','已中断，请核对进度后继续')
        : t('Enter to send · Shift + Enter for a new line','回车发送 · Shift + 回车换行')
  crew.renderTeam()
  canSend()
  usage()
}
function canSend() {
  const empty = !attachments.length && !$('prompt').value.trim()
  $('send').hidden = busy(current) && empty
  $('send').disabled = !$('draftReview').hidden || !hostOnline || (!current && crew.staleLead()) || submitting || loading || empty || current?.status === 'waiting' ||
    (!busy(current) && (!selectedProvider()?.available || selectedProvider()?.signingIn || !selected.cwd))
}
async function refresh() {
  if (!visible || !hostOnline) return
  const request = ++stateRequest
  const query=$('search').value.trim()
  const state = await api('state',{query,includeActivity:!!query})
  if (request !== stateRequest) return
  harnessPrefs.receive(state.harnessSettings)
  ;({groups,sessions,providers,directories} = state)
  taskSummary.source(state.taskSessions)
  continuity = !isRemoteHost() && state.continuity===true
  profileSupport = !isRemoteHost() || !!state.agentProfiles
  tokenSupport = !isRemoteHost() || state.tokenUsage===true
  if (!tokenSupport) tokenStats.close()
  defaultDirectory = state.defaultDirectory || ''
  if (!current && isRemoteHost() && selected.cwd && !directories.includes(selected.cwd)) selected.cwd = defaultDirectory
  if (!current && selected.groupId && !groups.some(g=>g.id===selected.groupId)) selected.groupId = ''
  $('teamDialog').redraw?.()
  if ($('manageService').getAttribute('aria-pressed') !== 'true') $('settingsContent').redraw?.()
  if (!selected.cwd) selected.cwd = defaultDirectory || state.project || directories[0] || ''
  const session = current && sessions.find(s => s.id === current.id)
  if (session) {
    if (current.forkSeq && current.forkSource !== session.forkSource) {
      current.forkSource = session.forkSource
      const row = messages.get(current.forkSeq)?.node
      if (row?.querySelector('.branchOrigin')) {
        row.querySelector('.branchOrigin').remove()
        branchMarker(row)
      }
    }
    syncOptions(session)
    Object.assign(current,session)
    if (permission && session.status !== 'waiting' && permission.blocking!==false) {
      permission = null
      renderPermission()
    }
  }
  renderSessions()
  renderStats()
  controls()
  crew.schedule()
}
function refreshSoon(delay = 90) {
  // A remote subscription can report changes while the initial directory
  // request is in flight. Don't supersede the snapshot used for restoration.
  if (loadingHost) { hostChangedDuringLoad = true; return }
  clearTimeout(stateTimer)
  if (visible) stateTimer = setTimeout(attempt(refresh),delay)
}

function actions(text,source='code') {
  const ops=source==='user' ? ['copy'] : ['copy','insert','diff']
  const items = ops.filter(op=>op !== 'diff' || !isRemoteHost()).map(op => button(op === 'insert'?'tabs':op,word(op),async () => {
    const options={text}
    if (op==='diff') options.id=current?.id
    if (op==='insert' && (source==='reply' || source==='mermaid')) {
      options.preview=true
      if (source==='mermaid') options.syntax='Mermaid'
    }
    await api(op,options)
    if (op === 'copy') notify(t('Copied','已复制'))
  }))
  if (source==='reply') items.push(button('pad',word('appendPad'),()=>scratchpad.append(text)))
  return items
}
function memoryAction(text,kind) {
  const save = button('book',word(kind === 'memory' ? 'remember' : kind),async () => {
    const result = await api('saveMemory',{text,kind})
    if (result.saved && memoryMode && !$('preview').hidden) await loadMemory()
    if (result.saved === true) notify(kind === 'forget' ? t('Removed from global memory.','已从全局记忆移除。') : t('Global memory updated.','全局记忆已更新。'))
    if (result.saved === false) notify(t('Already in global memory.','全局记忆中已有这条内容。'))
  },true)
  save.className = 'remember'
  return save
}
const openWeb = attempt(url => LT.openWebLink(url))
function rich(text, base = '', memoryAction, workspace = false) {
  return markdown(text,{actions,base,memoryAction:isRemoteHost()?undefined:memoryAction,openWeb,
    open:attempt((path,alt) => workspace ? explorer.open(path) : openFile(path,false,alt || !!base))})
}
function toolLabel(text) {
  const labels = {commandExecution:t('Command','命令'),fileChange:t('Edit','编辑'),webSearch:t('Search','搜索'),
    mcpToolCall:t('Tool','工具'),dynamicToolCall:t('Tool','工具')}
  return text.replace(/^((?:✕ )?)(\w+) · (.*)$/,(_,mark,type,name) =>
    mark+(name === 'aihub' ? t('Agent collaboration','多智能体协作') :
      (Object.hasOwn(labels,type) ? labels[type] : type)+' · '+name))
}
// DSH emits an append-only trace. A result may follow several other calls.
// Only create the potentially large detail DOM when the disclosure is open.
function toolTrace(lines) {
  const calls = new Map()
  for (const line of lines) {
    const match = /^(↳ |✕ )?#(\d+)(?: (.*))?$/.exec(line)
    if (!match) return null
    const [,mark,id,body=''] = match
    let call = calls.get(id)
    if (!call) {
      call = {id,name:'#'+id,input:'',output:[]}
      calls.set(id,call)
    }
    if (!mark) call.name = body
    else if (mark==='✕ ') call.failed = true
    else if (body==='…') call.limited = true
    else {
      const detail = /^(Input|Output) (.*)$/.exec(body)
      if (!detail) return null
      try {
        const text = JSON.parse(detail[2])
        if (typeof text!=='string') return null
        if (detail[1]==='Input') call.input = text
        else call.output.push(text)
      } catch { return null }
    }
  }
  return [...calls.values()]
}
function toolText(value) {
  return value==null ? '' : typeof value==='string' ? value : JSON.stringify(value)
}
function toolFields(item, prior, id) {
  const d = item.detail || {}, meta = item.metadata || {}
  const {type,output,result,log,content,exitCode,...args} = d
  if (type==='write' && content!=null) args.content = content
  const input = meta.input ?? d.input ?? (type!=='unknown' && Object.keys(args).length ? args : null)
  const text = toolText(meta.output ?? output ?? result ?? log ?? (type==='write' ? null : content))
  const error = toolText(item.error)
  return {id,name:item.name || prior?.name || 'tool',status:item.status,failed:item.status==='failed',
    input:toolText(input) || prior?.input || '',output:text ? [text] : prior?.output || [],
    error:error && !text.startsWith(error) ? error : '',exitCode,limited:meta.limited===true}
}
// Each contiguous run owns one <details>. Updates look up the original call
// even when another tool, a text message or a page boundary intervenes.
function toolRuns() {
  const calls = new Map()
  let tail
  return m => {
    const key = m.tool?.callId
    if (!key) { tail = null; return null }
    let run = calls.get(key)
    if (!run) {
      if (!tail) tail = {seq:m.seq,trace:[]}
      run = {owner:tail,index:tail.trace.length}
      calls.set(key,run)
    }
    const {owner,index} = run
    owner.trace[index] = toolFields(m.tool,owner.trace[index],index+1)
    return owner
  }
}
let addTool = toolRuns()
function traceSummary(call) {
  let hint = ''
  try {
    const args = JSON.parse(call.input)
    hint = [args?.description,args?.command,args?.file_path,args?.filePath,args?.path,args?.name,args?.pattern,args?.query,args?.url]
      .find(s=>typeof s==='string' && s.trim()) || ''
  } catch {}
  return call.name + (hint ? ' · '+hint.split('\n',1)[0].slice(0,160) : '')
}
function traceBody(box,calls) {
  const body = el('div','trace')
  box.append(body)
  function show() {
    if (!box.open || body.childElementCount) return
    for (const call of calls) {
      const row = el('section')
      row.append(el('strong','',call.name),el('small','','#'+call.id))
      if (call.failed) row.append(el('small','',t('Failed','失败')))
      if (call.status==='running') row.append(el('small','',t('Running','运行中')))
      if (call.status==='canceled') row.append(el('small','',t('Canceled','已取消')))
      if (Number.isInteger(call.exitCode)) row.append(el('small','',t('Exit ','退出码 ')+call.exitCode))
      const field = (label,value) => {
        const line = el('div')
        line.append(el('span','',label),el('pre','',value))
        row.append(line)
      }
      if (call.input) field(t('Input','入参'),call.input)
      if (call.output.length) field(t('Result','结果'),call.output.join('\n') || t('Completed without text output','已完成，无文本输出'))
      if (call.error) field(t('Error','错误'),call.error)
      if (call.limited) row.append(el('small','',t('Preview limit reached','已达预览上限')))
      body.append(row)
    }
  }
  if (box.open) show()
  else box.addEventListener('toggle',show)
}
function steps(m, prior) {
  const box = el('details'), head = el('summary')
  const lines = m.text.trim().split('\n').filter(Boolean)
  const plan = m.role === 'plan', summary = m.role === 'summary'
  const trace = m.run?.trace ?? (m.role==='tool' && /^(?:↳ |✕ )?#\d+\b/.test(lines[0]) ? toolTrace(lines) : null)
  const last = lines.at(-1) || ''
  const failed = trace ? trace.some(c=>c.failed) : lines.some(s=>s.startsWith('✕'))
  const actions = trace?.length ?? lines.filter(s=>!s.startsWith('↳') && !s.startsWith('✕')).length
  let title = summary ? t('Summary','进度摘要') : plan ? t('Plan','计划') :
    actions > 1 ? t(actions+' actions',actions+' 项操作') : t('Tool','工具')
  if (plan) title += ' '+lines.filter(s=>s.startsWith('✓')).length+'/'+lines.length
  if (failed) title += t(' · Failed',' · 有失败')
  const detail = plan ? lines.find(s=>s.startsWith('›'))?.slice(2) || last.slice(2) : summary ? last : trace ? traceSummary(trace.at(-1)) : toolLabel(last)
  head.append(icon(plan ? 'check' : summary ? 'star' : 'code'),el('strong','',title),
    el('span','',detail),icon('next'))
  box.append(head)
  box.open = prior?.querySelector('details')?.open ?? false
  if (trace) traceBody(box,trace)
  else box.append(el('div','plain',plan || summary ? m.text : lines.map(toolLabel).join('\n')))
  return box
}
const answerRole = role => role === 'assistant' || role === 'commentary'
let messageDay, midnightTimer
function setMessageTime(stamp, date, today) {
  const clock = date.toTimeString().slice(0,8)
  const prefix = date.toDateString() === today ? '' :
    [date.getFullYear(), date.getMonth()+1, date.getDate()].map(n=>String(n).padStart(2,'0')).join('-')+' '
  stamp.textContent = prefix+clock
  stamp.title = date.toLocaleDateString()+' '+clock
}
function messageTime(sentAt) {
  const date = new Date(sentAt*1000)
  const stamp = el('time')
  stamp.dateTime = date.toISOString()
  setMessageTime(stamp,date,new Date().toDateString())
  return stamp
}
// Use the next local midnight, including days with a daylight-saving change.
function refreshMessageDay() {
  clearTimeout(midnightTimer)
  if (!visible) return
  const now = new Date()
  const today = now.toDateString()
  if (today !== messageDay) {
    messageDay = today
    for (const stamp of $('messages').querySelectorAll('.userMeta time,.replyMeta time'))
      setMessageTime(stamp,new Date(stamp.dateTime),today)
  }
  const next = new Date(now.getFullYear(),now.getMonth(),now.getDate()+1)
  midnightTimer = setTimeout(refreshMessageDay,next-now)
}
function duration(elapsed) {
  if (elapsed < 1) return '<1s'
  const total = Math.floor(elapsed), minutes = Math.floor(total/60)
  return (minutes >= 60 ? Math.floor(minutes/60)+'h ' : '')+
    (minutes ? minutes%60+'m ' : '')+total%60+'s'
}
function replyMeta(sentAt,elapsed) {
  const meta = el('span','replyMeta')
  meta.append(messageTime(sentAt))
  if (Number.isFinite(elapsed)) meta.append(el('span','',t('Took ','用时 ')+duration(elapsed)))
  return meta
}
function messageNode(m,streaming,prior) {
  const node = el('article',m.role)
  node.dataset.seq = m.seq
  if (answerRole(m.role)) {
    const answer = el('div','answer')
    if (streaming) {
      answer.classList.add('plain')
      appendStream(answer,m.text,0,openWeb)
    } else answer.append(rich(m.text,'',memoryAction))
    node.append(answer)
  } else if (m.role === 'user') {
    const meta = el('div','userMeta')
    if (Number.isFinite(m.sentAt)) meta.append(messageTime(m.sentAt))
    meta.append(...actions(m.text,'user'))
    node.append(el('div','userBubble',m.text),meta)
  } else if (m.role==='handoff') {
    const box=el('details')
    node.classList.add('steps')
    box.append(el('summary','',t('Shared context','交接内容')),el('div','plain',m.text))
    node.append(box)
    branchMarker(node)
  } else if (['tool','summary','plan'].includes(m.role)) {
    node.classList.add('steps')
    node.append(steps(m,prior))
  } else node.textContent = m.text
  return node
}
async function forkChat(seq,transfer={}) {
  if (loading || submitting || !current || !messages.has(seq) || (!isRemoteHost() && !messages.get(seq).forkable)) return
  const id = current.id, epoch=hostEpoch
  if (!isRemoteHost() && !continuity) throw Error('AI_RESTART_REQUIRED')
  const sourceMode=current.mode ?? selected.mode
  const full=fullAccess(selectedProvider(),sourceMode)
  const prefix = t('Branch · ','分支 · ')
  const title = prefix + Array.from(current.title.replace(/^(Branch|分支) · /,'')).slice(0,90).join('')
  loading = true
  controls()
  let result
  try {
    if (isRemoteHost()) {
      const target=transferTargets().find(p=>p.id===transfer.provider)
      if (!target || !transfer.handoff) throw Error('AI_PROVIDER_UNAVAILABLE')
      if (full && !target.fullAccessMode) throw Error('AI_FULL_ACCESS_UNAVAILABLE')
      const mode=full ? target.fullAccessMode :
        target.modes?.find(m=>m===sourceMode && !fullAccess(target,m)) || target.modes?.find(m=>m==='read-only') || ''
      if (!full && !mode && target.fullAccessMode) throw Error('AI_MODE_UNAVAILABLE')
      const draft=t('Previous conversation (quoted context only)','历史对话（仅作为引用）')+'\n'+transfer.handoff+'\n\n'+t('Next request','接下来的要求')+'\n'
      result=await api('create',{provider:target.id,cwd:current.cwd,groupId:current.groupId||'',mode,title,draft,
        model:transfer.model,effort:transfer.effort})
      if (full && !fullAccess(target,result.mode)) throw Error('AI_FULL_ACCESS_UNAVAILABLE')
    } else result = await api('fork',{id,seq,title,...transfer})
    collapsed.delete(current.groupId ? 'g'+current.groupId : current.cwd)
    $('search').value = ''
  } finally {
    if (epoch===hostEpoch) {
      loading = false
      controls()
    }
  }
  await openSession(result.id)
  refreshSoon(0)
  if (current?.id !== result.id) return
  $('prompt').focus()
}
function branchMarker(node) {
  const marker = el('div','branchOrigin')
  const source = current.forkSource
  const label = t('Branched from','分支来自')
  if (source) {
    const name = sessions.find(s=>s.id===source)?.title || t('Original chat','原会话')
    const link = button('fork',label+' '+name,() => openSession(source),true)
    link.append(icon('next'))
    marker.append(link)
  } else marker.append(icon('fork'),el('span','',t('Branch point','分支起点')))
  node.append(marker)
}
function decorate() {
  const nodes = $('messages')
  const remoteFork=isRemoteHost() && !busy(current) && transferTargets().length>0
  nodes.querySelector('.userMeta .retry')?.remove()
  let lastPrompt
  for (const message of messages.values()) {
    const {role,text,node,streaming,forkable,seq,sentAt,elapsed} = message
    if (role === 'user') lastPrompt = message
    if (role !== 'assistant' || streaming) continue
    let tools = node.querySelector(':scope > .tools')
    if (!tools) {
      tools = el('div','tools')
      tools.append(...actions(text,'reply'))
      node.append(tools)
    }
    const canFork=isRemoteHost() ? remoteFork &&
      (Number.isFinite(elapsed) || node.nextElementSibling?.classList.contains('user') || !node.nextElementSibling) : forkable
    if (!canFork) tools.querySelector('.fork')?.remove()
    if (canFork && !tools.querySelector('.fork')) {
      const fork = button('fork',word('fork'),() => branchOptions(fork,seq))
      fork.className = 'fork'
      tools.classList.add('replyActions')
      tools.insertBefore(fork,tools.querySelector('.replyMeta'))
    }
    if (Number.isFinite(sentAt) && !tools.querySelector('.replyMeta')) {
      tools.classList.add('replyActions')
      tools.append(replyMeta(sentAt,elapsed))
    }
    if (seq === current?.forkSeq && !node.querySelector('.branchOrigin')) branchMarker(node)
  }
  if (lastPrompt?.text && !busy(current) && lastPrompt.seq > (current?.forkSeq || 0)) {
    if (continuity && ['interrupted','error'].includes(current.status)) return
    const retry = button('refresh',word('retry'),() => send(lastPrompt.text))
    retry.className = 'retry'
    lastPrompt.node.querySelector('.userMeta').append(retry)
  }
}
function merge(page, replace = false) {
  if (replace) {
    activity = page.activity
    current.compacting = page.compacting===true
  }
  const body = document.createDocumentFragment()
  const data = new Map()
  addTool = toolRuns()
  const rows = replace ? page.messages : [...page.messages,...messages.values()]
  for (const m of rows) {
    const run = addTool(m)
    data.set(m.seq,{...m,run,node:null})
  }
  for (const m of data.values()) {
    if (m.run && m.run.seq!==m.seq) continue
    const prev = messages.get(m.seq)
    const streaming = (replace ? page.activeSeq===m.seq : m.streaming) && answerRole(m.role)
    const keep = !m.run && prev?.node && prev.text===m.text && !!prev.streaming===!!streaming
    m.node = keep ? prev.node : messageNode(m,streaming,prev?.node)
    m.streaming = streaming
    body.append(m.node)
  }
  messages = data
  $('messages').replaceChildren(body)
  $('more').hidden = !page.more
  decorate()
  crew.schedule()
}
function bottom() {
  const feed = $('feed')
  return feed.scrollHeight - feed.scrollTop - feed.clientHeight < 70
}
function scrollLatest() {
  $('feed').scrollTop = $('feed').scrollHeight
  $('latest').hidden = true
}
function upsert(m) {
  const follow = bottom() || m.role === 'user'
  const run = addTool(m)
  const prev = messages.get(run?.seq ?? m.seq)
  if (run) {
    if (run.seq!==m.seq) messages.set(m.seq,{...m,run})
    m = run.seq===m.seq ? {...m,run} : prev
  }
  const streaming = answerRole(m.role)
  if (!prev) {
    // Render completed paragraphs as Markdown as soon as the next step starts.
    const last = messages.get(Number($('messages').lastElementChild?.dataset.seq))
    if (last?.streaming) finishMessage(last)
  }
  if (streaming) activity = {stage:'writing'}
  else if (m.role !== 'tool') activity = null
  updateProgress()
  let node
  if (prev && prev.streaming && m.text.startsWith(prev.text)) {
    node = prev.node
    appendStream(node.firstChild,m.text,prev.text.length,openWeb)
  } else {
    node = messageNode(m,streaming,prev?.node)
    if (prev) prev.node.replaceWith(node)
    else $('messages').append(node)
  }
  messages.set(m.seq,{...m,node,streaming})
  if (follow) scrollLatest()
  else $('latest').hidden = false
}
function finishMessage(m) {
  const node = messageNode(m,false)
  m.node.replaceWith(node)
  m.node = node
  m.streaming = false
}
function finalize() {
  const follow = bottom()
  for (const m of messages.values()) if (m.streaming) finishMessage(m)
  decorate()
  if (follow) scrollLatest()
}
function renderPermission() {
  const panel = $('permission')
  if (questionCard(panel,current?.id,permission,() => attempt(reconcile)())) return
  panel.hidden = !permission
  if (!permission) return
  const id = current.id, requestId = permission.id
  panel.append(el('b','',t('Permission requested','请求授权')),el('p','',permission.text))
  for (const option of permission.options) {
    const item = button('',option.label,async () => {
      if (permissionBusy || current?.id !== id || permission?.id !== requestId) return
      permissionBusy = true
      try {
        await api('approve',{id,requestId,optionId:option.id})
        if (current?.id === id && permission?.id === requestId) {
          permission = null
          renderPermission()
        }
      } finally { permissionBusy = false }
    },true)
    panel.append(item)
  }
}
async function older() {
  if (!current || $('more').disabled) return
  const token = generation, feed = $('feed')
  $('more').disabled = true
  try {
    const page = await api('history',{id:current.id,before:messages.keys().next().value,limit:200})
    if (token !== generation) return
    const height = feed.scrollHeight
    merge(page)
    feed.scrollTop += feed.scrollHeight-height
  } finally { $('more').disabled = false }
}
async function exportChat() {
  if (!current) return
  const {id,title} = current
  let before, page
  const chunks = [], seen = new Set()
  const encoder = new TextEncoder()
  let bytes = encoder.encode('# '+title+'\n\n').length + 1
  do {
    page = await api('history',{id,before})
    const chunk = [...page.messages].reverse().flatMap(m => {
      if (!m.tool?.callId) return ['## '+m.role+'\n\n'+m.text]
      if (seen.has(m.tool.callId)) return []
      seen.add(m.tool.callId)
      const c = toolFields(m.tool)
      return [['## tool',c.name,c.status,c.input,...c.output,c.error].filter(Boolean).join('\n\n')]
    }).reverse().join('\n\n')
    bytes += encoder.encode(chunk).length + (chunks.length ? 2 : 0)
    if (bytes > 2097152) throw Error('REQUEST_TOO_LARGE')
    chunks.push(chunk)
    before = page.messages[0]?.seq
  } while (before && page.more)
  await api('export',{text:'# '+title+'\n\n'+chunks.reverse().join('\n\n')+'\n'})
}

function applyFonts(fonts) {
  if (!fonts) return
  const follow = bottom()
  const root = document.documentElement.style
  root.fontSize = fonts.editor+'px'
  // The interface preference is the base at the editor's reset size.
  // Smaller zoom steps keep controls usable in narrow side panels.
  const ui = Math.min(24,Math.max(10,fonts.ui + (fonts.editor - 14)/2))
  root.setProperty('--ui',ui+'px')
  document.documentElement.classList.toggle('largeUI',ui > 16)
  hideMetricInfo()
  resizePrompt()
  if (follow) scrollLatest()
}
function resizePrompt() {
  const input = $('prompt')
  input.style.height = '0px'
  input.style.height = input.scrollHeight+'px'
  canSend()
}
function promptText() {
  return [$('prompt').value,...attachments.map(a => a.text)].join('\n\n')
}
function tooLarge(text) { return text.length > 524288 || new TextEncoder().encode(text).length > 524288 }
const draftOptions = () => ({...edited(),draftTarget:!current && draftTarget ? {...draftTarget} : undefined,draftTitle:current ? '' : draftTitle,autoModel:selected.autoModel!==false,autoEffort:selected.autoEffort!==false})
function remember() {
  if (loading || !hostOnline) return
  api('remember',{...draftOptions(),id:current?.id||'',draft:promptText()}).catch(report)
}
function save() {
  clearTimeout(draftTimer)
  if (loading || !hostOnline) return
  remember()
  if (tooLarge(promptText())) notify(word('DRAFT_TOO_LARGE'))
  else if (current) api('update',{id:current.id,draft:promptText()}).catch(report)
}
function editedDraft() {
  resizePrompt()
  clearTimeout(draftTimer)
  draftTimer = setTimeout(save,500)
}
function reset(cwd = defaultDirectory,groupId = '') {
  scratchpad.leave()
  schedules.close()
  tokenStats.close()
  picker.close()
  ++generation
  clearTimeout(draftTimer)
  current = permission = activity = null
  draftTitle = ''
  draftTarget = undefined
  delete selected.leadAgent
  harnessPrefs.fresh()
  if (cwd) selected.cwd = cwd
  selected.groupId = groupId
  selected.mode = undefined
  crew.reset()
  explorer.reset()
  files = []
  file = null
  attachments = []
  messages.clear()
  addTool = toolRuns()
  $('contexts').replaceChildren()
  $('messages').replaceChildren()
  $('prompt').value = ''
  $('welcome').hidden = false
  $('latest').hidden = $('more').hidden = true
  memoryMode = false
  togglePreview(false)
  $('previewBody').replaceChildren()
  $('search').value = ''
  if (narrow()) toggleSidebar(false)
  renderPermission()
  renderSessions()
  resizePrompt()
  controls()
}
function newSession(cwd,groupId) {
  if (submitting || loading) return
  save()
  reset(cwd,groupId)
  remember()
  refreshSoon()
  $('prompt').focus()
}
// Only acknowledge the exact completion that has been rendered. History
// queries for export, pagination and hidden tabs never consume an unread reply.
function viewed(explicit = false) {
  if (!visible || !$('padView').hidden || schedules.isOpen() || tokenStats.isOpen() || !current?.unread || !messages.has(current.unread)) return
  if (!explicit && (!document.hasFocus() || document.hidden || !bottom())) return
  const {id,unread} = current
  current.unread = 0
  const row = sessions.find(s => s.id === id)
  if (row?.unread === unread) {
    row.unread = 0
    renderSessions()
  }
  api('markRead',{id,through:unread}).catch(error => { refreshSoon(); report(error) })
}
async function openSession(id, restore = null) {
  if (submitting || loading || !hostOnline) return
  scratchpad.leave()
  schedules.close()
  tokenStats.close()
  const epoch = hostEpoch
  if (id === current?.id) {
    if (current.unread) { scrollLatest(); viewed(true) }
    if (narrow()) toggleSidebar(false)
    return
  }
  // An automatic restore starts on a cleared view. Saving it here would
  // replace this host's last selection before history has even arrived.
  if (!restore) {
    cacheHostDraft()
    save()
  }
  loading = true
  controls()
  try {
    const page = await api('history',{id})
    if (epoch !== hostEpoch) return
    const query = $('search').value
    reset()
    $('search').value = query
    $('welcome').hidden = true
    current = page.session
    if (restore && current.archived) collapsed.delete('archived')
    selected = {provider:current.provider,cwd:workingDir(current)}
    for (const key of ['model','effort','mode']) selected[key] = current[key]
    if (!isRemoteHost() && selected.mode && selected.mode === page.provider?.fullAccessMode) selected.mode = 'full-access'
    patchProvider(page.provider)
    $('prompt').value = restore?.draft ?? current.draft ?? ''
    permission = page.permission
    merge(page,true)
    renderPermission()
    renderSessions()
    if (restore) $('sessions').querySelector('.row.active')?.scrollIntoView({block:'nearest'})
    resizePrompt()
  } finally {
    if (hostEpoch !== epoch) return
    loading = false
    controls()
    if (queuedCompose) attempt(compose)()
  }
  scrollLatest()
  viewed(!restore)
  remember()
}
function patchProvider(provider) {
  if (!provider) return
  providers = providers.map(p => p.id === provider.id ? {...p,...provider} : p)
}
// While the WebKit view was hidden the host can have coalesced any number of events.
async function reconcile() {
  if (!current || !visible || loading) return
  const token = generation
  const page = await api('history',{id:current.id})
  if (token !== generation) return
  const follow = bottom()
  syncOptions(page.session)
  current = page.session
  patchProvider(page.provider)
  permission = page.permission
  merge(page,true)
  renderPermission()
  controls()
  if (follow) scrollLatest()
  viewed()
}
async function send(retry,recovery) {
  if (loading || submitting || !hostOnline) return
  if (!current && !$('draftReview').hidden) return $('draftReview').focus()
  if (!current && crew.staleLead()) return notify(word('AI_HOST_PROFILE_CHANGED'))
  const epoch = hostEpoch
  const steer = busy(current)
  if (steer && (retry || current.status === 'waiting')) return
  const text = retry || promptText()
  const images = retry ? [] : attachments.filter(a=>a.kind==='image').map(({data,mimeType})=>({data,mimeType}))
  if (!isRemoteHost() && !steer && !retry && !attachments.length && crew.command(text)) return
  if (!text.trim() || (!steer && (!selectedProvider()?.available || selectedProvider()?.signingIn || !selected.cwd))) return
  if (tooLarge(text)) throw Error('DRAFT_TOO_LARGE')
  submitting = true
  clearTimeout(draftTimer)
  controls()
  try {
    if (!current) {
      const title = draftTitle || Array.from(text.trim().slice(0,512).replace(/[\x00-\x1f]+/g,' ')).slice(0,60).join('') || selected.provider
      current = await api('create',{...edited(),title,...crew.selection()})
      draftTitle = ''
      draftTarget = undefined
      $('welcome').hidden = true
      $('search').value = ''
      collapsed.delete(current.groupId ? 'g'+current.groupId : current.cwd)
      remember()
    }
    activity = null
    current.updated = Date.now()/1000
    current.status = 'running'
    controls()
    await api('send',{id:current.id,text,recovery,images:images.length ? images : undefined,typed:!retry && attachments.length ? $('prompt').value : undefined,
      ...(steer ? {steer:true} : modelOptions())})
    if (!retry) {
      $('prompt').value = ''
      attachments = []
      renderContexts()
      resizePrompt()
    }
    save()
    scrollLatest()
  } catch (error) {
    if (hostEpoch !== epoch) return
    if (current) {
      if (!steer) current.status = 'error'
      else save()
      attempt(reconcile)()
    }
    throw error
  } finally {
    if (hostEpoch !== epoch) return
    submitting = false
    controls()
    if (queuedCompose) attempt(compose)()
    refreshSoon()
    $('prompt').focus()
  }
}
async function pickFiles() {
  const token = generation
  const {files} = await api('pickAttachments')
  addPickedFiles(files,token)
}
function addPickedFiles(files,token) {
  if (generation !== token || !files?.length || submitting || loading) return
  const items = attachments.concat(files)
  if (items.filter(a=>a.kind).length>8 || items.reduce((sum,a)=>sum+(a.data?.length||0),0)>2097152)
    throw Error('ATTACHMENT_LIMIT')
  if (tooLarge([$('prompt').value,...items.map(a=>a.text)].join('\n\n'))) throw Error('DRAFT_TOO_LARGE')
  attachments = items
  renderContexts()
  editedDraft()
  $('prompt').focus()
}
function updateAttachmentLabels() {
  const p = selectedProvider()
  for (const tag of $('contexts').querySelectorAll('small')) {
    const image = tag.dataset.kind==='image'
    const label = !image || p?.images===false ? t('Path only','仅路径') :
      p?.images ? t('Image','图片') : t('Image or path','图片或路径')
    if (tag.textContent !== label) tag.textContent = label
    tag.title = image ? t('Sends a local path and a preview if the harness accepts images.','发送本地路径，智能体支持图片时一并发送预览图。')
      : t('Only the local path will be sent.','仅发送文件的本地路径。')
  }
}
function renderContexts() {
  function changed() {
    renderContexts()
    editedDraft()
  }
  const list = $('contexts')
  list.replaceChildren(...attachments.map((a,i) => {
    const chip = el('div','chip')
    const image = a.kind==='image'
    const thumb = image && el('img')
    const item = button(image ? '' : 'file',a.name,image ? () => {
      const photo = $('photo'), img = photo.querySelector('img')
      img.src = thumb.src
      img.alt = a.name
      photo.onclose = () => img.removeAttribute('src')
      photo.showModal()
      photo.querySelector('button').focus()
    } : () => ask(a.name,a.text,value => {
      a.text = value
      changed()
    },'',true),true)
    tip(item,t('Review before sending','发送前检查')+' · '+a.name+'\n'+a.text.slice(0,400))
    chip.append(item)
    if (image) {
      thumb.alt = ''
      thumb.src = 'data:'+a.mimeType+';base64,'+a.data
      item.prepend(thumb)
    }
    if (image || a.kind==='path') {
      const tag = el('small')
      tag.dataset.kind = a.kind
      chip.append(tag)
    }
    chip.append(button('close',t('Remove ','移除 ')+a.name,() => {
      attachments.splice(i,1)
      changed()
    }))
    return chip
  }))
  updateAttachmentLabels()
  if (attachments.length > 1) {
    const clear = button('',t('Clear all','全部清空'),() => {
      attachments = []
      changed()
    },true)
    clear.className = 'clear'
    list.append(clear)
  }
}
async function context(source,at) {
  const token = generation
  const result = await api('context',{source,id:current?.id,cwd:selected.cwd})
  if (generation !== token || !result.text) return
  if (tooLarge(promptText()+'\n\n'+result.text)) throw Error('DRAFT_TOO_LARGE')
  const prompt = $('prompt')
  if (typeof at === 'number' && prompt.value[at] === '@') prompt.setRangeText('',at,at+1,'end')
  attachments.push({name:result.name || word(source),text:result.text})
  renderContexts()
  editedDraft()
  prompt.focus()
}
function contextMenu(index) {
  const sources = {selection:'selection',file:'file',tabs:'tabs',git:'git',pick:'folder'}
  const rows = Object.entries(sources).map(([key,symbol]) => [symbol,word(key),at => context(key,at)])
  const p = $('prompt'), text = p.value.slice(p.selectionStart,p.selectionEnd) || p.value
  if (index==null && text.trim()) rows.push(['pad',word('appendPad'),()=>scratchpad.append(text)])
  menu($('context'),rows)
  atIndex = index
}
function composeNewDraft(pending) {
  const epoch=hostEpoch, token=generation
  const accept=()=>{
    if (epoch!==hostEpoch || token!==generation || submitting || loading) return
    save()
    reset()
    const {cwd,harness,model} = pending
    if (cwd || harness || model) draftTarget = {cwd,harness,model}
    draftTitle=pending.title || ''
    $('prompt').value=pending.text
    resizePrompt()
    controls()
    remember()
    refreshSoon()
    $('prompt').focus()
  }
  // An existing conversation saves its draft independently. An unsent new
  // chat has no backing session, so never discard it without a decision.
  if (!current && ($('prompt').value || attachments.length || draftTitle)) {
    ask(t('New AI Hub draft','新的 AI Hub 草稿'),'',accept,
      t('Replace your unsent draft and its attachments?','替换尚未发送的草稿及其附件？'),false,t('Replace draft','替换草稿'))
  } else accept()
}
async function compose() {
  // The editor can request a draft while a history page or a send acknowledgement is in flight.
  if (loading || submitting) {
    if (!queuedCompose) queuedCompose = true
    return
  }
  const deferred = queuedCompose
  queuedCompose = false
  const pending = deferred?.text ? deferred : await api('pending')
  if (!pending.text) return
  if (pending.appendScratchpad) return scratchpad.append(pending.text)
  scratchpad.leave()
  tokenStats.close()
  schedules.close()
  if (loading || submitting) {
    queuedCompose = pending
    return
  }
  if (pending.newChat) {
    composeNewDraft(pending)
    return true
  }
  if (pending.sessionId) await openSession(pending.sessionId)
  else if (!pending.current && current) newSession()
  if ($('prompt').value) $('prompt').value += '\n\n'
  $('prompt').value += pending.text
  editedDraft()
  $('prompt').focus()
}

// Keep the preferred widths separate from any temporary clamp in a small window.
let paneWidths = {}
const clamp = (n,min,max) => Math.max(min,Math.min(max,Math.round(n)))
function layoutPanes() {
  const w = innerWidth
  const left = $('sidebar'), right = $('preview')
  const sideOverlay = narrow(), previewOverlay = w <= 940
  const docked = !previewOverlay && !right.hidden
  const leftMin = Math.min(202,w-24), rightMin = Math.min(300,w-24)
  const free = w-380
  const a = clamp(paneWidths.sidebar || (sideOverlay ? 260 : clamp(w*.23,202,270)),
    leftMin,sideOverlay ? w-24 : free-(docked ? rightMin : 0))
  const rightMax = previewOverlay ? w-24 : free-(left.hidden ? 0 : a)
  const b = clamp(paneWidths.preview || (previewOverlay ? 520 : clamp(w*.36,310,700)),rightMin,rightMax)
  function apply(node,min,value,max) {
    node.style.width = value+'px'
    const handle = node.querySelector('.splitter')
    handle.setAttribute('aria-valuemin',min)
    handle.setAttribute('aria-valuemax',max)
    handle.setAttribute('aria-valuenow',value)
  }
  apply(left,leftMin,a,sideOverlay ? w-24 : free-(docked ? b : 0))
  apply(right,rightMin,b,rightMax)
}
function bindSplitter(handle) {
  const pane = handle.getAttribute('aria-controls')
  const direction = pane === 'sidebar' ? 1 : -1
  const value = key => Number(handle.getAttribute('aria-value'+key))
  const limit = width => clamp(width,value('min'),value('max'))
  let drag, frame
  function saveWidth(width) {
    paneWidths[pane] = width
    layoutPanes()
    resizePrompt()
    api('paneWidth',{pane,width:width||0}).catch(report)
  }
  function finish(cancel) {
    if (!drag) return
    cancelAnimationFrame(frame)
    frame = null
    const {original,target,start} = drag
    drag = null
    handle.classList.remove('dragging')
    if (!cancel && start !== target) saveWidth(target)
    else {
      paneWidths[pane] = original
      layoutPanes()
    }
  }
  handle.onpointerdown = e => {
    if (e.button !== 0 || drag) return
    e.preventDefault()
    const start = value('now')
    drag = {id:e.pointerId,x:e.clientX,start,target:start,original:paneWidths[pane]}
    handle.classList.add('dragging')
    hideMetricInfo()
    try { handle.setPointerCapture(e.pointerId) } catch {}
  }
  handle.onpointermove = e => {
    if (!drag || drag.id !== e.pointerId) return
    drag.target = limit(drag.start+direction*(e.clientX-drag.x))
    if (!frame) frame = requestAnimationFrame(() => {
      frame = null
      paneWidths[pane] = drag.target
      layoutPanes()
    })
  }
  handle.onpointerup = e => { if (drag?.id === e.pointerId) finish(false) }
  handle.onpointercancel = handle.onlostpointercapture = () => finish(true)
  handle.ondblclick = () => saveWidth(0)
  handle.onkeydown = e => {
    const step = e.shiftKey ? 48 : 12
    const size = value('now')
    if (e.key === 'ArrowLeft') saveWidth(limit(size-direction*step))
    else if (e.key === 'ArrowRight') saveWidth(limit(size+direction*step))
    else if (e.key === 'Home') saveWidth(value('min'))
    else if (e.key === 'End') saveWidth(value('max'))
    else if (e.key === 'Enter') saveWidth(0)
    else return
    e.preventDefault()
    e.stopPropagation()
  }
}
function toggleSearch(show) {
  const input = $('search')
  $('searchBox').hidden = !show
  $('toggleSearch').setAttribute('aria-expanded',String(show))
  if (show) input.focus()
  else {
    $('toggleSearch').focus()
    if (input.value) {
      input.value = ''
      refreshSoon(0)
    }
  }
}
function toggleSidebar(show) {
  if (!show) { hideMetricInfo(); hosts.closeMenu(); taskSummary.close() }
  $('sidebar').hidden = !show
  scheduleAges(show)
  layoutPanes()
  $('toggleSidebar').setAttribute('aria-pressed',String(show))
  if (show && narrow()) togglePreview(false)
}
let memoryMode = false, expanded = true, tree, memoryFile, memoryRaw = false, memoryRequest = 0
const indexKey = 'Agents.md'
function panelMode(memory) {
  crew.leavePanel()
  explorer.leave()
  memoryMode = memory
  $('filesTab').setAttribute('aria-pressed',String(!memory))
  $('memoryTab').setAttribute('aria-pressed',String(memory))
  $('memoryTree').hidden = !memory
  $('back').hidden = memory || !file
  $('fileTools').hidden = !memory && !file
  $('openMemory').setAttribute('aria-pressed',String(memory && !$('preview').hidden))
  $('editMemory').hidden = !memory
  $('referenceMemory').hidden = true
}
function renderTree() {
  const list = $('memoryList')
  const row = (name,key) => {
    const item = button('file',name,() => loadMemory(key,false),true)
    item.dataset.key = key
    item.className = name === key ? 'root' : 'child'
    item.setAttribute('aria-pressed',String(memoryFile?.key === key))
    return item
  }
  const folder = button('folder','memory',() => { expanded = !expanded; renderTree() },true)
  folder.className = 'folder'
  folder.setAttribute('aria-expanded',String(expanded))
  list.replaceChildren(row(indexKey,indexKey),folder)
  if (expanded) for (const name of tree.children) list.append(row(name,'memory/'+name))
}
function renderMemory() {
  renderTree()
  const body = $('previewBody'), {path,key,text} = memoryFile
  const index = key === indexKey
  $('filename').textContent = nameOf(key)
  $('filename').title = path
  $('referenceMemory').hidden = index || !tree.linked.includes(nameOf(key))
  $('source').hidden = false
  $('source').setAttribute('aria-pressed',String(memoryRaw))
  const open = attempt(path => {
    const local = path.startsWith(tree.root+'/') ? path.slice(tree.root.length+1) : path
    if (local !== indexKey && !tree.children.some(n => 'memory/'+n === local)) throw Error('NOT_FOUND')
    return loadMemory(local,false)
  })
  body.replaceChildren(text ? memoryRaw ? el('pre','',text) :
    markdown(text,{actions,open,base:index?'':'memory/'}) :
    el('div','note',index ? t('No memories yet. Ask an agent to remember a preference or use the pencil to edit Agents.md. Each message shares this index with the selected agent.','暂无记忆。让智能体记住一条偏好，或点击铅笔编辑 Agents.md。每次发送都会把此索引共享给所选智能体。') : t('Empty note','空文档')))
  body.scrollTop = 0
}
async function loadMemory(key = memoryFile?.key || indexKey, refresh = true) {
  const request = ++memoryRequest
  const active = () => request === memoryRequest && memoryMode && !$('preview').hidden
  try {
    if (refresh || !tree) {
      const next = await api('memoryTree')
      if (!active()) return
      tree = next
      $('memoryTree').querySelector('b').title = tree.root
      if (!tree.children.some(n => 'memory/'+n === key)) key = indexKey
    }
    const next = await api('readMemory',{key})
    if (!active()) return
    if (memoryFile?.key !== key) memoryRaw = false
    memoryFile = next
    if (key !== indexKey && !refresh) expanded = true
    renderMemory()
  } catch (error) {
    if (!active()) return
    memoryFile = null
    $('previewBody').replaceChildren(el('div','note',word(error.message)))
    $('filename').textContent = indexKey
    $('referenceMemory').hidden = $('source').hidden = true
    $('memoryList').replaceChildren()
    report(error)
  }
}
function togglePreview(show, memory = memoryMode) {
  $('preview').hidden = !show
  layoutPanes()
  $('togglePreview').setAttribute('aria-pressed',String(show))
  ++memoryRequest
  panelMode(memory)
  if (show) {
    if (narrow()) toggleSidebar(false)
    if (memory) {
      if (!memoryFile) $('previewBody').replaceChildren()
      loadMemory()
    } else renderFile()
  }
}
function renderFile() {
  const body = $('previewBody')
  explorer.tools()
  $('filename').textContent = nameOf(file?.path) || word('preview')
  $('filename').title = file?.path || ''
  $('back').disabled = !files.length
  const md = file && (/^(md|markdown)$/i.test(file.language) || /\.(md|markdown|mdown)$/i.test(file.path))
  $('source').hidden = !md
  $('source').setAttribute('aria-pressed',String(raw))
  if ((file?.workspace || file?.image) && explorer.renderSpecial(body)) return
  if (!file) {
    body.replaceChildren(el('div','note',t('Click a local file link in a reply to preview it here.','点击回复中的本地文件链接，即可在这里预览。')))
  } else {
    const base = file.path.slice(0,file.path.lastIndexOf('/')+1)
    body.replaceChildren(md && !raw ? rich(file.text,base,undefined,file.workspace) : el('pre','',file.text))
  }
  body.scrollTop = 0
}
// Retain paths, never image payloads. History can cross the workspace boundary.
function rememberFile(next,back) {
  if (back) files.pop()
  else if (file && file.path!==next.path) {
    files.push({path:file.path,workspace:!!file.workspace})
    if (files.length>64) files.shift()
  }
}
function openFile(path,back=false,preferPanel=false) {
  if (isRemoteHost() || (back ? files.at(-1)?.workspace : explorer.projectImage(path)))
    return explorer.open(path,back)
  return openDocument(path,back,preferPanel)
}
async function openDocument(path,back,preferPanel) {
  const token = ++previewCounter, id = current?.id, cwd = workingDir(current) || selected.cwd
  if (!cwd) return
  const result = await api('openDocument',{id,cwd,path,preferPanel:back || preferPanel})
  if (result.opened || token !== previewCounter || current?.id !== id || cwd!==(workingDir(current) || selected.cwd)) return
  scratchpad.leave(false)
  rememberFile(result,back)
  file = result
  raw = false
  togglePreview(true,false)
}
function language() {
  document.documentElement.lang = LT.locale
  crew.language()
  hosts.language()
  schedules.language()
  harnessPrefs.language()
  tokenStats.language()
  explorer.language()
  scratchpad.language()
  for (const node of document.querySelectorAll('[data-label]')) {
    node.textContent = word(node.dataset.label)
    if (node.dataset.icon) node.prepend(icon(node.dataset.icon))
  }
  for (const node of document.querySelectorAll('[data-tip]')) tip(node,word(node.dataset.tip))
  $('search').placeholder = word('search')
  $('search').setAttribute('aria-label',word('search'))
  $('monitor').querySelector('[data-label]').textContent = isRemoteHost() ? t('Harnesses','远端智能体') : word('resources')
  $('prompt').placeholder = isRemoteHost() ? t('Ask anything','输入问题') : t('Ask anything, or type @ for context','输入问题，或用 @ 添加上下文')
  const shortcuts = [
    ['file',t('Explain file','解读当前文件'),t('Explain the current file.','请解读当前文件。')],
    ['selection',t('Review selection','检查选中内容'),t('Review this selection.','请检查选中内容。')],
    ['git',t('Review changes','审查更改'),t('Review the Git changes.','请审查 Git 更改。')]
  ]
  $('shortcuts').replaceChildren(...shortcuts.map(([key,label,prompt]) => button(key,label,async () => {
    await context(key)
    if (!$('prompt').value && attachments.length) {
      $('prompt').value = prompt
      editedDraft()
    }
  },true)))
  closeMenu()
  renderSessions()
  renderStats()
  controls()
  renderPermission()
  renderContexts()
  if (!$('preview').hidden && $('tasksView').hidden && $('padView').hidden) memoryMode ? loadMemory() : renderFile()
  for (const m of messages.values()) {
    if (!m.node || (!answerRole(m.role) && !m.node.classList.contains('steps')) || m.streaming) continue
    const node = messageNode(m,false,m.node)
    m.node.replaceWith(node)
    m.node = node
  }
  decorate()
}
async function eventReceived(event) {
  if (event.type==='scratchpad' || event.type==='scratchpadTarget') return scratchpad.event(event)
  if (event.type==='hosts' || event.type==='visibility') scratchpad.event(event)
  if (event.type === 'serviceClosed') {
    cacheHostDraft()
    hostOnline = false
    ++hostEpoch
    schedules.close()
    tokenStats.close()
    controls()
    return hostError(Error('SERVICE_CLOSED'))
  }
  if (event.type === 'hosts') return hosts.event(event)
  if (event.type==='openTask') {
    if (!hosts.online().some(h=>h.id===event.source)) return notify(word('AI_HOST_OFFLINE'))
    if (event.source!==pageHost) return taskSummary.sources.activate(event.source,event.id)
    schedules.close()
    tokenStats.close()
    if ($('search').value) { $('search').value='';await refresh() }
    if (event.source===pageHost) await openSession(event.id)
    return
  }
  if (event.type === 'fonts') return applyFonts(event.fonts)
  if (event.type === 'compose') {
    if (visible && hostOnline) return compose()
    return
  }
  if (event.type !== 'visibility' && (event._host || 'local') !== pageHost) {
    if (visible && event.type==='state') taskSummary.sources.invalidate(event._host||'local')
    return
  }
  if (event.type === 'qoderLogin' || event.type === 'antigravityLogin') {
    const name = event.type === 'qoderLogin' ? 'Qoder' : 'Antigravity'
    notify(event.success ? t('Signed in to '+name+'. Model access depends on your account.',name+' 已授权，可用模型取决于账号权限。')
      : name+t(' sign-in failed or expired. Try again.',' 授权失败或已超时，请重试。'))
    return refresh()
  }
  if (event.type === 'fileUpdate') return explorer.update(event)
  if (event.type === 'visibility') {
    crew.event(event)
    visible = event.visible
    refreshMessageDay()
    explorer.visibility()
    updateProgress()
    if (!visible) {
      hosts.closeMenu()
      taskSummary.close()
      cancelPinMove?.()
      clearTimeout(statsTimer)
      clearTimeout(quotaExpiry)
      clearTimeout(ageTimer)
      hideMetricInfo()
      save()
    } else {
      const prior = hostEpoch
      taskSummary.sources.sync(true)
      await hosts.refresh()
      if (prior !== hostEpoch) return
      if (!initialized || !hostOnline || !$('startupError').hidden) return initialize()
      await refresh()
      await crew.load()
      await reconcile()
      if (schedules.isOpen()) schedules.event({type:'schedules'})
      if (memoryMode && !$('preview').hidden) await loadMemory()
      await compose()
    }
    return
  }
  if (!visible || !hostOnline) return
  if (event.type === 'schedules') return schedules.event(event)
  crew.event(event)
  if (event.type === 'agents') return crew.load()
  if (event.type === 'state') return refreshSoon()
  if (!current || event.id !== current.id) return
  switch (event.type) {
    case 'compaction':
      current.compacting = event.active===true
      updateProgress()
      usage()
      break
    case 'activity':
      activity = event
      updateProgress()
      break
    case 'message': upsert(event.message); break
    case 'usage':
      Object.assign(current,{used:event.used,size:event.size})
      usage()
      break
    case 'permission':
      permission = event.permission
      if (permission.blocking!==false) current.status = 'waiting'
      else if (current.status==='waiting') current.status='running'
      controls()
      renderPermission()
      break
    case 'resolved':
      if (permission?.id!==event.requestId) break
      permission = null
      if (current.status==='waiting') current.status='running'
      renderPermission()
      controls()
      break
    case 'done':
      current.compacting = false
      activity = null
      current.status = event.status
      current.unread = event.unread
      if (event.timing && messages.has(event.timing.seq)) Object.assign(messages.get(event.timing.seq),event.timing)
      if (event.forkableSeq && messages.has(event.forkableSeq)) messages.get(event.forkableSeq).forkable = true
      permission = event.permission || null
      renderPermission()
      controls()
      finalize()
      viewed()
      refreshSoon()
      break
  }
}

function bind() {
  taskSummary.bind()
  bindPinMoves()
  document.querySelectorAll('.splitter').forEach(bindSplitter)
  for (const node of document.querySelectorAll('[data-icon]')) node.prepend(icon(node.dataset.icon))
  crew.bind()
  hosts.bind()
  schedules.bind()
  harnessPrefs.bind()
  tokenStats.bind()
  $('newSession').onclick = $('compactNew').onclick = () => newSession()
  $('addGroup').onclick = () => editGroup()
  $('toggleSearch').onclick = () => toggleSearch($('searchBox').hidden)
  $('search').oninput = () => refreshSoon(200)
  $('refresh').onclick = attempt(() => refreshStats(true))
  $('toggleMonitor').onclick = () => {
    hideMetricInfo()
    monitorCollapsed=!monitorCollapsed
    renderStats()
    api('usageCollapsed',{collapsed:monitorCollapsed}).catch(report)
  }
  $('monitor').onscroll = hideMetricInfo
  $('reconnect').onclick = attempt(async () => {
    if (isRemoteHost() && !hostOnline) await api('hostReconnect',{id:pageHost})
    else await initialize()
  })
  $('toggleSidebar').onclick = () => toggleSidebar($('sidebar').hidden)
  $('export').onclick = attempt(exportChat)
  explorer.bind()
  scratchpad.bind()
  $('togglePreview').onclick = () => $('preview').hidden && !file && !memoryMode ? explorer.show() : togglePreview($('preview').hidden)
  $('closePreview').onclick = () => togglePreview(false)
  $('filesTab').onclick = () => togglePreview(true,false)
  $('memoryTab').onclick = () => togglePreview(true,true)
  $('openMemory').onclick = () => togglePreview($('preview').hidden || !memoryMode,true)
  $('reloadMemory').onclick = () => loadMemory()
  $('editMemory').onclick = attempt(() => api('openMemory',{key:memoryFile?.key || indexKey}))
  $('referenceMemory').onclick = () => {
    if (!memoryFile || memoryFile.key === indexKey) return
    const prompt = $('prompt')
    const gap = /\S$/.test(prompt.value.slice(0,prompt.selectionStart)) ? ' ' : ''
    prompt.setRangeText(gap+'@'+memoryFile.key+' ',prompt.selectionStart,prompt.selectionEnd,'end')
    editedDraft()
    if (narrow()) togglePreview(false)
    prompt.focus()
  }
  $('source').onclick = () => {
    if (memoryMode) {
      if (memoryFile) { memoryRaw = !memoryRaw; renderMemory() }
    } else { raw = !raw; renderFile() }
  }
  $('back').onclick = attempt(() => files.length && openFile(files.at(-1).path,true))
  $('more').onclick = attempt(older)
  refreshMessageDay()
  window.addEventListener('focus',() => { refreshMessageDay(); viewed() })
  $('feed').onscroll = () => {
    $('latest').hidden = bottom() || !current
    if (current?.unread) viewed()
  }
  $('latest').onclick = scrollLatest
  $('dismiss').onclick = () => $('dialog').close()
  // WebKit can report the Enter that commits an IME candidate as keyCode 229.
  const inComposition = e => composing || e.isComposing || e.keyCode === 229
  document.addEventListener('compositionstart',() => composing = true)
  document.addEventListener('compositionend',() => composing = false)
  $('entry').onkeydown = e => { if (e.key === 'Enter' && !inComposition(e)) $('accept').click() }
  $('notice').onclick = () => $('notice').hidden = true
  $('signIn').onclick = attempt(async () => {
    const action = loginAction(selectedProvider())
    if (!action) return
    $('signIn').disabled = true
    try {
      await api(action)
      notify(t('Complete sign-in in your browser.','请在浏览器中完成授权。'))
    } finally { await refresh() }
  })
  $('stopTurn').onclick = attempt(async () => {
    if (busy(current) && !loading && !submitting) await api('cancel',{id:current.id})
  })
  $('send').onclick = attempt(() => send())
  $('photo').onclick = () => $('photo').close()
  $('attachFiles').onclick = attempt(pickFiles)
  $('context').onclick = () => contextMenu(null)
  $('prompt').oninput = e => {
    editedDraft()
    if (inComposition(e)) return
    if (isRemoteHost()) return
    if (crew.suggest()) return
    if (e.data === '@' && /(?:^|\s)@$/.test($('prompt').value.slice(Math.max(0,$('prompt').selectionStart-2),$('prompt').selectionStart))) {
      contextMenu($('prompt').selectionStart-1)
    }
    else closeMenu()
  }
  picker.bind()
  // Capture the value before asynchronous capability updates redraw the form.
  const changeSetting = attempt(async (key,value) => {
    if ($(key).disabled) { controls(); return }
    if (key === 'mode' && fullAccess(selectedProvider(),value)) {
      const token = generation, provider = selectedProvider()
      controls()
      ask(t('Full Access','完全访问')+' · '+provider.name,'',() => {
        if (token !== generation || selected.provider !== provider.id || busy(current) || submitting || loading) return
        selected.mode = value
        selected.autoMode = false
        controls()
        saveOptions()
      },t('This harness may run commands, change files outside the working directory and access the network without approval. This choice applies to this chat until you change it.',
          '智能体可能无需逐次确认就执行命令、修改工作目录外的文件及访问网络。仅对本会话生效，直到你切换模式。'),false,t('Allow Full Access','允许完全访问'))
      return
    }
    if (key === 'cwd' && value === '+') {
      $(key).value = selected.cwd
      const token = generation
      if (isRemoteHost()) {
        return ask(t('Add a project on this Host','在此 Host 添加项目'),draftTarget?.cwd || '',async path => {
          const result = await api('addDirectory',{path})
          if (token !== generation || current) return
          explorer.reset()
          overrideDraftTarget('cwd')
          selected.cwd = result.path
          selected.groupId = ''
          await refresh()
          remember()
        })
      }
      const result = await api('pickDirectory',{text:draftTarget?.cwd || ''})
      if (!result.path || token !== generation || current) return
      value = result.path
      if (!directories.includes(value)) directories.unshift(value)
    }
    if (key === 'cwd') explorer.reset()
    overrideDraftTarget(key)
    selected[key] = value
    if (key === 'mode') selected.autoMode = false
    if (key === 'cwd' && isRemoteHost()) selected.groupId = groups.find(g=>g.cwd===value)?.id || ''
    if (key === 'provider') {
      Object.assign(selected,{leadAgent:undefined,mode:undefined})
      harnessPrefs.fresh()
    }
    if (key === 'model') harnessPrefs.pick(selectedProvider(),value)
    if (key === 'effort') selected.autoEffort=false
    controls()
    saveOptions()
  })
  $('draftReview').onclick = () => {
    if (loading || submitting || current || !hostOnline) return
    if ($('draftReview').dataset.field==='cwd') changeSetting('cwd','+')
    else $('modelChoice').click()
  }
  for (const key of settings) $(key).onchange = () => changeSetting(key,$(key).value)
  document.addEventListener('pointerdown',e => {
    if (!e.target.closest('#menu')) closeMenu()
    if (!e.target.closest('#picker,.option')) picker.close()
    if (narrow() && e.target.closest('main,#padView') && !e.target.closest('#toggleSidebar')) toggleSidebar(false)
  })
  document.addEventListener('keydown',e => {
    if (inComposition(e) || document.querySelector('dialog[open]')) return
    if (picker.keydown(e)) return
    // AppKit handles menu equivalents first. WebKit may receive the keystroke
    // directly while editing a textarea, particularly the unshifted Command-=.
    if (!e.defaultPrevented && e.metaKey && !e.ctrlKey && !e.altKey) {
      if (e.key==='s' && !$('padView').hidden) {
        e.preventDefault()
        $('padSave').click()
        return
      }
      const step = {'+':'larger','=':'larger','-':'smaller','0':'reset'}[e.key]
      if (step) {
        e.preventDefault()
        api('adjustFont',{step}).catch(report)
        return
      }
    }
    const box = $('menu')
    if (!box.hidden && ['ArrowDown','ArrowUp','Escape','Enter'].includes(e.key)) {
      e.preventDefault()
      const item = box.contains(document.activeElement) ? document.activeElement : null
      if (e.key === 'Escape') closeMenu()
      else if (e.key === 'Enter') (item || box.firstElementChild).click()
      else if (e.key === 'ArrowDown') (item?.nextElementSibling || box.firstElementChild).focus()
      else (item?.previousElementSibling || box.lastElementChild).focus()
    } else if (e.key === 'Escape') {
      if (e.target === $('search')) {
        e.preventDefault()
        toggleSearch(false)
      } else if (!$('metricInfo').hidden) hideMetricInfo()
      else if (!$('padView').hidden) $('padClose').click()
      else if (!$('preview').hidden) togglePreview(false)
      else if (narrow()) toggleSidebar(false)
    } else if (e.target === $('prompt') && e.key === 'Enter' && !e.shiftKey && !e.altKey) {
      e.preventDefault()
      if (!e.repeat) $('send').click()
    } else if (e.metaKey && e.key === 'f') {
      e.preventDefault()
      toggleSidebar(true)
      toggleSearch(true)
    }
  })
  let compact = narrow()
  window.addEventListener('resize',() => {
    hideMetricInfo()
    hosts.closeMenu()
    closeMenu()
    picker.close()
    if (compact !== narrow()) {
      compact = narrow()
      toggleSidebar(!compact)
    }
    layoutPanes()
    resizePrompt()
  })
  LT.on('languageChanged',language)
  LT.on('themeChanged',theme)
  LT.on('projectChanged',() => refreshSoon())
  LT.ai.on(attempt(eventReceived))
}
function cacheHostDraft() {
  if (!hostOnline || loading || submitting) return
  hostDrafts.set(pageHost,{...draftOptions(),id:current?.id||'',draft:$('prompt').value,attachments})
}
async function prepareHostSwitch() {
  if (submitting) throw Error('AI_BUSY')
  cacheHostDraft()
  if (current && hostOnline && !loading && !isRemoteHost() && !tooLarge(promptText())) {
    await api('update',{id:current.id,draft:promptText()})
  }
  return true
}
function hostError(error) {
  $('startupError').firstElementChild.textContent = word(error.message || String(error))
  $('startupError').hidden = false
}
async function initialize() {
  if ($('reconnect').disabled) return
  $('reconnect').disabled = true
  try {
    await hosts.refresh()
    const {paneWidths:sizes,usageCollapsed,onlyCurrentHost,taskNotifications,lastChats={},...restore} = await api('recall')
    taskSummary.sources.scope(onlyCurrentHost)
    monitorCollapsed=usageCollapsed===true
    paneWidths = sizes || {}
    layoutPanes()
    if (!initialized) {
      for (const [host,id] of Object.entries(lastChats)) hostDrafts.set(host,{id})
      const host = restore._host || 'local'
      // A window's own recovery entry wins. The running-task fallback is
      // only for a fresh local tab, never for an unvisited switch target.
      if (restore.id!==undefined || (!hostDrafts.has(host) && host===hosts.active())) hostDrafts.set(host,restore)
    }
    initialized = true
    await applyHost(true)
  } catch (error) {
    hostError(error)
  } finally { $('reconnect').disabled = false }
}
function hostsChanged(rows) {
  for (const id of hostDrafts.keys()) if (!rows.some(h=>h.id===id)) hostDrafts.delete(id)
  if (initialized) { void applyHost().catch(report);taskSummary.sources.sync() }
}
async function applyHost(force = false) {
  const online = !!hosts.current()?.connected
  if (!force && hosts.active() === pageHost && (hostOnline === online || !visible && !hostOnline)) return
  cancelPinMove?.()
  tokenStats.close()
  const reopenSchedules = schedules.isOpen()
  cacheHostDraft()
  const epoch = ++hostEpoch
  pageHost = hosts.active()
  hostOnline = online
  profileSupport = tokenSupport = !isRemoteHost()
  ++stateRequest
  ++memoryRequest
  ++previewCounter
  clearTimeout(stateTimer)
  clearTimeout(statsTimer)
  for (const dialog of document.querySelectorAll('dialog[open]:not(#hostDialog)')) dialog.close()
  closeMenu()
  $('notice').hidden = true
  $('settingsContent').replaceChildren()
  $('settingsContent').redraw = null
  $('memoryList').replaceChildren()
  memoryFile = tree = null
  loading = loadingHost = online && visible
  hostChangedDuringLoad = false
  submitting = permissionBusy = queuedCompose = false
  pendingOptions = 0
  selected = {}
  defaultDirectory = ''
  sessions = []; groups = []; providers = []; directories = []
  taskSummary.close()
  taskSummary.source(null)
  const target=taskSummary.sources.destination(pageHost)
  taskSummary.sources.sync(true)
  collapsed.clear()
  collapsed.add('archived')
  collapsed.add('recent')
  effortLookups.clear()
  document.body.classList.toggle('remoteHost',isRemoteHost())
  crew.hostChanged()
  harnessPrefs.reset()
  reset()
  $('sessions').scrollTop = 0
  language()
  if (!online) {
    hostError(Error('AI_HOST_OFFLINE'))
    return
  }
  const restore = (target && target!==hostDrafts.get(pageHost)?.id ? {id:target} : hostDrafts.get(pageHost)) || {}
  try {
    if (!visible) { hostOnline = false; return }
    if (!restore.id && restore.draftTarget) draftTarget = {...restore.draftTarget}
    if (restore.provider) {
      const {attachments,draft,draftTitle,draftTarget:_,...options} = restore
      selected = options
    }
    await refresh()
    if (epoch !== hostEpoch) return
    await crew.load()
    if (epoch !== hostEpoch) return
    $('startupError').hidden = true
    loading = false
    controls()
    if (restore.id) {
      if (sessions.some(s => s.id === restore.id)) {
        try { await openSession(restore.id,restore) }
        catch (error) { if (error.message!=='AI_NOT_FOUND') throw error }
        if (epoch !== hostEpoch) return
      }
      if (!current) {
        hostDrafts.delete(pageHost)
        reset()
      }
    }
    else if (restore.draft || restore.draftTitle) {
      draftTitle=restore.draftTitle || ''
      $('prompt').value=restore.draft || ''
      controls()
    }
    else if (restore.resume !== undefined) {
      // A newly created tab attaches through history and subsequent events.
      // Never call send or launch a second CLI to reconnect.
      const live = sessions.find(s => s.id === restore.resume && (busy(s) || s.jobs))
        || sessions.find(s => s.status === 'waiting') || sessions.find(s => busy(s) || s.jobs)
      if (live) await openSession(live.id)
    }
    if (epoch !== hostEpoch) return
    if (target && current?.childRequest && !isRemoteHost()) crew.showTask(current.childRequest)
    if (restore.attachments && (!restore.id || current?.id===restore.id)) {
      attachments = restore.attachments
      renderContexts()
    }
    if (!current) remember()
    const receivedDraft = await compose()
    if (epoch !== hostEpoch) return
    resizePrompt()
    if (reopenSchedules && !receivedDraft) await schedules.open()
    else if (!$('hostDialog').open) $('prompt').focus()
    // Show cached choices first. Replies arrive through ordinary state events.
    void api('stats',{refresh:true,automatic:true}).catch(report).finally(() => refreshSoon())
  } catch (error) {
    if (epoch === hostEpoch) {
      loading = false
      controls()
      hostError(error)
    }
  } finally {
    if (epoch===hostEpoch) {
      loadingHost = false
      if (hostChangedDuringLoad) refreshSoon()
    }
  }
}
LT.register({
  async open() {
    bind()
    theme(LT.theme)
    language()
    toggleSidebar(!narrow())
    togglePreview(false)
    document.body.hidden = false
    applyFonts(LT.ai.fonts)
    await initialize()
  },
  copy:() => document.execCommand('copy'),
  paste:() => document.execCommand('paste'),
  cut:() => document.execCommand('cut'),
  selectAll:() => document.execCommand('selectAll'),
  undo:() => document.execCommand('undo'),
  redo:() => document.execCommand('redo')
})
