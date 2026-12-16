import AppKit

func L(_ text: String) -> String { Localizer.text(text) }
func T(_ english: @autoclosure () -> String, _ chinese: @autoclosure () -> String) -> String {
    Localizer.chinese ? chinese() : english()
}

/// UI text only. File names, document contents, search history and scope tokens
/// are deliberately never passed through the translator.
enum Localizer {
    static var chinese: Bool { SettingsStore.shared.settings.language == "zh-Hans" }
    static let translations: [String: String] = {
        let rows = """
        Getting Started|快速上手
        Try Sample Files|体验示例文件
        Report an Issue…|报告问题…
        Request a Feature…|建议新功能…
        View Issues|查看问题列表
        GitHub Repository|GitHub 项目主页
        Tools|工具
        Log Monitor Mode|日志监控模式
        Monitor File from End…|从文件尾部开始监控…
        Compare Folders…|对比文件夹…
        Conversions|编解码与时间
        Format SQL|格式化 SQL
        JSON Tree & JSONPath…|JSON 树与 JSONPath…
        Minify JSON|压缩 JSON
        Escape JSON String|转义 JSON 字符串
        Unescape JSON String|反转义 JSON 字符串
        Filter Lines & Follow Log…|按行筛选与日志跟踪…
        Edit CSV Table…|编辑 CSV 表格…
        Base64 Encode|Base64 编码
        Base64 Decode|Base64 解码
        URL Encode|URL 编码
        URL Decode|URL 解码
        Unix Timestamp to UTC|Unix 时间戳转 UTC
        Date to Unix Timestamp|日期转 Unix 时间戳
        Search Temporary Tabs…|搜索临时标签…
        Archive Temporary Tab|临时标签存入历史
        Temporary Tab History…|临时标签历史…
        Workspaces|工作区
        Save Workspace As…|工作区另存为…
        Switch Workspace…|切换工作区…
        JSON Diff Target|JSON 结构对比目标
        Settings|设置
        Preferences…|设置…
        Appearance|外观
        Editing|编辑
        File Associations|文件关联
        Open text files and diagrams with LightningText|用 LightningText 打开文本文件和流程图
        File associations are managed by macOS. Restore Defaults only resets editor settings.|文件关联由 macOS 管理。“恢复默认设置”只重置编辑器设置。
        Double-clicking these file types in Finder will open them in LightningText. macOS may ask you to confirm individual changes.|设置后，在访达中双击以下类型的文件，将使用 LightningText 打开。macOS 可能会要求逐项确认。
        Text and Markdown|文本和 Markdown
        Structured data|结构化数据
        Source code|源代码
        Web development|网页开发
        Set as Default Text Editor|设为默认文本编辑器
        Run LightningText.app to set file associations.|请从 LightningText.app 启动后设置文件关联。
        Stop|停止
        Stopped.|已停止。
        Stopping after the current request…|当前请求结束后停止…
        Interface language|界面语言
        Font|字体
        Console font|控制台字体
        Console font size|控制台字号
        Choose an installed monospaced font.|请选择已安装的等宽字体。
        Interface font size|界面字号
        Font size|字号
        Line padding|上下行距
        Check for Updates…|检查更新…
        Theme|主题
        Monokai (Dark)|Monokai（深色）
        Light|浅色
        Foreground|文字颜色
        Background|背景颜色
        Selection background|选中背景
        Selection text|选中文字
        Caret|光标颜色
        Current line|当前行背景
        Line numbers|行号颜色
        Gutter background|行号背景
        Find highlight|查找高亮
        Live preview|实时预览
        Changes are saved automatically.|修改会自动保存。
        Open in Preview|默认以预览模式打开
        Invalid preview file types.|预览文件类型无效。
        Press Esc to edit. Markdown and HTML previews can load remote resources.|按 Esc 返回编辑。Markdown 和 HTML 预览可能会加载网络资源。
        Text color applies to plain text; syntax highlighting keeps its own colors.|文字颜色用于普通文本；语法高亮保留各自的配色。
        Extra space above and below each text line, in points.|每行文字上下各增加的间距，单位为点。
        Hex uses a monospaced font to keep byte columns aligned.|Hex 使用等宽字体以保持字节列对齐。
        Open JSON…|编辑 JSON…
        Restore Defaults…|恢复默认…
        Reset Colors|重置颜色
        Done|完成
        Saved|已保存
        Tab width|缩进宽度
        Spaces instead of tabs|使用空格缩进
        Show Line Numbers|显示行号
        Toggle Line Numbers|切换行号
        Plug-ins|插件
        Reopen as Text|以文本重新打开
        Show line numbers|显示行号
        Highlight current line|高亮当前行
        Automatic indentation|自动缩进
        Close brackets automatically|自动补全括号
        Scroll past end|允许滚动超过末尾
        Show whitespace|显示空白字符
        None|不显示
        Selected text|仅选区
        All|全部
        Ruler columns|标尺列位置
        Keep web editors (s)|网页编辑器保留时间（秒）
        Only the last hidden diagram or plug-in stays loaded. Set 0 to release it immediately. Reloading keeps your edits and clears undo history.|仅保留最近切到后台的流程图或插件。设为 0 时立即释放。重新加载后保留编辑内容，撤销历史会清空。
        Enter a whole number of seconds from 0 to 3600 for hidden web editors.|网页编辑器保留时间请输入 0 到 3600 之间的整数秒数。
        Transparency (%)|窗口透明度（%）
        Example: 80, 120. Leave empty to hide rulers.|例如：80, 120。留空则隐藏标尺。
        Restore all settings to defaults?|恢复所有默认设置？
        This resets appearance and editing preferences. Your documents are unchanged.|将重置外观和编辑设置，文档内容保持不变。
        Restore Defaults|恢复默认
        Choose an installed font.|请选择已安装的字体。
        Enter a number within the displayed range.|请输入标注范围内的数字。
        Enter comma-separated column numbers from 1 to 1000.|请输入 1 到 1000 之间的列号，多个列号用逗号分隔。
        Invalid preferences JSON. The previous settings are still active.|配置 JSON 格式错误，已保留之前的有效设置。
        Language must be en or zh-Hans.|界面语言必须为 en 或 zh-Hans。
        Unknown theme.|找不到指定的主题。
        Invalid custom theme.|自定义主题的名称、基础主题或颜色无效。
        Could not save settings.|无法保存设置。
        Move window|移动窗口
        File|文件
        Edit|编辑
        Selection|选择
        Find|查找
        Goto|跳转
        View|视图
        Window|窗口
        Help|帮助
        Plug-in Protocol|插件协议
        Tab|标签页
        Hex|十六进制
        Services|服务
        Hide Others|隐藏其他
        Show All|显示全部
        New File|新建文件
        New Window|新建窗口
        More options|更多选项
        Open SSH Folder…|打开 SSH 远程文件夹…
        New Diagram|新建流程图
        Untitled Diagram|未命名流程图
        Diagram|流程图
        Loading diagram…|正在加载流程图…
        Retry|重试
        Could not load the diagram. Check the file or rebuild the app.|无法加载流程图，请检查文件或重新构建应用。
        The diagram editor did not respond. Try saving again.|流程图编辑器没有响应，请重试保存。
        New Tab|新建标签
        Open…|打开…
        Open in Hex…|以 Hex 打开…
        Open Recent|最近打开
        Reopen Closed Tab|重新打开关闭的标签
        Reopen with Encoding|以指定编码重新打开
        Chinese (GB18030 / GBK)|中文（GB18030 / GBK）
        Western (ISO 8859-1)|西欧（ISO 8859-1）
        Close Tab|关闭标签
        Close Window|关闭窗口
        Save|保存
        Save As…|另存为…
        Save All|全部保存
        Undo|撤销
        Redo|重做
        Cut|剪切
        Copy|复制
        Paste|粘贴
        Select All|全选
        Format JSON|格式化 JSON
        Format XML|格式化 XML
        Finder may treat .gitignore as an extensionless file. If so, use Open With → LightningText.|访达可能将 .gitignore 视为无扩展名文件。这时可用「打开方式 → LightningText」打开。
        Hex Mode|Hex 模式
        Insert Bytes|插入字节
        Duplicate Line|复制当前行
        Delete Line|删除行
        Swap Line Up|上移行
        Swap Line Down|下移行
        Toggle Comment|切换注释
        Indent|增加缩进
        Outdent|减少缩进
        Insert Line After|在下方插入行
        Undo Selection|撤销选择
        Redo Selection|重做选择
        Expand Selection to Line|扩展选择到整行
        Split into Lines|拆分为多行选区
        Add Next Occurrence|添加下一处匹配
        Select All Occurrences|选择所有匹配
        Sort and Unique Lines|排序并去重
        Sort / Unique Lines|排序并去重
        Find in Files…|在文件中查找…
        Find…|查找…
        Find Next|查找下一个
        Find Previous|查找上一个
        Replace…|替换…
        Replace Next|替换下一个
        Replace All|全部替换
        Find All|查找全部
        Use Selection for Find|用选区内容查找
        Use Selection for Replace|用选区内容替换
        Incremental Find|增量查找
        Goto Anything…|快速打开…
        Goto Symbol…|跳转到符号…
        Goto Symbol in Project…|跳转到项目符号…
        Goto Line…|跳转到行…
        Go to Byte Offset…|跳转到字节偏移…
        Command Palette…|命令面板…
        Code Folding|代码折叠
        Fold|折叠
        Unfold|展开
        Fold All|全部折叠
        Unfold All|全部展开
        Indent Guides|缩进参考线
        Syntax Highlighting|语法高亮
        Plain Text|纯文本
        Highlight Occurrences|高亮相同内容
        Show Side Bar|显示侧边栏
        Show Files Panel|显示文件面板
        Show Search Panel|显示搜索面板
        Show Git Panel|显示 Git 面板
        Show Console|显示控制台
        Show Minimap|显示缩略图
        Side Bar|侧边栏
        Close Side Bar|关闭侧边栏
        Close Minimap|关闭缩略图
        Word Wrap|自动换行
        Transparency|透明度
        Opaque (0%)|不透明（0%）
        Increase Transparency|增加透明度
        Decrease Transparency|降低透明度
        Bigger Font|增大字号
        Smaller Font|减小字号
        Reset Font Size|重置字号
        Increase Font Size|增大字号
        Decrease Font Size|减小字号
        Toggle Full Screen|切换全屏
        Minimize|最小化
        Zoom|缩放窗口
        Next Tab|下一个标签
        Previous Tab|上一个标签
        Select Next Tab|选择下一个标签
        Select Previous Tab|选择上一个标签
        Select Tab|选择标签
        Last Tab|最后一个标签
        Keyboard Shortcuts|快捷键
        LightningText README|LightningText 使用说明
        Diff Source|设为对比源
        Diff Target|与对比源比较
        Copy File Path|复制文件路径
        Show Git History|显示 Git 历史
        Reveal in Finder|在 Finder 中显示
        Reveal in Sidebar|在侧边栏中显示
        Close Other Tabs|关闭其他标签
        Close Tabs to the Left|关闭左侧标签
        Close Tabs to the Right|关闭右侧标签
        Close Unmodified Tabs|关闭未修改标签
        Close All Tabs|关闭所有标签
        No Recent Files|没有最近文件
        Clear Recent and Closed Files|清除最近文件与关闭记录
        Choose Diff Source on another tab first.|请先在另一个标签上选择“设为对比源”。
        Cancel|取消
        Don't Save|不保存
        Your changes will be lost if you don't save them.|如果不保存，修改的内容将丢失。
        Choose another name or close the other tab first.|请选择其他名称，或先关闭另一个标签。
        Recreate|重新创建
        Overwrite|覆盖
        Keep Editing|继续编辑
        Reload from Disk|从磁盘重新加载
        Quit Without Recovery|不保存恢复数据并退出
        Could not restore the last session.|无法恢复上次会话。
        Could not save the recovery session.|无法保存会话恢复数据。
        untitled|未命名
        untitled — Edited|未命名 — 已修改
        Formatting JSON…|正在格式化 JSON…
        Formatting XML…|正在格式化 XML…
        Malformed XML|XML 结构无效
        Internal DTD subsets are not supported|不支持内部 DTD 子集
        Unexpected declaration|无法识别的声明
        Unexpected closing tag|多余的结束标签
        Unterminated tag|标签未结束
        Formatted output is too large|格式化结果过大
        Missing -->|缺少 -->
        Missing ?>|缺少 ?>
        Missing ]]>|缺少 ]]>
        Binary|二进制
        chars|个字符
        images|张图片
        selected|已选字符
        images selected|张图片已选
        selections|个选区
        lines|行
        bytes|字节
        bytes selected|字节已选
        Position|位置
        Ln|行
        Col|列
        Open Files|打开的文件
        Folders|文件夹
        Scroll tabs left|向左滚动标签
        Scroll tabs right|向右滚动标签
        Show Preview|显示预览
        Split Editor|左右分屏
        Merge Panes|合并分屏
        Open on Right|在右侧打开
        New Tab on Right|在右侧新建标签
        Resize Panes|调整分屏宽度
        Back to Editor|返回编辑
        Could not display the preview.|无法显示预览。
        The preview module could not be loaded. Rebuild the app with ./src/build.sh.|无法加载预览模块。请使用 ./src/build.sh 重新构建应用。
        Word|全词
        Wrap|循环
        Preserve case|保留大小写
        Replace|替换
        Find history|查找历史
        Replacement history|替换历史
        Find and Replace in Files|文件查找与替换
        Case sensitive|区分大小写
        Regex|正则表达式
        Whole word|全词匹配
        Find:|查找：
        Replace:|替换：
        Where:|范围：
        Choose Folder…|选择文件夹…
        Cancel Search|停止查找
        Enter a query and press Return.|输入查找内容后按回车。
        Enter a query.|请输入查找内容。
        Searching…|正在查找…
        Search cancelled.|查找已停止。
        Search changed. Press Find to update results.|查找条件已更改，请点击“查找”更新结果。
        Folder changed. Press Find to search.|文件夹已更改，请点击“查找”。
        Run Find with the current query and scope before replacing.|替换前请先按当前条件和范围执行查找。
        Replace opens modified tabs. Undo per file; Save All writes changes to disk.|替换结果会打开为已修改的标签页。可逐文件撤销，点击“全部保存”写入磁盘。
        Tab Diff|标签对比
        Comparing…|正在对比…
        Comparing current tab contents…|正在对比当前标签内容…
        Previous Change|上一处差异
        Next Change|下一处差异
        Refresh|刷新
        No differences.|内容相同。
        A compared tab was closed or changed mode. Choose Diff Source and Diff Target again.|参与对比的标签已关闭或切换模式，请重新选择对比源和目标。
        Case sensitive (⌥⌘C)|区分大小写（⌥⌘C）
        Regular expression (⌥⌘R)|正则表达式（⌥⌘R）
        Whole word (⌥⌘W)|全词匹配（⌥⌘W）
        Find and replace only in the captured selections|仅在指定选区内查找和替换
        Continue from the other end of the document|到达末尾后从文档另一端继续
        Match the original capitalization (⌥⌘A)|匹配原文本的大小写形式（⌥⌘A）
        ASCII text instead of hexadecimal bytes|查找 ASCII 文本，而非十六进制字节
        Previous match (⇧Enter)|上一个匹配（⇧Enter）
        Next match (Enter)|下一个匹配（Enter）
        Select every match (⌥Enter)|选择所有匹配（⌥Enter）
        Close (Esc)|关闭（Esc）
        Replace all matches (⌃⌥Enter)|替换全部匹配（⌃⌥Enter）
        Replace next (⌥⌘E)|替换下一个（⌥⌘E）
        ASCII text|ASCII 文本
        Hex bytes, e.g. 48 65 78|十六进制字节，例如 48 65 78
        Replacement bytes|替换字节
        Find · ⌃Enter inserts a newline · ↑/↓ recalls history|查找 · ⌃Enter 换行 · ↑/↓ 历史记录
        Find · ⌃Enter for a newline · ↑/↓ for history|查找 · ⌃Enter 换行 · ↑/↓ 历史记录
        Replace · ⇧Enter or ⌃Enter inserts a newline · regular expressions support $1, \\1, \\n, \\t|替换 · ⇧Enter 或 ⌃Enter 换行 · 正则支持 $1、\\1、\\n、\\t
        Replace · ⇧Enter or ⌃Enter for a newline · ↑/↓ for history|替换 · ⇧Enter 或 ⌃Enter 换行 · ↑/↓ 历史记录
        No matches|没有匹配
        Search|查找
        No results|没有结果
        Quick Find|快速查找
        Quick Find Previous|快速查找上一处
        Next Search Result|下一个查找结果
        Previous Search Result|上一个查找结果
        Hide Find Panel|关闭查找面板
        Open File…|打开文件…
        Show Find Panel|显示查找面板
        Toggle Side Bar|切换侧边栏
        Toggle Minimap|切换缩略图
        Toggle Word Wrap|切换自动换行
        Toggle Indent Guides|切换缩进参考线
        Toggle Occurrence Highlights|切换相同内容高亮
        Toggle Hex Mode|切换 Hex 模式
        Toggle Insert Bytes|切换字节插入模式
        Go to Byte Offset…|跳转到字节偏移…
        Invalid bytes|字节格式无效
        End of search range|已到查找范围末尾
        Start of search range|已到查找范围开头
        Open files or a folder|打开文件或文件夹
        Open in Hex|以 Hex 打开
        Search Folder|选择查找文件夹
        Goto Anything…  (⌘P)|快速打开…（⌘P）
        Command Palette…  (⇧⌘P)|命令面板…（⇧⌘P）
        No closed files available to reopen|没有可重新打开的已关闭文件
        Scanning files…|正在扫描文件…
        No matching files|没有匹配的文件
        Enter a byte offset in hex (0x…) or decimal|输入十六进制（0x…）或十进制字节偏移
        The file was removed. Recreate it here or save a copy elsewhere.|文件已被移除。可以重新创建，也可以另存副本。
        Saving over this file could erase someone else's changes. You can save a separate copy.|覆盖保存可能丢失其他程序的修改。你也可以另存副本。
        Reloading from disk will discard your edits. Keeping your edits leaves the disk file untouched.|重新加载将丢弃当前修改。选择继续编辑会保留当前内容，不改动磁盘文件。
        The original file is missing or unreadable. Keep editing and save a separate copy.|原文件丢失或无法读取。可以继续编辑并另存副本。
        Could not save the file|无法保存文件
        Could not change editing mode|无法切换编辑模式
        Editor window is closed.|编辑窗口已关闭。
        An unsaved search tab was closed. Run Find again.|一个未保存的查找标签已关闭，请重新查找。
        Read-only snapshot. Refresh after editing the original tabs.|只读快照，修改原始标签后请刷新对比。
        Characters include spaces and line breaks. Emoji and composed characters count as one. Images are counted separately. All selections are included.|字符数包含空格和换行。Emoji 和组合字符按一个字符计数，图片单独统计，包含全部选区。
        Characters include spaces and line breaks. Emoji and composed characters count as one. All selections are included.|字符数包含空格和换行。Emoji 和组合字符按一个字符计数，包含全部选区。
        Total bytes and selected bytes in the binary buffer.|二进制内容的总字节数及选中字节数。
        Hex bytes|十六进制字节
        Go to Offset…|跳转到偏移…
        Insert Mode|插入模式
        Spelling and Grammar|拼写与语法
        Substitutions|替换选项
        Transformations|文本转换
        Speech|语音
        Writing Direction|书写方向
        Show Fonts|显示字体
        Bold|粗体
        Italic|斜体
        Underline|下划线
        Bigger|增大
        Smaller|减小
        Copy Style|复制样式
        Paste Style|粘贴样式
        Start Speaking|开始朗读
        Stop Speaking|停止朗读
        Make Upper Case|转为大写
        Make Lower Case|转为小写
        Capitalize|首字母大写
        Expected nonempty text|需要非空文本
        Expected column numbers|需要列号数字
        Expected a color dictionary|需要颜色字典
        Font is not installed|字体未安装
        Invalid editor color|颜色无效
        Expected a finite number|需要有效数字
        Expected true or false|需要 true 或 false
        """
        return Dictionary(rows.split(separator: "\n").map { row in
            let parts = row.split(separator: "|", maxSplits: 1).map(String.init)
            return (parts[0], parts[1])
        }, uniquingKeysWith: { old, _ in old })
    }()

