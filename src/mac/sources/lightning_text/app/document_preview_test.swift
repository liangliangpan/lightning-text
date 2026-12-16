import AppKit

enum DocumentPreviewTest {
    static func run() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.mainMenu = MainMenu.build(appName: "LightningText")
        SyntaxRegistry.register(DefaultSyntaxes.all)
        let board = NSPasteboard.withUniqueName()
        let controller = MainWindowController(pasteboard: board)
        controller.showWindow(nil)
        let bar = controller.tabBarForPreview
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { board.releaseGlobally(); try? manager.removeItem(at: root) }
        var checks = 0, failures = 0
        func check(_ ok: Bool, _ message: String) {
            checks += 1
            if !ok { print("preview FAIL \(message)"); failures += 1 }
        }
        func spin(_ seconds: Double) {
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        }
        func stage(_ name: String) {
            guard CommandLine.arguments.contains("--profile-preview") else { return }
            print("preview \(name)")
            fflush(stdout)
            spin(8)
        }
        func click() {
            autoreleasepool { bar.previewButton?.performClick(nil) }
        }
        // Use the public WebKit selector dynamically so the test itself does
        // not introduce a WebKit dependency into the editor.
        func rendered(_ condition: String, in target: MainWindowController? = nil) -> Bool {
            let controller = target ?? controller
            let until = Date().addingTimeInterval(5)
            while Date() < until {
                spin(0.05)
                guard controller.preview != nil || controller.split?.live != nil else { return false }
                var done = false, ok = false
                let block: @convention(block) (AnyObject?, NSError?) -> Void = { value, error in
                    done = true
                    ok = (value as? Bool) == true
                }
                autoreleasepool {
                    _ = (controller.preview ?? controller.split?.live)?.view.perform(NSSelectorFromString("evaluateJavaScript:completionHandler:"),
                        with: "Boolean(\(condition))", with: block)
                }
                while !done && Date() < until { spin(0.01) }
                if ok { return true }
            }
            return false
        }
        func followLink(_ selector: String, until condition: () -> Bool) -> Bool {
            let link = "document.querySelector('\(selector)')"
            guard rendered("!!\(link)") else { return false }
            _ = (controller.preview ?? controller.split?.live)?.view.perform(
                NSSelectorFromString("evaluateJavaScript:completionHandler:"), with: "\(link).click()", with: nil)
            let deadline = Date().addingTimeInterval(5)
            while !condition() && Date() < deadline { spin(0.025) }
            return condition()
        }
        do {
            let sample = GapBuffer(string: "# 初始 😀 ###\n~~~txt\n# ignored\n~~~\n## Middle\n    # code\nTitle\n===\n\nLast\n---\n## Middle\n#tag")
            let outline = MarkdownHeading.scan(sample, LineIndex(units: sample.units))
            check(outline.map(\.level) == [1,2,1,2,2] && outline.map(\.title) == ["初始 😀","Middle","Title","Last","Middle"] &&
                  outline.map(\.line) == [0,4,6,9,11], "Markdown ATX, Setext, fences, repeated titles and Unicode")
            func openOutline() {
                controller.showSymbolPanel(nil)
                let end = Date().addingTimeInterval(3)
                while controller.overlayItems.first?.payload as? MarkdownHeading == nil && Date() < end { spin(0.01) }
            }
            let folder = root.appendingPathComponent("docs")
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            let md = folder.appendingPathComponent("笔记.MD")
            let html = folder.appendingPathComponent("index.html")
            let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")!
            try png.write(to: folder.appendingPathComponent("例 图.png"))
            let original = "|A|B|\n|---|---|\n|1|2|\n\n![ok](例%20图.png)\n\n" + String(repeating: "line\n\n", count: 120)
            try original.write(to: md, atomically: true, encoding: .utf8)
            check(bar.previewButton == nil, "plain text has no eye")
            controller.open(urls: [md])
            let document = controller.activeDocument
            document.insertPastedText("# 未保存 😀\n\n")
            controller.activeEditorForPreview.afterEdit()
            openOutline()
            controller.overlayDidChangeQuery("未保存")
            check(controller.overlayItems.first?.keyHint == "H1", "filter current unsaved headings")
            if let first = controller.overlayItems.first { controller.overlayDidChoose(first, index: 0) }
            check(document.selections.primary.start == 0, "outline navigates source")
            document.insertPastedText("## Added\n")
            openOutline()
            check(controller.overlayItems.count == 2, "reopening outline reindexes edits")
            controller.overlayDidCancel()
            document.undoLast()
            document.selections.setPrimary(Selection(5, 8))
            controller.activeEditorForPreview.setScroll(y: 300)
            let editor = controller.activeEditorForPreview
            let scroll = editor.scrollY, selection = document.selections
            check(NSClassFromString("LTDocumentPreview") == nil, "lazy loading")
            guard let eye = bar.previewButton else { return 1 }
            check(eye.frame.minX >= bar.windowDragView.frame.maxX && bar.windowDragView.frame.width >= 60 &&
                  bar.hitTest(eye.frame.center) === eye, "eye hit area and drag space")
            stage("before")
            weak var webView: NSView?
            autoreleasepool {
                click()
                webView = controller.preview?.view
                check(editor.isHidden && webView?.window === controller.window, "preview replaces editor")
                check(rendered("document.querySelector('h1')?.textContent === '未保存 😀' && document.querySelectorAll('td').length === 2 && document.images[0]?.naturalWidth === 1 && document.body.classList.contains('markdown-body')"), "live Markdown, table, local image and CSS")
                openOutline()
                if let first = controller.overlayItems.first { controller.overlayDidChoose(first, index: 0) }
                check(controller.preview?.view === webView && document.selections.primary.start == selection.primary.start, "outline keeps full preview and source selection")
                stage("active")
                if CommandLine.arguments.contains("--profile-preview") {
                    controller.toggleSplit(nil)
                    stage("split")
                    click()
                }
                controller.undo(nil)
                controller.cut(nil)
                controller.paste(nil)
                check(document.isDirty && (try? String(contentsOf: md, encoding: .utf8)) == original, "read-only preview leaves disk untouched")
                click()
            }
            spin(0.2)
            check(controller.preview == nil && webView == nil, "release on return")
            check(!editor.isHidden && controller.window?.firstResponder === editor && scroll > 0 && editor.scrollY == scroll &&
                selection.items == document.selections.items, "restore selection, scroll and focus")
            stage("closed")
            controller.undo(nil)
            check(!document.isDirty, "undo history intact")
            board.setData(png, forType: .png)
            controller.paste(nil)
            click()
            check(rendered("Array.from(document.images).some(i => i.src.includes('/assets/') && i.naturalWidth === 1)"),
                  "unsaved inline image")
            check(!manager.fileExists(atPath: folder.appendingPathComponent("assets").path), "no assets written")
            controller.escapePressed()
            check(controller.preview == nil && controller.activeRich != nil, "return to image editor")
            controller.saveDocument(nil)
            let reopened = try Document.load(url: md)
            check(reopened.richText != nil, "reopen saved inline image")
            controller.addTab(document: reopened)
            click()
            check(rendered("document.querySelector('img[alt=image]')?.naturalWidth === 1"), "render saved assets")

            let external = root.appendingPathComponent("outside.png")
            try png.write(to: external)
            try manager.createSymbolicLink(at: folder.appendingPathComponent("link.png"), withDestinationURL: external)
            try "p { color: rgb(11, 22, 33) }".write(to: folder.appendingPathComponent("local.css"), atomically: true, encoding: .utf8)
            try manager.copyItem(atPath: "/System/Library/Fonts/Monaco.ttf", toPath: root.appendingPathComponent("test.ttf").path)
            try "@font-face {font-family: Fixture; src: url(test.ttf)} p {font-family: Fixture}".write(
                to: root.appendingPathComponent("parent.css"), atomically: true, encoding: .utf8)
            try "p {letter-spacing: 3px}".write(to: root.appendingPathComponent("remote.css"), atomically: true, encoding: .utf8)
            // Exercise real network loading without contacting any external service.
            let server = Process(), pipe = Pipe()
            server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            server.currentDirectoryURL = root
            server.arguments = ["-u", "-c", """
            from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
            class Handler(SimpleHTTPRequestHandler):
                def do_GET(self):
                    if self.headers.get('Referer') or self.path not in ('/outside.png', '/remote.css'):
                        return self.send_error(403)
                    super().do_GET()
            server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
            print(server.server_port)
            server.serve_forever()
            """]
            server.standardOutput = pipe
            server.standardError = FileHandle.nullDevice
            try server.run()
            defer { if server.isRunning { server.terminate(); server.waitUntilExit() } }
            let port = String(decoding: pipe.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard Int(port) != nil else { print("preview FAIL HTTP fixture"); return 1 }
            let base = "http://127.0.0.1:" + port
            var opened: URL?
            controller.openExternalLink = { opened = $0 }
            let page = """
            <html><head><link rel="stylesheet" href="local.css"><style>p {font-size: 19px}</style>
            <link rel="stylesheet" href="../parent.css"><link rel="stylesheet" href="\(base)/remote.css">
            <meta http-equiv="refresh" content="0; url=https://example.invalid">
            </head><body><p onclick="alert(1)">测试</p><script>document.body.remove()</script>
            <iframe src="about:blank"></iframe><img src="link.png"><img src="\(base)/outside.png">
            <img src="../outside.png"><img src="\(external.absoluteString)"><img src="\(external.path)">
            <form><button>Submit</button></form><a href="javascript:alert(1)">no</a>
            <a href="custom:launch">no</a><a href="https://example.invalid/page?q=1#part" target="_blank">web</a></body></html>
            """
            try page.write(to: html, atomically: true, encoding: .utf8)
            controller.open(urls: [html])
            check(controller.preview == nil && bar.previewButton != nil, "switching tabs releases preview")
            controller.activeDocument.insertPastedText("<!-- unsaved -->")
            controller.activeEditorForPreview.afterEdit()
            click()
            check(rendered("document.querySelector('p')?.textContent === '测试' && getComputedStyle(document.querySelector('p')).color === 'rgb(11, 22, 33)' && getComputedStyle(document.querySelector('p')).fontSize === '19px'"), "HTML with local and embedded CSS")
            check(rendered("document.images.length === 5 && Array.from(document.images).every(i => i.naturalWidth === 1)"),
                  "HTML loads parent, absolute, file URL, symlink and HTTP images")
            check(rendered("getComputedStyle(document.querySelector('p')).letterSpacing === '3px' && Array.from(document.fonts).some(f => f.status === 'loaded')"),
                  "remote CSS and a font relative to a parent stylesheet")
            check(rendered("!document.querySelector('script,iframe,[onclick],meta[http-equiv=refresh i],form') && document.querySelectorAll('a[href]').length === 1") && opened == nil,
                  "no script, refresh, form, unsafe scheme or automatic launch")
            check(followLink("a[href]") { opened?.absoluteString == "https://example.invalid/page?q=1#part" } &&
                  controller.activeDocument.url == html && controller.preview != nil, "HTML hands external links to the browser")
            controller.saveDocument(nil)
            check(controller.preview != nil && !controller.activeDocument.isDirty &&
                  (try? String(contentsOf: html, encoding: .utf8)) == "<!-- unsaved -->" + page, "save the source from preview")
            controller.showFind(nil)
            check(controller.preview == nil && controller.findPanel?.isHidden == false, "find returns to source")
            controller.hideFindPanel()
            click()
            controller.toggleHex(nil)
            check(controller.preview == nil && bar.previewButton == nil, "hex mode hides preview")
            for _ in 0..<12 { controller.newDocument() }
            controller.open(urls: [md])
            controller.window?.setContentSize(NSSize(width: 480, height: 400))
            controller.window?.contentView?.layoutSubtreeIfNeeded()
            guard let button = bar.previewButton else { return 1 }
            let arrows = bar.subviews.compactMap { $0 as? NSButton }.filter {
                !$0.isHidden && !bar.creationButtons.contains($0) && $0 !== button && $0 !== bar.splitButton
            }
            check(arrows.count == 2 && arrows.allSatisfy { $0.frame.maxX <= bar.newTabButton.frame.minX } &&
                  bar.newTabButton.frame.maxX == bar.creationButtons.first { $0.identifier?.rawValue == PluginLibrary.aiID }?.frame.minX &&
                  bar.creationButtons.allSatisfy { !$0.isHidden && $0.frame.maxX <= bar.windowDragView.frame.minX } &&
                  bar.windowDragView.frame.width >= 60 &&
                  button.frame.minX >= bar.windowDragView.frame.maxX && button.frame.maxX <= bar.splitButton.frame.minX &&
                  bar.splitButton.frame.maxX <= bar.bounds.width, "overflow controls, drag area, eye, split and AI Hub do not overlap")
            click()
            check(rendered("matchMedia('(prefers-color-scheme: dark)').matches && document.body.classList.contains('markdown-body')"),
                  "dark editor theme")
            SettingsStore.shared.mutate { $0.language = "zh-Hans"; $0.colorScheme = "Light" }
            check(button.toolTip == "返回编辑" && button.title.isEmpty &&
                  rendered("matchMedia('(prefers-color-scheme: light)').matches"), "live language and light theme")
            if let window = controller.window,
               let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                   windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                   isARepeat: false, keyCode: 53) {
                app.sendEvent(escape)
            }
            check(controller.preview == nil && button.toolTip == "显示预览", "Escape from the web view")
            for _ in 0..<4 {
                controller.tabBarDidTogglePreview()
                controller.tabBarDidTogglePreview()
            }
            spin(0.1)
            check(controller.preview == nil && !controller.activeEditorForPreview.isHidden, "close during navigation")
            controller.addTab(document: Document(string: "", url: folder.appendingPathComponent("input.md")))
            controller.activeEditorForPreview.setMarkedText("# 中文", selectedRange: NSRange(location: 4, length: 0),
                replacementRange: NSRange(location: NSNotFound, length: 0))
            click()
            check(rendered("document.querySelector('h1')?.textContent === '中文'"), "commit marked input before rendering")
            click()
            check(controller.activeDocument.string(in: 0..<controller.activeDocument.length) == "# 中文",
                  "commit marked input exactly once")
            controller.window?.setContentSize(NSSize(width: 1100, height: 620))
            let current = controller.activeDocument
            let sourceEditor = controller.activeEditorForPreview
            weak var liveView: NSView?
            autoreleasepool {
                click()
                liveView = controller.preview?.view
                bar.splitButton.performClick(nil)
                check(controller.preview == nil && controller.split?.live?.view === liveView &&
                      !sourceEditor.isHidden && sourceEditor.frame.maxX < (liveView?.frame.minX ?? 0) &&
                      controller.window?.firstResponder === sourceEditor, "turn full preview into a split")
                check(rendered("document.querySelector('h1')?.textContent === '中文'"), "split renders current buffer")
                if let window = controller.window, let divider = controller.split?.divider,
                   let area = divider.superview, let live = controller.split?.live {
                    func event(_ kind: NSEvent.EventType, x: CGFloat, clicks: Int = 1) -> NSEvent {
                        let point = area.convert(NSPoint(x: x, y: divider.frame.midY), to: nil)
                        return NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [],
                            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                            context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)!
                    }
                    func drag(to x: CGFloat, releaseAt finalX: CGFloat? = nil) {
                        let down = event(.leftMouseDown, x: divider.frame.minX + 3)
                        check(window.contentView?.hitTest(down.locationInWindow) === divider, "divider remains reachable")
                        divider.mouseDown(with: down)
                        divider.mouseDragged(with: event(.leftMouseDragged, x: x + 3))
                        divider.mouseUp(with: event(.leftMouseUp, x: (finalX ?? x) + 3))
                        check(window.areCursorRectsEnabled, "preview divider releases cursor tracking")
                    }
                    func collapsed() -> Bool {
                        sourceEditor.isHidden && divider.frame.minX == 0 && divider.frame.width == 7 &&
                            live.view.frame.minX == 7 && live.view.frame.maxX == area.bounds.maxX &&
                            controller.split?.live === live
                    }
                    drag(to: 61)
                    check(!sourceEditor.isHidden && sourceEditor.frame.width == 61, "drag up to the snap threshold")
                    drag(to: 63, releaseAt: 60)
                    check(collapsed() && live.hasFocus, "snap to preview and focus it at 60 points")
                    controller.toggleSidebar()
                    window.setContentSize(NSSize(width: 700, height: 500))
                    controller.layoutChrome()
                    check(collapsed(), "resize and sidebar preserve the collapsed source")
                    window.makeFirstResponder(nil)
                    controller.undo(nil)
                    check(current.string(in: 0..<current.length) == "# 中文" && !controller.isTextEditor,
                          "hidden source stays read-only even if preview loses focus")
                    drag(to: 58, releaseAt: 61)
                    check(!sourceEditor.isHidden && sourceEditor.frame.width == 61,
                          "release above the threshold expands the source")
                    drag(to: 200)
                    check(!sourceEditor.isHidden && sourceEditor.frame.width == 200 &&
                          window.firstResponder === sourceEditor, "drag the handle right to resume editing")
                    controller.toggleSidebar()
                    window.setContentSize(NSSize(width: 1100, height: 620))
                    controller.layoutChrome()
                    drag(to: -50)
                    check(collapsed(), "drag past the left edge")
                    divider.mouseDown(with: event(.leftMouseDown, x: divider.frame.midX, clicks: 2))
                    check(!sourceEditor.isHidden && abs(sourceEditor.frame.width - live.view.frame.width) <= 1 &&
                          window.firstResponder === sourceEditor, "double click restores equal panes and editing")
                    drag(to: 0)
                    controller.showFind(nil)
                    check(!sourceEditor.isHidden && controller.split?.live === live,
                          "find reveals the source without replacing the preview")
                    controller.hideFindPanel()
                } else { check(false, "live preview divider") }
                controller.window?.makeFirstResponder(liveView)
                controller.cut(nil)
                controller.undo(nil)
                check(current.string(in: 0..<current.length) == "# 中文", "read-only pane cannot edit the other side")
                controller.window?.makeFirstResponder(sourceEditor)
                for i in 1...10 {
                    current.selections.setPrimary(Selection(0, current.length))
                    current.insertPastedText("# 版本 \(i)")
                    sourceEditor.afterEdit()
                }
                check(rendered("document.querySelector('h1')?.textContent === '版本 10' && document.head.querySelectorAll('style').length === 1") &&
                      controller.split?.live?.view === liveView, "latest edit wins without reloading the web view")
                controller.undo(nil)
                check(rendered("document.querySelector('h1')?.textContent === '版本 9'"), "live undo")
                controller.redo(nil)
                check(rendered("document.querySelector('h1')?.textContent === '版本 10'"), "live redo")
                current.insertPastedText("\n\n- [x] done")
                sourceEditor.afterEdit()
                check(rendered("document.querySelector('li.task-list-item input')?.checked && getComputedStyle(document.querySelector('li')).listStyleType === 'none'"), "task list has one checkbox marker")
                click()
                check(controller.split == nil && controller.preview?.view === liveView, "eye expands the same preview")
                bar.splitButton.performClick(nil)
                board.clearContents()
                board.setData(png, forType: .png)
                controller.paste(nil)
                check(controller.activeRich != nil && rendered("document.images[0]?.naturalWidth === 1"), "paste image into a split")
                controller.split?.divider.move?(0)
                check(controller.activeRich?.isHiddenOrHasHiddenAncestor == true, "collapse the rich text source")
                bar.splitButton.performClick(nil)
                check(controller.activeRich?.isHiddenOrHasHiddenAncestor == false &&
                      controller.window?.firstResponder === controller.activeRich, "merge restores the rich text source")
            }
            spin(0.2)
            check(controller.split == nil && liveView == nil && controller.activeDocument === current &&
                  controller.activeRich != nil, "merge releases the web view and preserves the editor")
            controller.addTab(document: Document(string: "<p>One</p>", url: html))
            controller.toggleSplit(nil)
            check(rendered("document.querySelector('p')?.textContent === 'One'"), "HTML split")
            let webpage = controller.activeDocument
            webpage.selections.setPrimary(Selection(0, webpage.length))
            webpage.insertPastedText("<style>h2 {font-size:25px}</style><h2>Two</h2><script>document.body.remove()</script>")
            controller.activeEditorForPreview.afterEdit()
            check(rendered("!document.querySelector('p,script') && document.querySelector('h2')?.textContent === 'Two' && getComputedStyle(document.querySelector('h2')).fontSize === '25px'"), "live HTML sanitization and CSS")
            guard let htmlIndex = controller.tabs.firstIndex(where: { $0.document === webpage }) else { return 1 }
            controller.split?.divider.move?(0)
            check(controller.activeEditorForPreview.isHidden, "collapse the HTML source")
            controller.newDocument()
            check(controller.split == nil && bar.previewButton == nil && !bar.splitActive, "leaving live preview removes the split")
            controller.selectTab(at: htmlIndex)
            check(controller.activeEditorForPreview.isHidden && controller.split?.sourceCollapsed == true &&
                  controller.split?.live?.hasFocus == true && rendered("document.querySelector('h2')?.textContent === 'Two'"),
                  "returning to a collapsed live preview restores its content and focus")
            controller.toggleSplit(nil)

