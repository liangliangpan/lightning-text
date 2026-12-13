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
        func rendered(_ condition: String) -> Bool {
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
        do {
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
            let page = """
            <html><head><link rel="stylesheet" href="local.css"><style>p {font-size: 19px}</style>
            <meta http-equiv="refresh" content="0; url=https://example.invalid">
            </head><body><p onclick="alert(1)">测试</p><script>document.body.remove()</script>
            <iframe src="about:blank"></iframe><img src="link.png"><img src="https://example.invalid/image.png">
            <img src="../outside.png"><img src="file:///etc/hosts"></body></html>
            """
            try page.write(to: html, atomically: true, encoding: .utf8)
            controller.open(urls: [html])
            check(controller.preview == nil && bar.previewButton != nil, "switching tabs releases preview")
            controller.activeDocument.insertPastedText("<!-- unsaved -->")
            controller.activeEditorForPreview.afterEdit()
            click()
            check(rendered("document.querySelector('p')?.textContent === '测试' && getComputedStyle(document.querySelector('p')).color === 'rgb(11, 22, 33)' && getComputedStyle(document.querySelector('p')).fontSize === '19px'"), "HTML with local and embedded CSS")
            check(rendered("!document.querySelector('script,iframe,[onclick],meta[http-equiv=refresh i],img[src^=https],img[src^=file]') && document.images.length === 4 && Array.from(document.images).every(i => i.complete && !i.naturalWidth)"), "block scripts, network, traversal and symlinks")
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
                  bar.newTabButton.frame.maxX == bar.diagramButton?.frame.minX &&
                  bar.creationButtons.allSatisfy { !$0.isHidden && $0.frame.maxX <= bar.windowDragView.frame.minX } &&
                  bar.windowDragView.frame.width >= 60 &&
                  button.frame.minX >= bar.windowDragView.frame.maxX && button.frame.maxX <= bar.splitButton.frame.minX &&
                  bar.splitButton.frame.maxX <= bar.bounds.width, "overflow controls, drag area, eye, split and diagram do not overlap")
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
                    func drag(to x: CGFloat) {
                        let down = event(.leftMouseDown, x: divider.frame.minX + 3)
                        check(window.contentView?.hitTest(down.locationInWindow) === divider, "divider remains reachable")
                        divider.mouseDown(with: down)
                        divider.mouseDragged(with: event(.leftMouseDragged, x: x + 3))
                        divider.mouseUp(with: event(.leftMouseUp, x: x + 3))
                    }
                    func collapsed() -> Bool {
                        sourceEditor.isHidden && divider.frame.minX == 0 && divider.frame.width == 7 &&
                            live.view.frame.minX == 7 && live.view.frame.maxX == area.bounds.maxX &&
                            controller.split?.live === live
                    }
                    drag(to: 61)
                    check(!sourceEditor.isHidden && sourceEditor.frame.width == 61, "drag up to the snap threshold")
                    drag(to: 60)
                    check(collapsed() && live.hasFocus, "snap to preview and focus it at 60 points")
                    controller.toggleSidebar()
                    window.setContentSize(NSSize(width: 700, height: 500))
                    controller.layoutChrome()
                    check(collapsed(), "resize and sidebar preserve the collapsed source")
                    window.makeFirstResponder(nil)
                    controller.undo(nil)
                    check(current.string(in: 0..<current.length) == "# 中文" && !controller.isTextEditor,
                          "hidden source stays read-only even if preview loses focus")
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
            check(!controller.activeEditorForPreview.isHidden && controller.window?.firstResponder === controller.activeEditorForPreview,
                  "returning to a formerly collapsed tab shows its editor")

            let readme = #selector(MainWindowController.openReadme(_:))
            check(app.mainMenu?.items.compactMap(\.submenu).flatMap(\.items).contains { $0.action == readme } == true,
                  "README action in Help")
            // Only generate the support file in the regression runner's isolated home.
            if let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] {
                let url = EditorSettings.supportDirectory.appendingPathComponent("README.md")
                let temp = manager.temporaryDirectory.resolvingSymlinksInPath().pathComponents
                let profile = AppPaths.current.home.resolvingSymlinksInPath()
                guard profile.path == URL(fileURLWithPath: home).resolvingSymlinksInPath().path,
                      profile.pathComponents.starts(with: temp), !manager.fileExists(atPath: url.path) else {
                    print("preview FAIL README test requires a fresh temporary home")
                    return 1
                }
                defer { try? manager.removeItem(at: url) }
                let project = controller.projectRoot
                app.sendAction(readme, to: controller, from: nil)
                let count = controller.tabs.count
                check(controller.activeDocument.url == url && controller.preview != nil &&
                      rendered("document.querySelector('h1')?.textContent === 'LightningText' && !!document.querySelector('table')"),
                      "Help opens the rendered README")
                let originalPreview = controller.preview
                app.sendAction(readme, to: controller, from: nil)
                check(controller.tabs.count == count &&
                      originalPreview != nil && controller.preview === originalPreview,
                      "repeated Help action keeps the README in preview")
                controller.closeTab()
                let custom = "# Local guide\n"
                try custom.write(to: url, atomically: true, encoding: .utf8)
                app.sendAction(readme, to: controller, from: nil)
                check(rendered("document.querySelector('h1')?.textContent === 'Local guide'"),
                      "Help respects the existing README on disk")
                controller.escapePressed()
                controller.toggleHex(nil)
                check(controller.activeHex != nil, "README in hex mode")
                app.sendAction(readme, to: controller, from: nil)
                check(controller.activeHex == nil && controller.tabs.count == count &&
                      rendered("document.querySelector('h1')?.textContent === 'Local guide'"),
                      "Help returns a hex tab to preview")
                controller.escapePressed()
                let guide = controller.activeDocument
                guide.insertPastedText("# Draft\n\n")
                controller.activeEditorForPreview.afterEdit()
                controller.selectTab(at: htmlIndex)
                app.sendAction(readme, to: controller, from: nil)
                check(controller.activeDocument === guide && guide.isDirty && controller.tabs.count == count &&
                      rendered("document.querySelector('h1')?.textContent === 'Draft'") && controller.projectRoot == project &&
                      (try? String(contentsOf: url, encoding: .utf8)) == custom,
                      "Help previews the existing buffer without saving or replacing it")
            }
        } catch { print("preview FAIL \(error)"); return 1 }
        print("preview \(checks) checks, \(failures) failures")
        return failures == 0 ? 0 : 1
    }
}