    static func english(_ text: String) -> String {
        translations.first(where: { $0.value == text })?.key ?? text
    }

    static func text(_ source: String) -> String {
        let key = english(source)
        guard chinese else { return key }
        if let translated = translations[key] { return translated }
        if key.contains(": ") {
            return key.components(separatedBy: ": ").map { text($0) }.joined(separator: "：")
        }
        for (prefix, translated) in [("About ", "关于 "), ("Hide ", "隐藏 "), ("Quit ", "退出 "),
                                      ("Tab ", "标签 "), ("Toggle ", "切换"), ("Show ", "显示"),
                                      ("Font is not installed: ", "字体未安装："),
                                      ("Invalid editor color: ", "颜色无效："),
                                      ("Expected a finite number: ", "需要有效数字："),
                                      ("Expected true or false: ", "需要 true 或 false：")] {
            if key.hasPrefix(prefix) { return translated + text(String(key.dropFirst(prefix.count))) }
        }
        return key
    }

    static func status(_ value: String) -> String {
        guard chinese else { return value }
        var result = L(value)
        let words = ["images selected", "bytes selected", "selections", "selected", "images", "chars", "bytes", "lines", "Position", "Ln", "Col"]
        for word in words {
            result = result.replacingOccurrences(of: "\\b" + NSRegularExpression.escapedPattern(for: word) + "\\b",
                                                with: L(word), options: .regularExpression)
        }
        result = result.replacingOccurrences(of: "(\\d+) matches", with: "$1 处匹配", options: .regularExpression)
            .replacingOccurrences(of: "(\\d+) match", with: "$1 处匹配", options: .regularExpression)
            .replacingOccurrences(of: "(\\d+) of (\\d+)", with: "$1 / $2", options: .regularExpression)
        return result
    }