            let readme = #selector(MainWindowController.openReadme(_:))
            check(app.mainMenu?.items.compactMap(\.submenu).flatMap(\.items).contains { $0.action == readme } == true,
                  "README action in Help")
            // A project's own README links resolve beside the user's file.
            let userGuide = folder.appendingPathComponent("README.md")
            let localTarget = folder.appendingPathComponent("readme_cn.md")
            let content = String(repeating: "line\n\n", count: 90) + "# 章节\n\nLocal guide\n\n" + String(repeating: "after\n\n", count: 40)
            try content.write(to: localTarget, atomically: true, encoding: .utf8)
            let local = """
            <link rel="stylesheet" href="\(base)/remote.css">

            [中文](readme_cn.md#章节) [Web](https://example.invalid/) [Title](#title)

            ![parent](../outside.png) ![remote](\(base)/outside.png)

            # Title
            """
            controller.addTab(document: Document(string: local, url: userGuide))
            click()
            check(rendered("""
                document.querySelectorAll('a[href]').length === 3 && document.images.length === 2 &&
                Array.from(document.images).every(i => i.naturalWidth === 1) &&
                getComputedStyle(document.querySelector('p')).letterSpacing === '3px'
                """), "Markdown loads remote CSS and both parent and remote images")
            check(followLink("a[href=\"#title\"]") { rendered("location.hash === '#title'") }, "same-page anchor")
            check(followLink("a[href^=\"https:\"]") { opened?.absoluteString == "https://example.invalid/" },
                  "Markdown hands links to the browser")
            guard followLink("a[href^=\"readme_cn.md\"]", until: { controller.activeDocument.url == localTarget }) else {
                print("preview FAIL follow local Markdown")
                return 1
            }
            check(rendered("document.querySelector('h1')?.textContent === '章节' && window.scrollY > 0"),
                  "linked file opens in preview at its Unicode fragment")
            controller.closeTab()
            controller.closeTab()

