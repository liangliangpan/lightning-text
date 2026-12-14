# LightningText 与 Sublime Text 对比

2026 年 12 月 13 日 · LightningText 1.0（仓库版 `54dc583`）与 [Sublime Text 4 Build 4215](https://www.sublimetext.com/download) · macOS

**LightningText 适合在 Mac 上排查日志、调试接口和写技术文档。Sublime Text 更适合长期维护代码工程和跨平台协作。**

| 你最常做的事 | 建议 | 决定因素 |
| --- | --- | --- |
| 根据请求 ID 排查接口异常 | **LightningText** | 跟踪日志、重放请求、比较响应都随应用提供 |
| 写含截图、流程图的技术文档 | **LightningText** | 粘贴截图、实时预览、编辑图表可以在同一应用完成 |
| 批量改文本、查找替换 | **两者都可** | 都有多光标、正则和跨文件替换，先看自己依赖的快捷键和扩展 |
| 在大型代码库里查函数的调用位置 | **Sublime Text** | 项目索引、跳转定义、查找引用和上下文补全更完整 |
| 在 Mac、Windows、Linux 间复用开发环境 | **Sublime Text** | 三平台发行包、项目配置、Python 插件可复用 |
| 快速查看一份 100 MiB 日志 | **LightningText** | 本机从启动到看见正文约 **0.34 秒**，Sublime Text 约 **1.41 秒** |

[功能逐项对比](#功能逐项对比) · [同机性能实测](#同机性能实测) · [双方优缺点](#双方优缺点) · [产品定位与开发顺序](#产品定位与开发顺序)

## 功能逐项对比

**内置**包含随应用提供的官方插件，即使图标默认隐藏。**扩展**表示需要另装第三方包。表中列举的扩展用于说明可选路径，未逐一安装验证，也不保证与另一款产品功能完全相同。

### 文本编辑与代码工程

| 功能点 | LightningText | Sublime Text | 判断 |
| --- | --- | --- | --- |
| 多光标与列选 | 下一个匹配、全选匹配、矩形选区 | 多选、列选、拆分为多行选区 | 都能批量修改 |
| 快速导航 | ⌘P 找文件，⌘R 查当前文档符号 | Goto Anything、文件内和项目级符号 | 文件内导航相近 |
| 分栏布局 | 左右双文档，或源码加实时预览 | 支持多列、多行、四格和标签多选 | 多文件并看选 Sublime |
| 跨文件查找替换 | 可预览、逐项替换、撤销，支持未保存内容 | Find in Files 支持指定范围和批量替换 | 两者都有，注意下方限制 |
| 跨文件找定义和引用 | 当前文件按规则找符号，跨文件靠文本搜索 | [索引](https://www.sublimetext.com/docs/indexing.html)支持查定义和引用 | Sublime 更适合追代码 |
| 代码补全 | 无项目级上下文补全 | [根据项目代码推荐补全](https://www.sublimetext.com/docs/completions.html) | Sublime 占优 |
| 运行构建和定位报错 | 通过终端或另配工具 | [构建系统](https://www.sublimetext.com/docs/build_systems.html)能从输出跳到报错行 | Sublime 占优 |
| 查看 Git 改动 | 可比较两份文本，未内置 Git 状态 | [分支和文件状态](https://www.sublimetext.com/docs/git_integration.html)、[行级增量差异](https://www.sublimetext.com/docs/incremental_diff.html) | 代码审查选 Sublime |
| 随手记和恢复 | 恢复草稿、搜索临时标签、归档、命名工作区 | 退出时保留会话，[项目定义与个人工作区分离](https://www.sublimetext.com/docs/projects.html) | 个人草稿与团队配置各有侧重 |

**能打开大文件，不等于项目搜索会搜到它。** LightningText 按文件夹搜索时会跳过超过 16 MiB 的未打开文件，命中数上限是 10,000。查一份 100 MiB 日志时，先打开文件，再用文档查找或「筛选行与跟踪日志」。结果截断时不能执行全部替换。

### 日志、接口与数据

| 功能点 | LightningText | Sublime Text | 判断 |
| --- | --- | --- | --- |
| 实时追日志 | 可筛选、跳回原行，日志清空或换新文件后继续跟踪 | 内置查找，持续跟踪可配合终端工具 | LightningText 步骤少 |
| HTTP 接口测试 | [内置 Postman 工具](https://github.com/liangliangpan/lightning-text/blob/54dc5832ca6342e0eee44cb8b56f647e0ae3504d/plugins/postman/README.md)，支持 cURL、环境、集合和断言 | 可装 [Requester](https://packagecontrol.io/packages/Requester) | LightningText 开箱可用 |
| 查看和查询 JSON | 内置树形查看、JSONPath、格式化和压缩 | 内置语法高亮，查询和格式化可装 [Pretty JSON](https://packagecontrol.io/packages/Pretty%20JSON) | LightningText 开箱可用 |
| 比较两份 JSON | 忽略对象键顺序，保留数组顺序和数字写法差异 | 默认增量差异按文本比较，按结构比较需另配工具 | LightningText 更适合验响应 |
| 比较任意两个标签 | 内置并排对比，标出行内和字节差异 | 跨标签并排对比可装 [Compare Side-By-Side](https://packagecontrol.io/packages/Compare%20Side-By-Side) | LightningText 开箱可用 |
| 编辑 CSV / TSV | 可直接改表格，应用到标签后再保存 | 直接改文本，可用 [CSV 扩展](https://packagecontrol.io/packages/CSV)排序、排版 | 逐格编辑选 LightningText |
| 十六进制 | 偏移、字节和 ASCII 联动，可插入和覆盖 | 支持以 Hexadecimal 重新打开和保存 | 都有，操作方式不同 |
| 时间与编码 | 内置时区、时间戳、Base64、URL 编解码 | 可用扩展或脚本组合 | LightningText 开箱可用 |

例如，接口昨天返回 `{"id":7,"ok":true}`，今天返回 `{"ok":true,"id":7}`。普通文本对比会标出改动，LightningText 的 JSON 对比会判为一致。把 `true` 改成 `false` 则仍会显示差异。这个区别直接影响排查时要看多少无关改动。

### 写作、扩展与部署

| 功能点 | LightningText | Sublime Text |
| --- | --- | --- |
| Markdown 和 HTML | 全页或实时分栏预览，支持本地和远程资源。Markdown 截图保存到 `assets/` | 内置源码编辑，Markdown 渲染可装 [MarkdownPreview](https://packagecontrol.io/packages/MarkdownPreview) |
| 流程图和脑图 | 内置 draw.io 和脑图编辑，流程图可演示 | 需另配图表编辑工具或扩展 |
| 定制编辑命令 | [JavaScript 文本命令](../plugins/README.md)可从工具菜单、右键菜单或快捷键触发，读取选区位置，按授权修改选区或全文 | [Python API](https://www.sublimetext.com/docs/api_reference.html)可操作窗口、视图、监听事件，支持[按上下文绑定按键](https://www.sublimetext.com/docs/key_bindings.html) |
| 扩展获取 | 随应用内置或安装 ZIP，按能力授权 | [Package Control](https://packagecontrol.io/) 提供包搜索、安装与更新 |
| 平台与安装 | 当前发行包面向 Apple 芯片、macOS 13 及以上。本地签名，尚未公证 | macOS、Windows、Linux，macOS 官方包包含 Intel 和 Apple 芯片版本 |
| 费用 | 自有代码按 [GPLv3](../LICENSE) 开源，无需购买使用许可 | 可免费评估，持续使用需[购买许可](https://www.sublimetext.com/buy) |

功能依据为 [LightningText 使用说明](../readme_cn.md)、[项目搜索实现](https://github.com/liangliangpan/lightning-text/blob/54dc5832ca6342e0eee44cb8b56f647e0ae3504d/src/mac/sources/lightning_text/core/project_search.swift)、[Sublime Text 官方功能介绍](https://www.sublimetext.com/)和 4215 安装包中的默认菜单、键位及配置。LightningText 可以读取部分 Sublime 偏好，现有 Python 包、项目文件与自定义键位不能直接导入。

## 同机性能实测

本机新开进程时，LightningText 更快显示正文，主进程常驻内存也更低。进入编辑后，输入和切换标签的差距只有几毫秒，波动区间重叠，无法据此判断哪款打字更流畅。

<!-- online-only -->
以下三张图使用同一次测试的数据（LightningText `54dc583` 与 Sublime Text Build 4215）。每组上方蓝条代表 LightningText，下方橙条代表 Sublime Text。横轴从零开始，条形越短，耗时或内存占用越少。
<!-- /online-only -->

### 启动后多久能看到内容

四轮中位数，括号为最快到最慢，单位为毫秒。数值越小，等待越短。

<!-- online-only -->
![启动耗时对比。默认设置下显示 100 MiB 日志正文的中位数为 339 和 1,408 毫秒，统一关闭换行后为 383 和 1,120 毫秒。](charts/launch_time.svg)
<!-- /online-only -->

| 场景 | LightningText | Sublime Text | 中位数相差 |
| --- | ---: | ---: | ---: |
| 空白窗口出现 | **158**（153–221） | 341（333–343） | 183 毫秒 |
| 10 MiB 多行日志显示正文 | **230**（190–272） | 463（448–479） | 233 毫秒 |
| 10 MiB 全在一行，显示正文 | **197**（182–200） | 414（412–428） | 217 毫秒 |
| 100 MiB 多行日志显示正文 | **339**（322–410） | 1,408（1,377–1,438） | 1,069 毫秒 |
| 同一份 100 MiB 日志，都关闭自动换行 | **383**（323–422） | 1,120（1,087–1,149） | 737 毫秒 |

前四行使用默认配置。LightningText 默认关闭自动换行，Sublime Text 使用自动模式。最后一行是单独的对照实验。两者统一关闭换行后差距缩小，不能把全部差距归因于文件读取速度。

### 已经打开文件后，操作有多快

从发送按键算到测试窗口正文发生可见变化。每款应用、每项操作各测 56 次，单位为毫秒。**P95** 指约 95% 的操作能在这个时间内完成。

<!-- online-only -->
![输入与切换标签耗时。LightningText 的中位数略低，Sublime Text 的 P95 略低。](charts/editing_latency.svg)
<!-- /online-only -->

| 操作 | LightningText 中位数 | Sublime Text 中位数 | LightningText P95 | Sublime Text P95 |
| --- | ---: | ---: | ---: | ---: |
| 在 10 MiB 日志开头输入一个字符 | 19.6 | 20.6 | 27.4 | 25.0 |
| 在两个 1 MiB 文本标签间切换 | 26.2 | 29.8 | 39.9 | 36.9 |

LightningText 的中位数较低，Sublime Text 的 P95 较低。抓取窗口、系统调度和刷新时机会影响几毫秒的差别。这组数据只支持“两者接近”，不代表物理键盘到显示器的精确延迟。

### 占多少内存和 CPU

下表只统计主进程，不含插件宿主等辅助进程。内存单位为 MiB，约等于日常所说的 MB。常驻值取窗口出现后第 5.5 秒，峰值取观测期间的最高值。每格为四轮中位数及范围。

<!-- online-only -->
![主进程内存对比。100 MiB 日志的常驻内存中位数为 166.2 和 208.6 MiB，峰值中位数为 191.4 和 208.6 MiB。](charts/resident_memory.svg)
<!-- /online-only -->

| 场景 | LightningText 常驻 | Sublime Text 常驻 | LightningText 峰值 | Sublime Text 峰值 |
| --- | ---: | ---: | ---: | ---: |
| 空窗口 | 80.1（79.7–82.7） | 131.4（127.8–132.1） | 80.2（79.9–82.8） | 131.4（127.8–132.1） |
| 10 MiB 日志 | 83.4（69.8–96.5） | 143.8（143.6–145.7） | 107.4（93.1–118.7） | 143.8（143.6–145.7） |
| 10 MiB 单行 | 68.9（68.7–69.4） | 133.1（129.5–134.0） | 95.1（94.7–95.3） | 133.1（132.7–134.0） |
| 100 MiB 日志 | 166.2（166.0–192.7） | 208.6（207.8–213.0） | 191.4（189.7–217.7） | 208.6（207.8–213.0） |

100 MiB 日志下，LightningText 常驻内存约少 **42 MiB（20%）**。两款峰值区间重叠，LightningText 有一轮升到 218 MiB。常驻较低不保证每次峰值都低。

| 其他指标 | LightningText | Sublime Text |
| --- | ---: | ---: |
| 空窗口空闲 CPU | 0.16%（0.11–0.16%） | 0.14%（0.08–0.19%） |
| 打开 100 MiB 日志后空闲 CPU | 0.15%（0.13–0.17%） | 0.13%（0.09–0.15%） |
| 应用包占用磁盘 | 15.3 MiB | 139.8 MiB |

CPU 的 100% 代表一个核心。两者空闲占用都很低，几秒钟的采样无法推断续航。Sublime Text 包含两种处理器架构和 Python 运行环境，应用体积不能代替运行内存。

## 双方优缺点

| 产品 | 主要优势 | 主要短板 |
| --- | --- | --- |
| **LightningText** | 本次测试中启动和大日志首屏快。查日志、调接口、读结构化数据、写文档都能直接开始 | 只有 macOS 发行包。项目级导航、补全、构建和 Git 集成有限。目录搜索会跳过部分大文件，长时间追日志会积累匹配行 |
| **Sublime Text** | 跨平台，项目索引、代码导航、多分栏和构建工具成熟。现有 Python 插件可复用 | 本次新配置下首屏等待更久。接口调试、结构化数据比较和 Markdown 渲染通常要额外搭配工具。持续使用需要付费 |

**LightningText 也有使用成本。** 持续跟踪要求磁盘文件为 UTF-8 且没有本地修改，匹配行会留在内存中。HTTP 工具能复用请求，响应目前需要手动复制才能在两个标签里对比。显式记住的认证值保存在本机明文配置里。预览含远程资源的文档时会自动联网。

## 产品定位与开发顺序

**建议把 LightningText 定位为面向 Mac 开发、测试和运维人员的轻量文本编辑器，优先解决“从日志找到异常，重放请求，确认差异，写出结论”这条工作流程。**

首要用户是每天查日志、核对接口返回的工程师。第二类用户是频繁写 Markdown、插图和画图的技术作者。依赖跨平台工程配置、Python 插件或大型代码库索引的团队，现阶段可以保留 Sublime Text 作为主力代码编辑器，用 LightningText 处理排障和文档。

### 建议的功能优先级

以下是产品建议，尚未排期。**P0 优先解决排障时漏查和内存增长，P1 减少重复操作，P2 按需补齐代码导航。** 验收条件是开发目标。

| 顺序 | 开发项 | 解决什么问题 | 怎样算完成 |
| --- | --- | --- | --- |
| **P0 · 1** | 大文件搜索范围提示与按需扫描 | 文件夹搜索可能错过关键日志 | 能查看跳过的文件及原因。选中 100 MiB 日志追加扫描，能搜到末行唯一 ID，支持取消 |
| **P0 · 2** | 控制日志跟踪的内存占用 | 匹配行不断积累 | 按行数和字节数限制保留量，提示淘汰数量。连续追加、截断、轮转后仍能定位新行 |
| **P1 · 3** | HTTP 响应直接对比 | 切换测试与生产环境后，要手工复制两份响应 | 可固定一次响应，再与下一次做 JSON 或文本对比。默认只留在内存，排除认证头 |
| **P1 · 4** | 从日志选区开始排查 | 请求 ID、时间戳要反复复制 | 选中 ID 就能筛选同一请求，选中时间戳就能按指定时区查看，并能返回原行 |
| **P1 · 5** | Markdown 文档导航 | 连续阅读多份文档后难以回到出处 | 可按标题跳转，跨文档前进、后退后恢复原滚动位置和未保存内容 |
| **P2 · 6** | Git 改动和按需查找项目符号 | 读代码时频繁切换编辑器 | 先显示当前文件相对 Git 的改动，再验证手动触发的跨文件符号搜索。未使用时不启动索引 |

**发布准备单独推进。** 下次面向普通用户发布前，优先完成 Developer ID 签名和公证，在干净的 Mac 上验证首次启动。先用真实任务验证上表前三项，再决定是否投入跨平台移植、完整构建系统和常驻项目索引。

**下一版怎样验证价值？** 给两款应用同一份含唯一请求 ID 的 100 MiB 日志和两份仅一个字段不同的 JSON。请使用者找到原始行、指出变化字段并写下结论。记录漏查次数、用时和手动复制次数，同时复测启动、输入、切换标签与长期内存。产品优先级应随实际结果调整。

## 附录 · 测试方法

- **环境**　Apple M1 Pro、16 GiB、macOS 14.8.5，两个正式构建均以 arm64 运行。LightningText 使用本次改写报告前的 Release，Sublime Text 来自[官方 macOS 包](https://download.sublimetext.com/sublime_text_build_4215_mac.zip)。未打开个人项目或加装第三方插件。
- **文件与顺序**　两款使用相同的 `.txt`。多行日志每行 128 字节，含换行符和模拟请求 ID。单行由连续的字母 x 组成。每轮用新的临时用户目录，交替先后顺序。未重启系统或清除文件缓存。
- **计时**　从创建进程前计时，空窗口用系统窗口列表确认。带文件时还要核对标题并在正文区域检测到字形。此数值包含启动时间，不能用来估计在已运行的应用里再打开一个文件，也不表示全文索引已完成。
- **操作与资源**　每轮连续输入 16 次，或用 ⌘1 和 ⌘2 交替切换 16 次，分别去掉前两次预热。采样正文像素变化，切换后核对文件名。常驻内存用 `proc_pid_rusage` 的 RSS 指标跟踪，首窗出现后开始记录，显示正文后约每 20 毫秒采一次。CPU 取首窗后第 2.5 至 5.5 秒的增量。应用包大小用 `du -sk` 测量。
- **适用范围**　这是单台 Mac 的纯文本测试。中文混排、语法高亮、大仓库索引、常驻插件与图表预览需要另测。