    static func menu(_ menu: NSMenu) {
        menu.title = L(menu.title)
        for item in menu.items where !item.isSeparatorItem {
            let key = item.title.isEmpty ? (item.submenu?.title ?? "") : item.title
            item.identifier = NSUserInterfaceItemIdentifier(english(key))
            item.title = L(item.identifier?.rawValue ?? item.title)
            if let submenu = item.submenu { self.menu(submenu) }
            if let tip = item.toolTip { item.toolTip = L(tip) }
        }
    }

    static func apply(to window: NSWindow) {
        if ["Settings", "Find and Replace in Files", "Tab Diff"].contains(english(window.title)) {
            window.title = L(window.title)
        }
        if let content = window.contentView { apply(to: content) }
    }

    static func apply(to view: NSView) {
        if let label = view as? LocalizedLabel { label.stringValue = L(label.key) }
        // Setting even an empty title changes AppKit's image-only layout.
        if let button = view as? NSButton, !(button is NSPopUpButton), button.imagePosition != .imageOnly {
            button.title = L(button.title)
        }
        if let tip = view.toolTip { view.toolTip = L(tip) }
        view.needsDisplay = true
        for child in view.subviews { apply(to: child) }
    }
}

final class LocalizedLabel: NSTextField {
    let key: String
    init(_ key: String) {
        self.key = key
        super.init(frame: .zero)
        isEditable = false; isSelectable = false; isBordered = false; drawsBackground = false
        stringValue = L(key)
    }
    required init?(coder: NSCoder) { fatalError() }
}