            // Simulate a previous installation, without touching a real user's files.
            var legacy: URL?
            let custom = "# Local guide\n"
            if let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] {
                let url = EditorSettings.supportDirectory.appendingPathComponent("README.md")
                let temp = manager.temporaryDirectory.resolvingSymlinksInPath().pathComponents
                let profile = AppPaths.current.home.resolvingSymlinksInPath()
                guard profile.path == URL(fileURLWithPath: home).resolvingSymlinksInPath().path,
                      profile.pathComponents.starts(with: temp), !manager.fileExists(atPath: url.path) else {
                    print("preview FAIL README test requires a fresh temporary home")
                    return 1
                }
                try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data(custom.utf8).write(to: url, options: .withoutOverwriting)
                legacy = url
            }
            defer { if let legacy { try? manager.removeItem(at: legacy) } }
            guard let url = HelpPage.readme.url, let chinese = HelpPage.chinese.url else { return 1 }
            func charts(_ suffix: String) -> String {
                """
                (() => {
                  const images = Array.from(document.images)
                  const names = ['search_memory', 'launch_time', 'editing_latency', 'resident_memory']
                  return images.length === names.length && names.every(name =>
                    images.some(img => img.complete && img.naturalWidth > 0 && img.naturalHeight > 0 &&
                      img.src.includes(name + '\(suffix).svg')))
                })()
                """
            }
            let originalGuide = try String(contentsOf: url, encoding: .utf8)
            let project = controller.projectRoot
            app.sendAction(readme, to: controller, from: nil)
            let count = controller.tabs.count
            check(controller.activeDocument.url == url && controller.preview != nil &&
                  rendered("""
                    document.querySelector('h1')?.textContent === 'LightningText' &&
                    document.querySelector('a')?.getAttribute('href') === 'readme_cn.md' &&
                    document.querySelector('a')?.textContent === '简体中文' &&
                    !!document.querySelector('table') && document.images.length === 0 &&
                    !!document.querySelector('a[href^="https:"]')
                    """), "Help shows tables and the language link without bundled screenshots")
            let originalPreview = controller.preview
            app.sendAction(readme, to: controller, from: nil)
            check(controller.tabs.count == count && controller.preview === originalPreview, "reuse English preview")

            func follow(_ page: HelpPage) -> Bool {
                followLink("a[href=\"\(page.rawValue)\"]") { controller.activeDocument.url == page.url && controller.preview != nil }
            }
            guard follow(.chinese) else { print("preview FAIL follow Chinese README"); return 1 }
            check(controller.activeDocument.url == chinese && controller.tabs.count == count + 1 &&
                  rendered("document.querySelector('h1')?.textContent === 'LightningText 闪电文本' && document.querySelector('a')?.textContent === 'English' && document.images.length === 0 && !!document.querySelector('table')"),
                  "Chinese preview renders offline")
            check(follow(.comparison) && rendered("""
                document.querySelector('h1')?.textContent.includes('Sublime Text') &&
                \(charts("")) && document.querySelectorAll('table').length >= 3
                """), "Chinese comparison shows all four offline charts and benchmark tables")
            controller.closeTab()
            app.sendAction(readme, to: controller, from: nil)
            _ = follow(.chinese)
            check(follow(.readme) && controller.tabs.count == count + 1 &&
                  rendered("document.querySelector('h1')?.textContent === 'LightningText'"), "return link reuses English tab")
            check(follow(.chinese) && controller.tabs.count == count + 1, "reuse Chinese tab")
            check(follow(.protocolGuide) && rendered("document.querySelector('h1')?.textContent === 'LightningText 插件协议'"),
                  "README opens the bundled plug-in protocol")
            check(followLink(#"a[href="README.en.md"]"#) { controller.activeDocument.url == HelpPage.protocolEnglish.url }
                  && rendered("document.querySelector('h1')?.textContent === 'LightningText Plug-in Protocol'"),
                  "switch from the legacy protocol location to English")
            check(followLink(#"a[href="README.md"]"#) { controller.activeDocument.url == HelpPage.protocolGuide.url },
                  "English protocol returns to the bundled Chinese guide")
            controller.closeTab()
            controller.closeTab()
            app.sendAction(readme, to: controller, from: nil)
            check(follow(.protocolEnglish) && rendered("document.querySelector('h1')?.textContent === 'LightningText Plug-in Protocol'"),
                  "README opens the English plug-in protocol offline")
            controller.closeTab()
            app.sendAction(readme, to: controller, from: nil)
            check(follow(.guide) && rendered("document.querySelector('h1')?.textContent === 'LightningText User Guide' && document.images.length === 0"),
                  "README opens the detailed guide offline")
            controller.closeTab()
            app.sendAction(readme, to: controller, from: nil)
            check(follow(.comparisonEnglish) && rendered("""
                document.querySelector('h1')?.textContent.includes('Sublime Text') &&
                \(charts("_en")) && document.querySelectorAll('table').length >= 3
                """), "English comparison shows all four offline charts and benchmark tables")
            controller.closeTab()
            app.sendAction(readme, to: controller, from: nil)
            controller.escapePressed()
            controller.toggleHex(nil)
            check(controller.activeHex != nil, "README in hex mode")
            app.sendAction(readme, to: controller, from: nil)
            check(controller.activeHex == nil && controller.tabs.count == count + 1 &&
                  rendered("document.querySelector('h1')?.textContent === 'LightningText'"), "Help returns a hex tab to preview")
            controller.escapePressed()
            let guide = controller.activeDocument
            guide.selections.setPrimary(.caret(0))
            guide.insertPastedText("# Draft\n\n")
            controller.activeEditorForPreview.afterEdit()
            controller.selectTab(at: htmlIndex)
            app.sendAction(readme, to: controller, from: nil)
            check(controller.activeDocument === guide && guide.isDirty && controller.tabs.count == count + 1 &&
                  rendered("document.querySelector('h1')?.textContent === 'Draft'") && controller.projectRoot == project &&
                  (try? String(contentsOf: url, encoding: .utf8)) == originalGuide,
                  "Help preserves open edits and the current project without changing the bundle")
            if let legacy {
                check((try? String(contentsOf: legacy, encoding: .utf8)) == custom, "legacy README is untouched")
            }

            // Use real files and a separate window, including a draft with no file URL.
            let session = root.appendingPathComponent("preview-session.json")
            let note = folder.appendingPathComponent("view.md")
            let site = folder.appendingPathComponent("view.html")
            let plain = folder.appendingPathComponent("view.txt")
            try "# Note".write(to: note, atomically: true, encoding: .utf8)
            try "<h1>Site</h1>".write(to: site, atomically: true, encoding: .utf8)
            try "plain".write(to: plain, atomically: true, encoding: .utf8)
            let win = MainWindowController(pasteboard: board)
            win.showWindow(nil)
            defer { win.window?.orderOut(nil) }
            win.open(urls: [note, site, plain])
            guard win.tabs.count == 3 else { return 1 }
            win.selectTab(at: 0)
            weak var hiddenView: NSView?
            autoreleasepool {
                win.tabBarDidTogglePreview()
                hiddenView = win.preview?.view
                check(rendered("document.querySelector('h1')?.textContent === 'Note'", in: win), "first tab previews Markdown")
                win.showGotoAnything(nil)
                win.overlayDidCancel()
                check(win.preview?.view === hiddenView && win.preview?.hasFocus == true, "quick open keeps preview")
                win.selectTab(at: 1)
            }
            check(win.preview == nil && win.isTextEditor, "HTML starts in edit mode")
            spin(0.2)
            check(hiddenView == nil, "release inactive preview after tab switch")
            win.tabBarDidTogglePreview()
            win.selectTab(at: 2)
            check(win.preview == nil && win.split == nil && win.tabBarForPreview.previewButton == nil, "plain text has no preview state")
            win.selectTab(at: 0)
            check(win.preview?.hasFocus == true && win.activeEditorForPreview.isHidden &&
                  rendered("document.querySelector('h1')?.textContent === 'Note'", in: win), "return to Markdown in preview")
            win.escapePressed()
            win.selectTab(at: 1)
            check(rendered("document.querySelector('h1')?.textContent === 'Site'", in: win), "HTML choice independent of Markdown")
            win.selectTab(at: 0)
            check(win.preview == nil && win.isTextEditor, "Escape sticks on return")
            win.toggleSplit(nil)
            win.split?.divider.move?(0.32)
            win.split?.divider.move?(0)
            win.newDocument()
            win.activeDocument.syntax = SyntaxRegistry.syntax(named: "Markdown")
            win.activeDocument.insertPastedText("# Draft")
            win.activeEditorForPreview.afterEdit()
            win.tabBarDidTogglePreview()
            try win.saveSession(to: session)
            let state = try EditorSession.read(from: session)
            check(state.entries.map(\.previewMode) == [.live(ratio: 0.32, collapsed: true), .full, nil, .full],
                  "per-tab preview choices saved with the document entries")
            let restored = MainWindowController(pasteboard: board)
            restored.showWindow(nil)
            defer { restored.window?.orderOut(nil) }
            try restored.restoreSession(from: session)
            check(restored.preview?.hasFocus == true && restored.activeDocument.isDirty &&
                  rendered("document.querySelector('h1')?.textContent === 'Draft'", in: restored), "restore active unsaved Markdown preview")
            restored.selectTab(at: 0)
            check(restored.split?.sourceCollapsed == true && restored.split?.live?.hasFocus == true &&
                  rendered("document.querySelector('h1')?.textContent === 'Note'", in: restored), "restore collapsed live preview")
            restored.showFind(nil)
            restored.hideFindPanel()
            check(restored.tabs[0].previewMode == .live(ratio: 0.32, collapsed: false), "reveal source at its previous ratio")
            restored.selectTab(at: 1)
            check(restored.preview?.hasFocus == true && restored.tabBarForPreview.previewButton?.toolTip == L("Back to Editor") &&
                  rendered("document.querySelector('h1')?.textContent === 'Site'", in: restored), "restore inactive HTML preview")
            restored.tabBarDidTogglePreview()
            restored.selectTab(at: 2)
            try restored.saveSession(to: session)
            let saved = try EditorSession.read(from: session)
            check(saved.entries[1].previewMode == nil && saved.entries[2].previewMode == nil, "exiting preview clears the saved mode")
            try win.installSession(saved, switching: true)
            check(win.preview == nil && win.split == nil && win.tabBarForPreview.previewButton == nil, "restart on plain text stays native")
            win.selectTab(at: 0)
            check(win.split?.live != nil && win.split?.sourceCollapsed == false && win.isTextEditor, "restore expanded live preview")
            win.toggleSplit(nil)
            win.selectTab(at: 1)
            win.selectTab(at: 0)
            check(win.split == nil && win.preview == nil, "merging a live split clears only that tab's choice")
            let large = folder.appendingPathComponent("background.html")
            try ("<h1>Large</h1><!--" + String(repeating: "x", count: 1_048_576) + "-->").write(
                to: large, atomically: true, encoding: .utf8)
            func finishOpening(_ host: MainWindowController) {
                let deadline = Date().addingTimeInterval(5)
                while host.isOpeningFiles && Date() < deadline { spin(0.025) }
            }
            let previous = SettingsStore.shared.settings.previewTypes
            defer { SettingsStore.shared.mutate { $0.previewTypes = previous } }
            SettingsStore.shared.mutate { $0.previewTypes = [.html] }
            win.open(urls: [site])
            check(win.isTextEditor && win.preview == nil, "existing source tabs ignore the new default")
            win.selectTab(at: 0)
            win.tabBarDidTogglePreview()
            win.open(urls: [large])
            finishOpening(win)
            guard win.activeDocument.url == large else { print("preview FAIL large file open"); return 1 }
            check(win.preview != nil, "new background-loaded HTML opens in preview")
            try win.saveSession(to: session)
            try restored.installSession(EditorSession.read(from: session), switching: true)
            check(restored.isOpeningFiles && restored.preview == nil, "no preview for the temporary fallback tab")
            finishOpening(restored)
            check(restored.activeDocument.url == large && restored.preview?.hasFocus == true &&
                  rendered("document.querySelector('h1')?.textContent === 'Large'", in: restored),
                  "restore an asynchronously opened preview and focus its web view")
            restored.selectTab(at: 1)
            check(restored.isTextEditor && restored.preview == nil, "saved source mode overrides preview default")

            let svg = folder.appendingPathComponent("shape.SVG")
            let drawing = #"<svg xmlns="http://www.w3.org/2000/svg" width="64" height="32"><rect width="64" height="32"/></svg>"#
            try drawing.write(to: svg, atomically: true, encoding: .utf8)
            let fresh = MainWindowController(pasteboard: board)
            fresh.showWindow(nil)
            defer { fresh.window?.orderOut(nil) }
            let mixed = MainWindowController(pasteboard: board)
            mixed.open(urls: [site, note, svg])
            check(mixed.tabs.map(\.previewMode) == [.full, nil, nil], "HTML only leaves Markdown and SVG in source mode")
            SettingsStore.shared.mutate { $0.previewTypes = [.markdown, .svg] }
            let other = MainWindowController(pasteboard: board)
            other.open(urls: [note, svg, site])
            check(other.tabs.map(\.previewMode) == [.full, .full, nil], "Markdown and SVG independently enabled")
            SettingsStore.shared.mutate { $0.previewTypes = Set(PreviewType.allCases) }
            fresh.open(urls: [site, plain, note])
            check(fresh.tabs.map(\.previewMode) == [.full, nil, .full] &&
                  rendered("document.querySelector('h1')?.textContent === 'Note'", in: fresh),
                  "batch open selects preview only for supported documents")
            fresh.tabBarDidTogglePreview()
            fresh.selectTab(at: 0)
            check(rendered("document.querySelector('h1')?.textContent === 'Site'", in: fresh), "HTML defaults to preview")
            fresh.selectTab(at: 2)
            check(fresh.isTextEditor && fresh.preview == nil, "manual return to source sticks")
            fresh.open(urls: [svg], asHex: true)
            check(fresh.activeHex != nil && fresh.preview == nil, "explicit hex open takes precedence")
            fresh.closeTab()
            fresh.open(urls: [svg])
            check(rendered("document.images[0]?.naturalWidth === 64 && !document.querySelector('svg')", in: fresh),
                  "SVG opens as an isolated image")
            fresh.toggleSplit(nil)
            let vector = fresh.activeDocument
            vector.selections.setPrimary(Selection(0, vector.length))
            vector.insertPastedText(drawing.replacingOccurrences(of: "64", with: "80"))
            fresh.activeEditorForPreview.afterEdit()
            check(rendered("document.images[0]?.naturalWidth === 80", in: fresh) &&
                  (try? String(contentsOf: svg, encoding: .utf8)) == drawing, "live SVG renders unsaved edits")
        } catch { print("preview FAIL \(error)"); return 1 }
        print("preview \(checks) checks, \(failures) failures")
        return failures == 0 ? 0 : 1
    }
}
