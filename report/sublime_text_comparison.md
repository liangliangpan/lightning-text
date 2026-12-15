# LightningText 与 Sublime Text 对比

**2026 年 12 月 15 日 · LightningText 1.0 构建号 11 · Sublime Text 4 Build 4215** · [English](sublime_text_comparison.en.md)

在 Apple M6、16 GiB 内存的 Mac 上，默认设置下打开 100 MiB 日志，LightningText 显示正文的中位时间比 Sublime Text **早约 608.8 毫秒**。两边都关闭自动换行后，相差约 **522.4 毫秒**。每次均使用新进程和空白配置，已运行的编辑器打开文件或恢复工作区时，结果可能不同。

排查接口故障时，LightningText 可以在同一窗口跟踪日志、重放请求和比较 JSON 响应。需要追踪大型项目的调用关系或跨平台共享开发环境时，可以考虑 Sublime Text 的项目索引、引用查找和 Python 扩展。参见[功能逐项对比](#功能逐项对比)和[测试方法](#测试方法)。

## 启动到显示内容

每项启动四次，单位为毫秒。表中列出中位数，括号中为最短和最长耗时。打开文件时计时到正文可见，空白启动计时到窗口出现。

![打开 100 MiB 日志的中位时间，LightningText 为 240.5 毫秒，Sublime Text 为 849.3 毫秒。](charts/launch_time.svg)

| 场景 | LightningText | Sublime Text |
| --- | ---: | ---: |
| 空窗口 | 146.0 (138.6–167.5) | 261.9 (235.7–277.4) |
| 10 MiB 日志 | 174.1 (157.6–184.7) | 315.5 (296.9–340.4) |
| 10 MiB 单行 | 176.3 (171.1–186.6) | 309.5 (277.5–341.2) |
| 100 MiB 日志 | 240.5 (229.6–257.4) | 849.3 (830.9–874.8) |
| 100 MiB 日志，关闭换行 | 238.0 (213.4–260.3) | 760.5 (741.7–772.5) |

前四行采用各自默认设置。LightningText 默认关闭自动换行，Sublime Text 默认为 `auto`。最后一行把两边的 `word_wrap` 都设为 `false`。窗口宽度和渲染方式等仍有差异，不能把全部时间差归因于读文件。

## 编辑延迟

从发送按键事件计时到首行正文发生变化，单位为毫秒。在已激活的编辑器窗口内，从 10 MiB 日志开头连续输入 `x`，或交替按 ⌘1 和 ⌘2 切换两个 1 MiB 文件。

![输入字符的中位时间为 36.4 和 41.6 毫秒，切换标签为 20.0 和 48.0 毫秒。](charts/editing_latency.svg)

| 操作 | 编辑器 | 中位数 | P95 | 范围 |
| --- | ---: | ---: | ---: | ---: |
| 插入字符 | LightningText | 36.4 | 52.5 | 12.1–62.0 |
| 插入字符 | Sublime Text | 41.6 | 54.1 | 31.0–60.6 |
| 切换标签 | LightningText | 20.0 | 35.1 | 13.6–46.0 |
| 切换标签 | Sublime Text | 48.0 | 55.3 | 32.6–58.2 |

每行包含 56 次有效操作。P95 取从快到慢排序后的第 54 个值。结果包括事件传递、渲染和采样耗时。几毫秒的差距可能来自屏幕刷新时机。

## 内存与空闲 CPU

窗口出现 5.5 秒时的主进程常驻内存（RSS），单位为 MiB。前两列数据为四次运行的中位数和范围。最后两列分别为 LightningText（LT）与 Sublime Text（ST）每次采样峰值的中位数。

![默认打开 100 MiB 日志，主进程常驻内存中位数为 205.8 和 237.7 MiB。](charts/resident_memory.svg)

| 场景 | LightningText | Sublime Text | LT 峰值 | ST 峰值 |
| --- | ---: | ---: | ---: | ---: |
| 空窗口 | 91.9 (91.8–94.5) | 150.1 (134.3–163.7) | 92.1 | 161.4 |
| 10 MiB 日志 | 104.3 (104.2–109.9) | 151.0 (149.8–177.6) | 104.6 | 173.0 |
| 10 MiB 单行 | 108.3 (103.1–108.5) | 138.6 (137.6–139.7) | 108.6 | 160.6 |
| 100 MiB 日志 | 205.8 (205.6–205.9) | 237.7 (236.6–238.2) | 206.1 | 260.1 |
| 100 MiB 日志，关闭换行 | 205.7 (205.7–205.7) | 237.3 (235.9–237.7) | 206.0 | 256.0 |

默认打开 100 MiB 日志后，LightningText 主进程空闲 CPU 中位数为 **0.11%**（0.11–0.12%），Sublime Text 为 **0.05%**（0.04–0.14%）。单个核心满载为 100%。两者的主进程都基本空闲。数据不包含辅助进程和插件宿主。

## 文件夹搜索大文件

此项仅测 LightningText。勾选「搜索大文件」，在只含一个未打开的 UTF-8 文件的目录中查找普通文本 `NEEDLE`。12 次都在预期位置找到文末唯一匹配，没有跳过文件。每项启动三个新进程，表中列出中位数和范围。

![两种文件大小下，搜索多行文本的峰值 RSS 约 97 MiB，单行约 96 MiB。](charts/search_memory.svg)

| 文件 | 耗时（毫秒） | 峰值 RSS（MiB） |
| --- | ---: | ---: |
| 32 MiB 多行 | 360.8 (359.9–362.3) | 97.1 (97.1–97.2) |
| 32 MiB 单行 | 354.6 (353.8–358.3) | 95.9 (95.8–96.0) |
| 96 MiB 多行 | 1008.2 (987.1–1013.0) | 97.1 (97.1–97.1) |
| 96 MiB 单行 | 985.9 (978.7–991.9) | 95.9 (95.9–96.0) |

文件变为三倍大，耗时随之增加，峰值 RSS 基本持平。[搜索实现](https://github.com/liangliangpan/lightning-text/blob/main/src/mac/sources/lightning_text/core/project_search.swift)对满足条件的单行普通文本查询分块读取。正则、多行查询和部分编码可能需要另行确认读取全文。表中数据仅适用于分块搜索。

## 与构建号 10 对照

另外交替启动两个版本的 LightningText，每个场景各测八次，到达计时终点就关闭进程。该组启动间隔比上面的跨应用对比短，请在同一行内比较，单位为毫秒。

| 场景 | 构建号 10 | 构建号 11 |
| --- | ---: | ---: |
| 空窗口 | 175.7 (144.2–179.9) | 173.4 (168.3–176.3) |
| 100 MiB 日志 | 256.8 (214.9–268.0) | 264.7 (241.3–288.3) |

新版空窗口中位耗时缩短 2.3 毫秒，100 MiB 日志显示正文的中位耗时增加 7.9 毫秒。两组范围均有重叠，现有样本不足以说明启动速度有稳定变化。

## 测试方法

- **环境**　在 macOS 27.2、Apple M6、16 GiB 内存的同一台 Mac 上，两款程序均以 arm64 原生运行。使用 LightningText Release 和 [Sublime Text 官方 Mac 包](https://download.sublimetext.com/sublime_text_build_4215_mac.zip)。内部对照使用[构建号 10](https://github.com/liangliangpan/lightning-text/tree/0806ff4f824198fce2a2250e0eab7a9824e3febb)。
- **启动**　交替改变测试顺序，每次使用全新配置直接启动可执行文件，不清空系统缓存。两款应用的默认窗口分别为 1,240 × 780 和 784 × 620 点。从创建进程前开始计时，约每 2 毫秒检查一次窗口，另有采样开销。打开文件需同时匹配文件名并在标签栏下方固定区域检测到正文字形。此时后台工作可能仍在继续。
- **输入文件**　日志每行含换行符 LF 共 128 字节，内容为 ASCII。10 MiB 单行文件全部是字符 `x`，无换行。1 MiB 为 1,048,576 字节。
- **编辑**　每款编辑器每项启动四次，每次连续操作 16 次，丢弃头两次。确认窗口在前台后，将 macOS 按键事件定向发送到测试进程，在远离光标的区域检测正文像素变化。每次切换均核对目标文件名。两款编辑器都使用正式版程序，不加载测试插件。从发送事件前开始计时，不计实体键盘硬件延迟。
- **资源**　从窗口出现起采样主进程 5.5 秒，正文出现后约每 20 毫秒一次，可能漏掉间隔内的短暂峰值。空闲 CPU 取第 2.5 至 5.5 秒之间进程 CPU 时间的增量。
- **搜索**　临时优化构建对搜索调用计时，用 `getrusage` 获取含启动阶段在内的主进程峰值 RSS。重复写入以换行符或点号结尾的 16 字节记录，将最后七个字节换成 `NEEDLE` 和 LF。区分大小写，启用常规单行查询选项。搜索峰值与打开文件的采样内存属于不同场景。

## 功能逐项对比

**内置**包含随应用提供的官方插件，即使图标默认隐藏。**扩展**表示需要另装第三方包。表中列举的扩展用于说明可选路径，未逐一安装验证，也不保证与另一款产品功能完全相同。

### 文本编辑与代码工程

| 功能点 | LightningText | Sublime Text | 判断 |
| --- | --- | --- | --- |
| 多光标与列选 | 下一个匹配、全选匹配、矩形选区 | 多选、列选、拆分为多行选区 | 都能批量修改 |
| 快速导航 | ⌘P 找文件，⌘R 查当前文档符号 | Goto Anything、文件内和项目级符号 | 文件内导航相近 |
| 分栏布局 | 左右双文档，或源码加实时预览 | 支持多列、多行、四格和标签多选 | 多文件并看选 Sublime |
| 跨文件查找替换 | 可预览、逐项替换、撤销，支持未保存内容 | Find in Files 支持指定范围和批量替换 | 两者都有，注意下方限制 |
| 跨文件找定义和引用 | ⇧⌘R 按需扫描[本地声明](../GUIDE.md#project-symbols)，含未保存改动。无常驻索引，不做语义引用分析 | [索引](https://www.sublimetext.com/docs/indexing.html)支持查定义和引用 | 追踪调用方可选 Sublime |
| 代码补全 | 无项目级上下文补全 | [根据项目代码推荐补全](https://www.sublimetext.com/docs/completions.html) | Sublime 占优 |
| 运行构建和定位报错 | 点击 zsh 或 SSH 控制台中的路径和行号跳到源码，切换目录保留原会话 | [构建系统](https://www.sublimetext.com/docs/build_systems.html)能从输出跳到报错行 | 可按需选择交互式终端或可复用的构建规则 |
| 查看 Git 改动 | 本地仓库状态、行号变更标记、差异、整文件暂存、提交、历史、分支和同步 | [分支和文件状态](https://www.sublimetext.com/docs/git_integration.html)、[行级增量差异](https://www.sublimetext.com/docs/incremental_diff.html) | LightningText 按文件暂存 |
| 随手记和恢复 | 恢复草稿、搜索临时标签、归档、命名工作区 | 退出时保留会话，[项目定义与个人工作区分离](https://www.sublimetext.com/docs/projects.html) | 个人草稿与团队配置各有侧重 |

**搜索范围。** 文件夹搜索默认跳过超过 16 MiB 的未打开文件，在筛选中勾选「搜索大文件」可纳入搜索。点击跳过数量可查看原因。大文件正则、多行和部分非 UTF-8 搜索需要单独授权本次全文读取。含磁盘大文件匹配或超过 10,000 条被截断的结果只读。

**远程工作。** 支持保存和置顶 SSH 连接、浏览 SFTP 文件夹、后台上传目录和编辑不超过 16 MiB 的远程文本。后台保存前核对原始摘要。恢复的草稿保留来源，等待手动重连。Git 和目录扫描针对本地路径，远程文件可以按已打开标签搜索。

### 日志、接口与数据

| 功能点 | LightningText | Sublime Text | 判断 |
| --- | --- | --- | --- |
| 实时追日志 | 可从本地或 SSH 文件尾部开始，查看上下文、筛选、暂停滚动和跟踪轮转 | 内置查找，持续跟踪可配合终端工具 | LightningText 步骤少 |
| HTTP 接口测试 | [内置 Postman 工具](https://github.com/liangliangpan/lightning-text/blob/main/plugins/postman/README.md)，支持 cURL、环境、集合和断言 | 可装 [Requester](https://packagecontrol.io/packages/Requester) | LightningText 开箱可用 |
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
| Markdown 和 HTML | 支持 Markdown 大纲、全页或实时分栏预览、本地和远程资源，也支持 SVG 预览。Markdown 截图保存到 `assets/` | 内置源码编辑，Markdown 渲染可装 [MarkdownPreview](https://packagecontrol.io/packages/MarkdownPreview) |
| 流程图和脑图 | 内置 draw.io 和脑图编辑，流程图可演示 | 需另配图表编辑工具或扩展 |
| 定制编辑命令 | [JavaScript 文本命令](../plugins/README.md)可从工具菜单、右键菜单或快捷键触发，读取选区位置，按授权修改选区或全文 | [Python API](https://www.sublimetext.com/docs/api_reference.html)可操作窗口、视图、监听事件，支持[按上下文绑定按键](https://www.sublimetext.com/docs/key_bindings.html) |
| 扩展获取 | 随应用内置或安装 ZIP，按能力授权 | [Package Control](https://packagecontrol.io/) 提供包搜索、安装与更新 |
| 平台与安装 | 当前发行包面向 Apple 芯片、macOS 13 及以上。本地签名，尚未公证 | macOS、Windows、Linux，macOS 官方包包含 Intel 和 Apple 芯片版本 |
| 费用 | 自有代码按 [GPLv3](../LICENSE) 开源，无需购买使用许可 | 可免费评估，持续使用需[购买许可](https://www.sublimetext.com/buy) |

功能依据为 [LightningText 使用说明](../readme_cn.md)、[项目搜索实现](https://github.com/liangliangpan/lightning-text/blob/main/src/mac/sources/lightning_text/core/project_search.swift)、[Sublime Text 官方功能介绍](https://www.sublimetext.com/)和 4215 安装包中的默认菜单、键位及配置。LightningText 可以读取部分 Sublime 偏好，现有 Python 包、项目文件与自定义键位不能直接导入。
