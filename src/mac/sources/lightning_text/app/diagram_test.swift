import AppKit

extension TabBarView {
    var diagramButton: NSButton? {
        creationButtons.first { $0.identifier?.rawValue == PluginLibrary.drawIOID }
    }
}

enum DiagramTest {
    static func run() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.mainMenu = MainMenu.build(appName: "LightningText")
        SyntaxRegistry.register(DefaultSyntaxes.all)
        let board = NSPasteboard.withUniqueName()
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let library = PluginLibrary(directory: root.appendingPathComponent("plugins"))
        PluginLibrary.shared = library
        let controller = MainWindowController(pasteboard: board)
        controller.showWindow(nil)
        let bar = controller.tabBarForPreview
        defer { board.releaseGlobally(); try? manager.removeItem(at: root) }
        var failures = 0, checks = 0
        func check(_ ok: Bool, _ message: String) {
            checks += 1
            if !ok { print("diagram FAIL \(message)"); failures += 1 }
        }
        func spin(_ seconds: Double) {
            RunLoop.main.run(until: Date().addingTimeInterval(seconds))
        }
        func wait(_ condition: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(6)
            while !condition() && Date() < deadline { spin(0.02) }
            return condition()
        }
        func evaluate(_ script: String) -> String {
            var result: String?
            let block: @convention(block) (AnyObject?, NSError?) -> Void = { value, error in
                result = (value as? String) ?? error?.localizedDescription ?? "nil"
            }
            guard let web = controller.activeWebEditor?.webView else { return "no view" }
            _ = web.perform(NSSelectorFromString("evaluateJavaScript:completionHandler:"), with: script, with: block)
            _ = wait { result != nil }
            return result ?? "timeout"
        }
        func loaded() -> Bool {
            if wait({ controller.activeWebEditor?.ready == true }) { return true }
            print("diagram FAIL loading", evaluate("document.body.innerText+' / '+document.querySelector('iframe')?.contentWindow.document.body.innerText.slice(0,120)"))
            return false
        }
        let dialog = "frame.contentWindow.document.querySelector('[role=dialog][aria-modal=true]')"
        func showPresentation() {
            bar.previewButton?.performClick(nil)
            check(wait {
                controller.activeWebEditor?.presenting == true &&
                bar.previewButton?.toolTip == L("Back to Editor") &&
                evaluate("String(!!\(dialog)?.querySelector('svg'))") == "true"
            }, "show presentation in the existing canvas")
        }
        func checkDismissed() {
            check(wait {
                controller.activeWebEditor?.presenting == false &&
                bar.previewButton?.toolTip == L("Show Preview") &&
                evaluate("String(!\(dialog))") == "true"
            }, "return to the editor and reset the eye button")
        }
        func stage(_ name: String) {
            if CommandLine.arguments.contains("--profile-diagram") {
                print("diagram \(name)")
                fflush(stdout)
                spin(8)
            }
        }
        func closeAnswering(_ answer: NSApplication.ModalResponse) {
            var asked = false
            let timer = Timer(timeInterval: 0.05, repeats: true) { _ in
                guard NSApp.modalWindow != nil else { return }
                asked = true
                NSApp.stopModal(withCode: answer)
            }
            RunLoop.main.add(timer, forMode: .modalPanel)
            controller.closeTab()
            timer.invalidate()
            check(asked, "unsaved diagram close prompt")
        }
        do {
            try manager.createDirectory(at: root, withIntermediateDirectories: true)
            let file = root.appendingPathComponent("流程图.drawio")
            let text = controller.activeDocument
            let id = PluginLibrary.drawIOID
            guard let plugin = library.enabled(id) else { print("diagram FAIL no registration"); return 1 }
            check(plugin.isDrawIO && plugin.manifest.apiVersion == 2 && !plugin.manifest.needsApproval &&
                  library.match(file)?.id == id, "default offline registration")
            var forged = plugin.manifest
            forged.id = "org.example.forged"
            check((try? forged.validate()) == nil, "ZIP cannot claim reserved diagram formats")
            let name = "审批 <A> & B"
            check(!plugin.pinned && bar.diagramButton == nil, "diagram enabled without icon")
            try library.update(id) { $0.pinned = true; $0.values = ["pageName": .text(name)] }
            check(NSClassFromString("LTDiagramEditor") == nil, "plain text does not load diagram plug-in")
            guard let button = bar.diagramButton else { print("diagram FAIL no plug-in button"); return 1 }
            let hub = bar.creationButtons.first { $0.identifier?.rawValue == PluginLibrary.aiID }
            check(hub?.frame.minX == bar.newTabButton.frame.maxX && button.frame.minX == hub?.frame.maxX &&
                  button.frame.maxX <= bar.windowDragView.frame.minX && button.image != nil,
                  "pinned diagram follows AI Hub")
            stage("baseline")
            let session = root.appendingPathComponent("draft.json")
            weak var oldWeb: NSView?
            let opened = try autoreleasepool { () throws -> Bool in
                let start = Date()
                autoreleasepool { button.performClick(nil) }
                guard loaded(), let blank = controller.activeDocument.webDocument else { return false }
                print("diagram ready \(Int(Date().timeIntervalSince(start) * 1000)) ms")
                stage("active")
                stage("settled")
                let blankDocument = controller.activeDocument
                guard let tab = controller.tabs.last, let editor = tab.webEditor else { return false }
                check(controller.tabs.count == 2 && !blankDocument.isDirty && bar.previewButton != nil, "new clean diagram")
                check(evaluate("frame.contentWindow.document.querySelector('.geDiagramContainer') ? 'yes' : 'no'") == "yes", "live canvas")
                check(blank.plugin.id == id && blank.content.contains("审批") && blank.content.contains("&amp;"),
                      "configured page title and XML escaping")
                check(evaluate("typeof LT.register + '/' + typeof frame.contentWindow.LT") == "function/undefined",
                      "SDK injected only in the top frame")
                check(evaluate("frame.contentWindow.location.protocol") == "slplugin:", "bundled origin")
                check(evaluate("frame.contentWindow.urlParams.lang") == "en", "English")
                check(evaluate("String(frame.contentWindow.urlParams.offline)") == "1", "offline mode")
                check(evaluate("String([...frame.contentWindow.document.images].some(i => i.src.endsWith('github-logo-white.svg') && i.naturalWidth > 0))") == "true",
                      "dark icon loaded locally")
                controller.toggleHex(nil)
                controller.showIncrementalFind(nil)
                check(controller.activeHex == nil && controller.findPanel?.isHidden != false, "no hidden text operations")
                _ = evaluate("""
                window.exportsSeen = 0
                frame.contentWindow.addEventListener('message', event => {
                  if (typeof event.data === 'string' && /"action":"export"|"actionName":"save"/.test(event.data)) exportsSeen++
                })
                """)
                let original = editor.webView
                let defaults = SettingsStore.shared.settings
                let appearance = """
                    (() => {
                      const w = frame.contentWindow
                      return [w.mxResources.get('save'), w.Editor.isDarkMode(),
                        w.document.body.classList.contains('geDarkMode'),
                        w.document.body.innerText.includes(w.mxResources.get('general'))].join('/')
                    })()
                    """
                SettingsStore.shared.mutate { $0.language = "zh-Hans"; $0.colorScheme = "Light" }
                check(wait { evaluate(appearance) == "保存/false/false/true" },
                      "localized live panels and light canvas: " + evaluate(appearance))
                check(!blank.isDirty && editor.webView === original, "switching appearance keeps clean canvas")
                SettingsStore.shared.mutate { $0 = defaults }
                check(wait { evaluate(appearance) == "Save/true/true/true" },
                      "restore dark English editor: " + evaluate(appearance))
                showPresentation()
                check(controller.preview == nil && controller.split == nil, "presentation needs no additional pane")
                SettingsStore.shared.mutate { $0.language = "zh-Hans"; $0.colorScheme = "Light" }
                check(wait { editor.presenting && evaluate("""
                    String(\(dialog)?.getAttribute('aria-label')==='演示模式' &&
                      !!\(dialog)?.querySelector('button[title="关闭 (Escape)"]') &&
                      !frame.contentWindow.Editor.isDarkMode())
                    """) == "true" }, "update presentation in place")
                bar.previewButton?.performClick(nil)
                checkDismissed()
                SettingsStore.shared.mutate { $0 = defaults }
                check(wait { evaluate(appearance) == "Save/true/true/true" }, "restore after presentation")
                check(!blank.isDirty && editor.webView === original, "preview keeps the clean editor alive")
                editor.invoke("insertRectangle")
                check(wait { blank.pending && blank.isDirty }, "mark modified before coalesced snapshot")
                check(wait { blank.isDirty && blank.content.contains("vertex=\"1\"") }, "insert rectangle on canvas")
                check(evaluate("String(exportsSeen)") == "0", "checkpoint reuses draw.io autosave XML")
                let rectangle = blank.content
                SettingsStore.shared.mutate { $0.language = "zh-Hans" }
                check(wait { evaluate(appearance) == "保存/true/true/true" }, "language only")
                check(blank.content == rectangle && blank.isDirty, "keep unsaved edits through language change")
                SettingsStore.shared.mutate { $0 = defaults }
                check(wait { evaluate(appearance) == "Save/true/true/true" }, "restore before undo")
                controller.undo(nil)
                check(wait { !blank.isDirty }, "undo restores clean diagram")
                controller.redo(nil)
                check(wait { blank.isDirty && blank.content == rectangle }, "redo restores vertex")
                controller.selectTab(at: 0)
                SettingsStore.shared.mutate { $0.language = "zh-Hans"; $0.colorScheme = "Light" }
                controller.selectTab(at: 1)
                check(wait { evaluate(appearance) == "保存/false/false/true" }, "retained canvas catches up on return")
                check(editor.webView === original && blank.content == rectangle, "retained unsaved diagram")
                SettingsStore.shared.mutate { $0 = defaults }
                check(wait { evaluate(appearance) == "Save/true/true/true" }, "restore after tab switch")
                try controller.saveSession(to: session)
                let drafts = try EditorSession.read(from: session)
                check(drafts.entries.last?.draft?.pluginID == id && drafts.entries.last?.draft?.diagram == nil,
                      "new drafts use the plugin format")
                let draft = try drafts.entries.last?.restore()
                check(draft?.webDocument?.content == rectangle && draft?.isDirty == true && draft?.url == nil, "untitled draft recovery")
                try blankDocument.save(to: file)
                check(!blankDocument.isDirty && blankDocument.tabTitle == file.lastPathComponent, "save to .drawio")
                editor.invoke("insertEllipse")
                check(wait { blank.isDirty && blank.content.contains("ellipse") }, "insert ellipse")
                let save = #selector(MainWindowController.saveDocument(_:))
                let fileMenu = app.mainMenu?.items.compactMap(\.submenu).first { $0.title == "File" }
                fileMenu?.items.first { $0.action == save }?.target = controller
                if let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: controller.window!.windowNumber,
                    context: nil, characters: "s", charactersIgnoringModifiers: "s", isARepeat: false, keyCode: 1) {
                    check(app.mainMenu?.performKeyEquivalent(with: key) == true, "Command-S")
                }
                let saved = try String(contentsOf: file, encoding: .utf8)
                check(!blank.isDirty && saved == blank.content && saved.hasPrefix("<mxfile"), "save native document")
                func editLabel(_ value: String) {
                    editor.invoke("edit")
                    spin(0.15)
                    let edit = evaluate("""
                    (() => {
                        const field = frame.contentWindow.document.activeElement;
                        if (!field.isContentEditable) return field.outerHTML.slice(0,100);
                        field.textContent = '\(value)';
                        field.dispatchEvent(new InputEvent('input', {bubbles:true}));
                        return 'edited';
                    })()
                    """)
                    check(edit == "edited", "inline label editor " + edit)
                }
                editLabel("外部修改前")
                SettingsStore.shared.mutate { $0.colorScheme = "Light"; $0.language = "zh-Hans" }
                check(wait { evaluate(appearance) == "保存/false/false/true" }, "switch with a pending label")
                check(evaluate("frame.contentWindow.document.activeElement.textContent") == "外部修改前",
                      "live label stays editable")
                SettingsStore.shared.mutate { $0 = defaults }
                check(wait { evaluate(appearance) == "Save/true/true/true" }, "restore with a pending label")
                try editor.flush(reason: "checkpoint")
                check(blank.isDirty && blank.content.contains("外部修改前"),
                      "pre-reload check commits an unreported inline label")
                editLabel("审核完成")
                showPresentation()
                check(evaluate("String(\(dialog)?.textContent.includes('审核完成'))") == "true", "preview uncommitted label")
                controller.undo(nil)
                controller.selectTab(at: 0)
                check(bar.previewButton == nil, "presentation does not leak to a text tab")
                controller.selectTab(at: 1)
                check(editor.presenting && bar.previewButton?.toolTip == L("Back to Editor"), "return to live presentation")
                if let window = controller.window,
                   let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                       windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                       isARepeat: false, keyCode: 53) {
                    app.sendEvent(escape)
                }
                checkDismissed()
                check(blank.isDirty && blank.content.contains("审核完成") && (try? String(contentsOf: file, encoding: .utf8)) == saved,
                      "preview is read-only and does not save the label")
                controller.undo(nil)
                check(wait { blank.content.contains("外部修改前") && !blank.content.contains("审核完成") }, "undo after preview")
                controller.redo(nil)
                check(wait { blank.content.contains("审核完成") }, "redo after preview")
                editLabel("审核通过")
                controller.saveDocument(nil)
                check((try? String(contentsOf: file, encoding: .utf8))?.contains("审核通过") == true,
                      "save commits a Chinese label before the input loses focus")
                editor.invoke("selectAll")
                editor.invoke("duplicate")
                check(wait { blank.isDirty }, "duplicate shapes")
                // Never block unattended regressions on a failed embedded save.
                let unexpectedAlert = Timer(timeInterval: 0.05, repeats: true) { _ in
                    guard NSApp.modalWindow != nil else { return }
                    check(false, "unexpected alert while saving the canvas")
                    NSApp.stopModal(withCode: .cancel)
                }
                RunLoop.main.add(unexpectedAlert, forMode: .modalPanel)
                for step in 0..<3 {
                    if step != 0 {
                        editor.invoke("insertRectangle")
                        check(wait { blank.isDirty }, "edit before another embedded save")
                    }
                    editor.invoke("save")
                    let clean = wait { !blank.isDirty }
                    check(clean && (try? String(contentsOf: file, encoding: .utf8)) == blank.content, "embedded Save updates disk")
                    if !clean { unexpectedAlert.invalidate(); return false }
                }
                unexpectedAlert.invalidate()
                let canvas = editor.webView
                controller.selectTab(at: 0)
                controller.selectTab(at: 1)
                try editor.flush()
                check(editor.ready && editor.webView === canvas && controller.activeDocument === blankDocument,
                      "rapid switch keeps the live canvas")
                let fullMinute = CommandLine.arguments.contains("--wait-for-diagram-release")
                check(SettingsStore.shared.settings.diagramKeepAliveSeconds == 60, "one minute default")
                if !fullMinute && !CommandLine.arguments.contains("--profile-diagram") {
                    SettingsStore.shared.mutate { $0.diagramKeepAliveSeconds = 1 }
                }
                let hidden = Date()
                controller.selectTab(at: 0)
                check(controller.activeDocument === text && editor.window == nil, "text focus")
                stage("hidden")
                stage("hidden-idle")
                if fullMinute { spin(max(0, 58 - Date().timeIntervalSince(hidden))) }
                else { spin(0.2) }
                oldWeb = editor.webView
                check(editor.ready && oldWeb === canvas, "keep the same canvas before the deadline")
                if CommandLine.arguments.contains("--profile-diagram") && !fullMinute { editor.releaseIfHidden() }
                check(wait { editor.webView == nil }, "release the hidden canvas on timeout")
                let elapsed = Date().timeIntervalSince(hidden)
                print("diagram hidden for \(elapsed) seconds before release")
                if fullMinute { check((59.9...64).contains(elapsed), "actual one-minute timeout") }
                return true
            }
            guard opened else { return 1 }
            check(wait { oldWeb == nil }, "release hidden editor")
            controller.closeTab(index: 1)
            stage("closed")
            stage("released")
            SettingsStore.shared.mutate {
                $0.language = "zh-Hans"; $0.colorScheme = "Light"; $0.diagramKeepAliveSeconds = 1
            }
            check(bar.diagramButton?.toolTip == "流程图", "localized icon")
            controller.open(urls: [file])
            guard loaded() else { return 1 }
            check(evaluate("frame.contentWindow.urlParams.lang") == "zh", "Chinese")
            check(controller.activeDocument.webDocument?.content == (try? String(contentsOf: file, encoding: .utf8)) && !controller.activeDocument.isDirty, "reopen saved XML")
            controller.open(urls: [file])
            check(controller.tabs.count == 2, "one tab per file")
            guard let background = controller.activeWebEditor else { return 1 }
            controller.selectTab(at: 0)
            SettingsStore.shared.mutate { $0.diagramKeepAliveSeconds = 60 }
            spin(1.15)
            check(background.ready, "increasing retention cancels the earlier deadline")
            SettingsStore.shared.mutate { $0.diagramKeepAliveSeconds = 1 }
            check(background.webView == nil, "shorter retention counts time already spent hidden")
            SettingsStore.shared.mutate { $0.diagramKeepAliveSeconds = 60 }
            controller.performTabAction(.openRight, on: controller.tabs[1])
            guard loaded() else { return 1 }
            check(controller.activeWebEditor != nil && controller.split?.other?.document === text, "side by side with text")
            controller.selectTab(at: 0)
            check(controller.activeDocument === text && controller.split?.other?.webEditor != nil, "split text focus")
            controller.selectTab(at: 1)
            check(controller.activeWebEditor != nil && controller.split?.other?.document === text, "split diagram focus")
            showPresentation()
            check(controller.split?.other?.document === text && controller.split?.live == nil, "keep ordinary split intact")
            bar.previewButton?.performClick(nil)
            checkDismissed()
            controller.toggleSplit(nil)
            controller.closeTab()

            // draw.io compresses each page separately with raw DEFLATE
            // over the percent-encoded UTF-8 model, then base64.
            let model = """
            <mxGraphModel><root><mxCell id="0"/><mxCell id="1" parent="0"/>
            <mxCell id="2" value="开始" vertex="1" parent="1"><mxGeometry x="100" y="40" width="120" height="60" as="geometry"/></mxCell>
            <mxCell id="3" value="审批" vertex="1" parent="1"><mxGeometry x="100" y="180" width="120" height="60" as="geometry"/></mxCell>
            <mxCell id="4" edge="1" source="2" target="3" parent="1"><mxGeometry relative="1" as="geometry"/></mxCell>
            </root></mxGraphModel>
            """
            func compressedPage(_ xml: String) throws -> String {
                let encoded = xml.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
                return try (Data(encoded.utf8) as NSData).compressed(using: .zlib).base64EncodedString()
            }
            let page = try compressedPage(model)
            let nextPage = try compressedPage(model.replacingOccurrences(of: "开始", with: "复核"))
            let multi = """
            <mxfile compressed="true"><diagram id="a" name="申请">\(page)</diagram><diagram id="b" name="审批">\(nextPage)</diagram></mxfile>
            """
            let pages = root.appendingPathComponent("两页.DRAWIO")
            try Data(multi.utf8).write(to: pages)
            controller.open(urls: [pages])
            guard loaded(), let graph = controller.activeDocument.webDocument else { return 1 }
            check(!graph.isDirty && graph.content == multi, "loading compressed pages preserves file")
            showPresentation()
            check(evaluate("String(\(dialog)?.textContent.includes('开始'))") == "true", "preview first page")
            check(evaluate("""
            ['pages','zoomIn','zoomOut','fit'].filter(key =>
                [...\(dialog).querySelectorAll('button')].some(b => b.title === frame.contentWindow.mxResources.get(key))
            ).join()
            """) == "pages,zoomIn,zoomOut,fit", "page and zoom controls")
            _ = evaluate("""
            frame.contentWindow.document.documentElement.dispatchEvent(new frame.contentWindow.KeyboardEvent(
                'keydown', {key:'ArrowRight', keyCode:39, metaKey:true, bubbles:true}))
            """)
            check(wait { evaluate("String(\(dialog)?.textContent.includes('复核'))") == "true" }, "navigate to second page")
            _ = evaluate("[...\(dialog).querySelectorAll('button')].find(b => b.title.endsWith(' (Escape)')).click()")
            checkDismissed()
            check(!graph.isDirty && graph.content == multi, "viewing multiple pages preserves compressed XML")
            controller.saveDocument(nil)
            check((try? String(contentsOf: pages, encoding: .utf8)) == multi, "saving without edits preserves compressed pages")
            controller.activeWebEditor?.invoke("insertRectangle")
            check(wait { graph.isDirty }, "edit compressed file")
            controller.saveAllDocuments(nil)
            let expanded = try String(contentsOf: pages, encoding: .utf8)
            check(!graph.isDirty && expanded.contains("开始") && expanded.contains("审批") &&
                  expanded.contains("source=\"2\"") && expanded.contains("target=\"3\"") &&
                  expanded.components(separatedBy: "<diagram ").count == 3, "both pages, labels and connectors survive save")
            controller.closeTab()
            controller.reopenClosedTab(nil)
            guard loaded() else { return 1 }
            check(controller.activeDocument.webDocument?.content == expanded, "reopen multi-page diagram")
            controller.activeWebEditor?.invoke("insertEllipse")
            check(wait { controller.activeDocument.isDirty && controller.activeDocument.webDocument?.pending == false }, "dirty after reopen")
            let unsaved = controller.activeDocument.webDocument?.content
            showPresentation()
            SettingsStore.shared.mutate { $0.diagramKeepAliveSeconds = 0 }
            controller.selectTab(at: 0)
            check(wait { controller.tabs.last?.webEditor?.webView == nil }, "immediate release after flushing")
            SettingsStore.shared.mutate { $0.diagramKeepAliveSeconds = 60 }
            text.insertPastedText("active")
            try controller.saveSession(to: session)
            let restored = MainWindowController(pasteboard: board)
            restored.showWindow(nil)
            try restored.restoreSession(from: session)
            check(restored.activeDocument.webDocument == nil && restored.tabs.last?.webEditor?.webView == nil,
                  "session with background diagram keeps WebKit lazy")
            restored.selectTab(at: 1)
            check(wait { restored.activeWebEditor?.ready == true } && restored.activeDocument.isDirty &&
                  restored.activeDocument.webDocument?.content == controller.tabs.last?.document.webDocument?.content,
                  "restore edited file from XML")
            check(wait { restored.activeWebEditor?.presenting == true }, "restore diagram presentation from the session")
            restored.tabBarDidTogglePreview()
            check(wait { restored.activeWebEditor?.presenting == false && restored.tabs.last?.previewMode == nil },
                  "exiting presentation clears its saved mode")
            try Data("external".utf8).write(to: pages)
            do {
                try restored.activeDocument.save()
                check(false, "must detect external edit")
            } catch is DiskVersion.Change { check(true, "external change protected") }
            restored.window?.orderOut(nil)
            controller.selectTab(at: 1)
            guard loaded() else { return 1 }
            check(wait { controller.activeWebEditor?.presenting == true }, "restore presentation after hidden canvas eviction")
            controller.tabBarDidTogglePreview()
            checkDismissed()
            check(controller.activeDocument.webDocument?.content == unsaved && controller.activeDocument.isDirty,
                  "reloading after release retains the unsaved diagram")
            closeAnswering(.alertSecondButtonReturn)
            check(controller.activeDocument.isDirty && controller.activeWebEditor != nil, "cancel keeps edited diagram")
            closeAnswering(.alertThirdButtonReturn)
            check(controller.tabs.count == 1 && controller.activeDocument === text, "discard closes only the diagram")
            let compound = root.appendingPathComponent("diagram.DrawIO.XML")
            try Data(multi.utf8).write(to: compound)
            let visual = try Document.load(url: compound)
            check(visual.webDocument?.plugin.id == id, "compound extension")
            controller.open(urls: [compound])
            guard loaded() else { return 1 }
            showPresentation()
            bar.previewButton?.performClick(nil)
            checkDismissed()
            check(!controller.activeDocument.isDirty, "compound extension preview")
            controller.closeTab()
            let legacy = Document.Draft(diagram: multi, pluginID: nil, text: nil, images: nil, bytes: nil,
                                        digest: nil, targetPath: nil, encoding: String.Encoding.utf8.rawValue,
                                        bom: false, lineEnding: "\n")
            let restoredLegacy = try Document(draft: legacy, url: nil, preferred: nil)
            check(restoredLegacy.webDocument?.content == multi && restoredLegacy.isDirty,
                  "recover pre-plugin diagram")
            let migrated = try restoredLegacy.draft()!
            try library.update(id) { $0.enabled = false }
            controller.newDiagram(nil)
            let fallback = try Document.load(url: compound)
            check(controller.activeDocument === text && fallback.webDocument == nil && fallback.length > 0,
                  "disabled plug-in blocks creation and opens XML source")
            for draft in [legacy, migrated] {
                let source = try Document(draft: draft, url: nil, preferred: nil)
                check(source.webDocument == nil && source.isDirty && source.string(in: 0..<source.length) == multi,
                      "disabled plug-in keeps old and current draft content")
            }
            try library.update(id) { $0.enabledOverride = nil }
            if CommandLine.arguments.contains("--large-diagram") {
                let largeFile = root.appendingPathComponent("large.drawio")
                let payload = String(repeating: "X", count: 1024 * 1024)
                let other = model.replacingOccurrences(of: "开始", with: payload)
                let extra = (1...17).map { "<diagram id='p\($0)' name='Page-\($0)'>\(other)</diagram>" }.joined()
                let large = "<mxfile><diagram id='a' name='first'>\(model)</diagram>\(extra)</mxfile>"
                try Data(large.utf8).write(to: largeFile)
                controller.open(urls: [largeFile])
                guard loaded(), let buffer = controller.activeDocument.webDocument else { return 1 }
                check(buffer.content.utf8.count > PluginArchive.fileLimit, "open beyond ZIP document limit")
                showPresentation()
                bar.previewButton?.performClick(nil)
                checkDismissed()
                check(buffer.content == large && !buffer.isDirty, "preview preserves large document")
                controller.activeWebEditor?.invoke("insertEllipse")
                check(wait { buffer.isDirty }, "large edit")
                controller.saveDocument(nil)
                let saved = try String(contentsOf: largeFile, encoding: .utf8)
                check(!buffer.isDirty && saved.contains("ellipse") && saved.contains("Page-17") &&
                      saved.utf8.count > PluginArchive.fileLimit, "large snapshot and save preserve pages")
                controller.closeTab()
            }
            let unrelated = root.appendingPathComponent("normal.xml")
            try Data(multi.utf8).write(to: unrelated)
            let source = try Document.load(url: unrelated)
            check(source.webDocument == nil && source.length > 0, "ordinary XML remains text")
            let invalid = try Document.load(url: pages)
            check(invalid.webDocument == nil && invalid.length > 0, "invalid .drawio remains editable as source")
            let hex = try Document.load(url: file, asHex: true)
            check(hex.webDocument == nil && hex.binary != nil, "explicit hex open")
        } catch {
            print("diagram FAIL \(error)")
            return 1
        }
        print("diagram: \(checks) checks, \(failures) failures")
        return failures == 0 ? 0 : 1
    }
}
