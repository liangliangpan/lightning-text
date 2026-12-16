import AppKit

enum PluginTest {
    static func run() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.mainMenu = MainMenu.build(appName: "LightningText")
        SyntaxRegistry.register(DefaultSyntaxes.all)
        let fm = FileManager.default
        let crashSession = ProcessInfo.processInfo.environment["LT_TEST_MAP_SESSION"].map { URL(fileURLWithPath: $0) }
        let home = crashSession?.deletingLastPathComponent() ?? fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let paths = AppPaths(home: home)
        let library = PluginLibrary(directory: paths.plugins)
        PluginLibrary.shared = library
        let controller = MainWindowController(pasteboard: .withUniqueName())
        controller.showWindow(nil)
        defer { if crashSession == nil { try? fm.removeItem(at: home) } }
        let bar = controller.tabBarForPreview
        let profiling = CommandLine.arguments.contains("--profile-plugins")
        var failures = 0, checks = 0
        func check(_ ok: Bool, _ message: String) {
            checks += 1
            if !ok { print("plugin FAIL \(message)"); failures += 1 }
        }
        func spin(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        func wait(_ condition: () -> Bool) -> Bool {
            let deadline = Date().addingTimeInterval(5)
            while !condition() && Date() < deadline { spin(0.002) }
            return condition()
        }
        func stage(_ label: String) {
            if profiling { print("stage \(label)"); fflush(stdout); spin(5) }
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
        func capture(_ window: NSWindow?, _ suffix: String) {
            if let window, let path = ProcessInfo.processInfo.environment["LT_PLUGIN_PREVIEW"] {
                spin(0.25)
                Preview.snapshot(window: window, to: path, suffix: suffix)
            }
        }
        do {
            if let crashSession {
                controller.enableRecovery(at: crashSession)
                controller.newPlugin(PluginLibrary.mapID)
                guard wait({ controller.activeWebEditor?.ready == true }) else { return 1 }
                for i in 1...3 {
                    let button = i == 1 ? "child" : "add-child"
                    guard wait({ evaluate("String(document.getElementById('\(button)')?.hidden === false)") == "true" }) else { return 1 }
                    _ = evaluate("document.getElementById('\(button)').click()")
                    guard wait({ evaluate("String(!!document.getElementById('input-box'))") == "true" }) else { return 1 }
                    _ = evaluate("""
                        (() => {
                          const box = document.getElementById('input-box')
                          box.textContent = '分支\(i)'
                          box.dispatchEvent(new InputEvent('input', {bubbles:true}))
                          box.blur()
                        })()
                        """)
                    spin(0.06)
                }
                // Leave persistence to normal background recovery, with no save or quit callback.
                withExtendedLifetime(controller) { spin(15) }
                return 1
            }
            let old = home.appendingPathComponent("Library/Application Support/SublimeLite")
            let previous = old.appendingPathComponent("Recovery/session.json")
            try fm.createDirectory(at: previous.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("old".utf8).write(to: old.appendingPathComponent("session.json"))
            try Data("draft".utf8).write(to: previous)
            try Data(#"{"line_numbers":false}"#.utf8).write(to: old.appendingPathComponent("Preferences.json"))
            try paths.prepare()
            check(!SettingsStore(url: paths.preferences).settings.lineNumbers, "legacy preferences")
            check(try Data(contentsOf: paths.session) == Data("draft".utf8), "prefer current recovery")
            try fm.removeItem(at: paths.session)
            try paths.prepare()
            check(fm.fileExists(atPath: previous.path) && !fm.fileExists(atPath: paths.session.path), "one-time import")
            try fm.removeItem(at: paths.root.appendingPathComponent(".migration-v1"))
            try Data("new".utf8).write(to: paths.preferences)
            try fm.removeItem(at: previous)
            try paths.prepare()
            check(try Data(contentsOf: paths.session) == Data("old".utf8), "legacy recovery")
            check(try Data(contentsOf: paths.preferences) == Data("new".utf8), "respect current preferences")

            let upgrade = AppPaths(home: home.appendingPathComponent("upgrade"))
            let prior = upgrade.home.appendingPathComponent(".sublime-lite")
            let older = upgrade.home.appendingPathComponent("Library/Application Support/SublimeLite")
            let registry = prior.appendingPathComponent("plugins/registry.json")
            try fm.createDirectory(at: older, withIntermediateDirectories: true)
            try fm.createDirectory(at: registry.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("stale".utf8).write(to: older.appendingPathComponent("session.json"))
            try Data().write(to: prior.appendingPathComponent(".migration-v1"))
            try Data("current".utf8).write(to: prior.appendingPathComponent("session.json"))
            try Data(#"{"sublimelite_line_padding":5}"#.utf8).write(to: prior.appendingPathComponent("Preferences.json"))
            var registrations = library.plugins.filter { $0.id == PluginLibrary.mapID || $0.isDrawIO }
            for i in registrations.indices {
                registrations[i].manifest.id = registrations[i].id.replacingOccurrences(of: "org.lightningtext.", with: "org.sublimelite.")
                registrations[i].pinned = false
            }
            try JSONEncoder().encode(registrations).write(to: registry)
            try upgrade.prepare()
            let upgraded = PluginLibrary(directory: upgrade.plugins)
            check(!upgraded.indexError && upgraded.plugins.count == 6 && upgraded.enabled(PluginLibrary.superQID) == nil
                  && upgraded.enabled(PluginLibrary.aiID)?.pinned == true && upgraded.plugins.allSatisfy { $0.isBuiltIn && ($0.isAI || !$0.pinned) }
                  && upgraded.enabled(PluginLibrary.converterID) != nil
                  && upgraded.enabled(PluginLibrary.postmanID)?.networkAllowed == false,
                  "previous registry retains official plug-in choices")
            check(try String(contentsOf: upgrade.session, encoding: .utf8) == "current", "prefer previous home over oldest session")
            check(SettingsStore(url: upgrade.preferences).settings.linePadding == 5, "copy previous settings")
            try fm.removeItem(at: upgrade.session)
            try upgrade.prepare()
            check(!fm.fileExists(atPath: upgrade.session.path) && fm.fileExists(atPath: registry.path), "one-shot import leaves originals")
            try fm.removeItem(at: prior.appendingPathComponent("session.json"))
            try fm.removeItem(at: upgrade.root)
            try upgrade.prepare()
            check(!fm.fileExists(atPath: upgrade.session.path), "previous import marker protects discarded drafts")

            let action = #selector(MainWindowController.toggleLineNumbers(_:))
            guard let lineItem = app.mainMenu?.items.compactMap(\.submenu).flatMap(\.items).first(where: { $0.action == action }) else {
                print("plugin FAIL missing Show Line Numbers"); return 1
            }
            check(controller.validateMenuItem(lineItem) && lineItem.state == .on, "line number menu default")
            let editor = controller.activeEditorForPreview
            let origin = editor.textOriginX
            app.sendAction(action, to: controller, from: lineItem)
            check(controller.validateMenuItem(lineItem) && lineItem.state == .off && editor.textOriginX < origin, "hide gutter")
            let dialog = SettingsWindow()
            check((dialog.controlsForTesting["line_numbers"] as? NSButton)?.state == .off, "settings agrees with View menu")
            app.sendAction(action, to: controller, from: lineItem)
            check(controller.validateMenuItem(lineItem) && lineItem.state == .on && editor.textOriginX == origin, "restore gutter")

            let id = PluginLibrary.mapID
            guard let plugin = library.enabled(id), plugin.isBuiltIn else { print("plugin FAIL no built-in map"); return 1 }
            check(library.image(plugin) === PluginIcons.mindMap && PluginIcons.mindMap.isTemplate &&
                  library.enabled(PluginLibrary.drawIOID).flatMap(library.image) === PluginIcons.diagram &&
                  PluginIcons.diagram.isTemplate, "custom template icons for the diagram and mind map")
            check(!fm.fileExists(atPath: paths.plugins.path), "built-ins need no user directory")
            let zip = home.appendingPathComponent("map.zip")
            let pack = Process()
            pack.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            pack.currentDirectoryURL = library.folder(plugin)
            pack.arguments = ["-q", "-r", zip.path, "."]
            try pack.run()
            pack.waitUntilExit()
            let package = try PluginLibrary.Package(url: zip)
            let name = home.appendingPathComponent("笔记.mindmap")
            let broken = home.appendingPathComponent("bad.zip")
            var bytes = try Data(contentsOf: zip)
            bytes[100] ^= 1
            try bytes.write(to: broken)
            check((try? PluginLibrary.Package(url: broken)) == nil, "damaged zip rejected")
            check(!PluginManifest.validPath("../x") && !PluginManifest.validPath("/x"), "bad paths rejected")
            var tool = package.manifest
            tool.kind = "tool"
            tool.document = nil
            tool.settings = nil
            tool.defaultEnabled = nil
            tool.defaultPinned = true
            tool.apiVersion = 1
            try tool.validate()
            tool.permissions = ["filesystem"]
            check((try? tool.validate()) == nil, "unexpected permission rejected")

            let migratedRoot = home.appendingPathComponent("legacy")
            let legacy = PluginLibrary(directory: migratedRoot, bundled: nil)
            try legacy.install(package)
            try legacy.update(id) { $0.enabled = false; $0.pinned = false }
            let migrated = PluginLibrary(directory: migratedRoot)
            let migratedMap = migrated.plugins.first { $0.id == id }
            check(migratedMap?.isBuiltIn == true && migratedMap?.enabled == false && migratedMap?.pinned == false, "legacy ZIP folds into built-in and keeps choices")
            let catalog = home.appendingPathComponent("catalog")
            try fm.createDirectory(at: catalog, withIntermediateDirectories: true)
            var defaultOff = plugin.manifest
            defaultOff.defaultEnabled = false
            let catalogFile = catalog.appendingPathComponent("index.json")
            try JSONEncoder().encode([defaultOff]).write(to: catalogFile)
            let alternate = PluginLibrary(directory: home.appendingPathComponent("override"), bundled: catalog)
            check(alternate.enabled(id) == nil && alternate.plugins.count == 1, "default-disabled catalog entry")
            try alternate.update(id) { $0.enabled = true }
            check(PluginLibrary(directory: alternate.directory, bundled: catalog).enabled(id) != nil, "override default off")
            try alternate.update(id) { $0.enabledOverride = nil }
            check(PluginLibrary(directory: alternate.directory, bundled: catalog).enabled(id) == nil, "clear override")
            let options = PluginOptionsPanel(plugin: plugin)
            check(options.boxes.isEmpty && options.controls.count == 2, "offline settings without permission review")
            options.controls["zoom"]?.stringValue = "250"
            check(!options.validateFields(), "reject out-of-range zoom")
            options.resetFields()
            check(options.validateFields() && options.values.isEmpty, "restore default values")
            capture(options, "-options")
            check(PluginLibrary(directory: paths.plugins).match(name)?.id == id, "persistent registration")
            check(library.match(home.appendingPathComponent("x.MINDMAP.JSON"))?.id == id &&
                  library.match(home.appendingPathComponent("x.json")) == nil, "compound extension")
            check((try? library.install(package)) == nil, "duplicate install")
            func icon(_ key: String = id) -> PluginIconButton? {
                bar.creationButtons.compactMap { $0 as? PluginIconButton }.first { $0.identifier?.rawValue == key }
            }
            func mouse(_ type: NSEvent.EventType, _ point: NSPoint, _ delay: Double = 0) -> NSEvent {
                NSEvent.mouseEvent(with: type, location: bar.convert(point, to: nil), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime + delay, windowNumber: bar.window!.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            }
            func visibilityMenu(_ dragStrip: Bool = false) -> NSMenu? {
                let point = dragStrip ? bar.windowDragView.frame.center :
                    NSPoint(x: (bar.creationButtons.last!.frame.maxX + bar.windowDragView.frame.minX) / 2,
                            y: bar.newTabButton.frame.midY)
                let event = mouse(.rightMouseDown, point)
                let menu = (dragStrip ? bar.windowDragView as NSView : bar).menu(for: event)
                menu?.update()
                return menu
            }
            func choose(_ menu: NSMenu?, _ title: String) {
                guard let menu, let item = menu.item(withTitle: title), item.isEnabled else {
                    check(false, "missing menu action " + title)
                    return
                }
                menu.performActionForItem(at: menu.index(of: item))
            }
            let hide = T("Hide", "隐藏"), disable = T("Disable", "禁用")
            let configure = T("View Settings…", "查看配置"), manage = T("Manage Plug-ins…", "插件管理…")
            check(icon() == nil && icon(PluginLibrary.drawIOID) == nil && icon(PluginLibrary.aiID) != nil &&
                  library.enabled(id) != nil && library.enabled(PluginLibrary.drawIOID) != nil, "built-in icon defaults")
            try library.update(PluginLibrary.drawIOID) { $0.pinned = true }
            choose(visibilityMenu(), plugin.title)
            guard let mapIcon = icon(), let menu = mapIcon.menu(for: mouse(.rightMouseDown, mapIcon.frame.center)),
                  let list = visibilityMenu() else { print("plugin FAIL icon menu"); return 1 }
            check(menu.items.map(\.title) == [hide, disable, configure] && menu.items.allSatisfy { $0.image != nil },
                  "icon actions include hide and keep settings and disable")
            check(list.items.prefix { !$0.isSeparatorItem }.compactMap { $0.identifier?.rawValue } == library.plugins.map(\.id) &&
                  list.items.filter { !$0.isSeparatorItem }.allSatisfy { $0.image != nil } &&
                  list.items.last?.title == manage && list.item(withTitle: plugin.title)?.state == .on,
                  "blank space lists plug-in icons and checkmarks with management last")
            check(bar.menu(for: mouse(.rightMouseDown, bar.newTabButton.frame.center)) == nil &&
                  bar.menu(for: mouse(.rightMouseDown, bar.splitButton.frame.center)) == nil &&
                  bar.menu(for: mouse(.rightMouseDown, bar.tabFrameForTesting(at: 0).center))?.item(withTitle: manage) == nil,
                  "visibility menu does not intercept tabs or other buttons")
            let mapFrame = mapIcon.frame
            choose(menu, hide)
            check(icon() == nil && library.match(name)?.id == id &&
                  PluginLibrary(directory: paths.plugins).enabled(id)?.pinned == false &&
                  visibilityMenu()?.item(withTitle: plugin.title)?.state == .off, "hide retains association and persists")
            choose(visibilityMenu(true), plugin.title)
            check(icon()?.frame == mapFrame && library.enabled(id)?.pinned == true &&
                  visibilityMenu()?.item(withTitle: plugin.title)?.state == .on, "restore from reserved drag strip")
            choose(visibilityMenu(), plugin.title)
            check(icon() == nil && library.enabled(id) != nil, "uncheck hides without disabling")
            choose(visibilityMenu(), plugin.title)
            check(PluginLibrary(directory: paths.plugins).enabled(id)?.pinned == true && controller.tabs.count == 1,
                  "visibility persists without launching a plug-in")
            choose(visibilityMenu(), manage)
            check(controller.settingsWindow?.window?.isVisible == true &&
                  (controller.settingsWindow?.controlsForTesting["pages"] as? NSSegmentedControl)?.selectedSegment == 3,
                  "manage opens plug-in page")
            controller.settingsWindow?.close()
            var configuredID: String?
            let dismiss = Timer(timeInterval: 0.15, repeats: false) { _ in
                configuredID = (NSApp.modalWindow as? PluginOptionsPanel)?.plugin.id
                NSApp.stopModal(withCode: .cancel)
            }
            RunLoop.main.add(dismiss, forMode: .modalPanel)
            choose(icon()?.menu, configure)
            dismiss.invalidate()
            check(configuredID == id && controller.tabs.count == 1, "settings opens only selected plug-in")
            choose(icon()?.menu, disable)
            let disabled = visibilityMenu()?.item(withTitle: plugin.title)
            check(disabled?.isEnabled == false && disabled?.state == .off && disabled?.image != nil,
                  "disabled plug-in stays in list, greyed out")
            check(library.match(name) == nil && icon() == nil, "context disable immediately removes icon")
            check(PluginLibrary(directory: paths.plugins).enabled(id) == nil, "disabled override survives relaunch")
            check((try? library.uninstall(id)) == nil && fm.fileExists(atPath: library.folder(plugin).path), "cannot remove built-ins")
            try library.update(id) { $0.enabledOverride = nil }
            check(PluginLibrary(directory: paths.plugins).enabled(id)?.enabledOverride == nil && library.enabled(id) != nil,
                  "follow built-in default again")
            try library.update(id) { $0.pinned = false }
            check(icon() == nil && library.enabled(id) != nil, "unpin")
            try library.update(id) { $0.pinned = true }
            guard let button = icon(), let hit = button.action else { print("plugin FAIL pin"); return 1 }
            check(button.frame.minX == bar.diagramButton?.frame.maxX, "plugin follows diagram")
            if ProcessInfo.processInfo.environment["LT_PLUGIN_PREVIEW"] != nil,
               let pages = dialog.controlsForTesting["pages"] as? NSSegmentedControl {
                dialog.showWindow(nil)
                pages.selectedSegment = 3
                pages.sendAction(pages.action, to: pages.target)
                capture(dialog.window, "-settings")
                dialog.close()
            }
            check(NSClassFromString("LTDiagramEditor") == nil, "install and settings load no WebKit")
            stage("installed")
            let start = Date()
            app.sendAction(hit, to: bar, from: button)
            guard let web = controller.activeWebEditor, wait({ web.ready }), let buffer = controller.activeDocument.webDocument else {
                print("plugin FAIL loading", evaluate("document.body.innerText + ' ' + location.href")); return 1
            }
            print("ready_ms", Int(Date().timeIntervalSince(start) * 1000))
            check(evaluate("location.protocol") == "slplugin:", "private scheme")
            check(!plugin.acceptsSnapshot(String(repeating: "x", count: PluginArchive.fileLimit + 1)),
                  "ordinary snapshot limit remains enforced")
            let selectedLayout = "document.querySelector('#layouts [aria-checked=true]')?.dataset.layout"
            check(evaluate(selectedLayout) == "right" &&
                  evaluate("document.querySelector('#layouts button:nth-child(2)').getAttribute('aria-checked')") == "true" &&
                  evaluate("document.getElementById('undo').disabled.toString()") == "true",
                  "new map starts on the second, left-to-right preset with no undo step")
            check(!buffer.isNew && !buffer.isDirty && buffer.content.contains("nodeData"), "initialized map")
            check((try? library.uninstall(id)) == nil, "cannot remove live version")
            stage("active")
            let doc = controller.activeDocument
            try doc.save(to: name)
            let initial = try Data(contentsOf: name)
            let startupSettings = SettingsStore.shared.settings
            SettingsStore.shared.mutate { $0.language = "zh-Hans"; $0.colorScheme = "Light" }
            check(wait { evaluate("""
                String(document.documentElement.lang==='zh-Hans' && !document.documentElement.classList.contains('dark') &&
                  document.querySelector('#child').textContent.includes('子主题') &&
                  document.querySelector('#layouts button').title==='双向展开' &&
                  document.querySelector('#export span').textContent==='导出' &&
                  document.querySelector('#cm-add_child span').textContent==='插入子节点' &&
                  document.querySelector('#add-child').title.includes('添加') &&
                  document.querySelector('.map-container').style.getPropertyValue('--bgcolor')==='#f6f6f6')
                """) == "true" }, "live map toolbar, context menu and canvas")
            try web.flush()
            check(!doc.isDirty && Data(buffer.content.utf8) == initial, "appearance is not a map edit")
            let edit = """
                (() => {
                    const input = document.getElementById('input-box')
                    if (!input) return 'missing'
                    input.textContent = '中文测试 🌿'
                    input.dispatchEvent(new InputEvent('input',{bubbles:true}))
                    return 'ok'
                })()
                """
            let plusVisible = """
                String((() => {
                    const plus = document.getElementById('add-child')
                    const node = document.querySelector('.me-tpc.selected')
                    if (!plus || plus.hidden || !node) return false
                    const p = plus.getBoundingClientRect(), n = node.getBoundingClientRect()
                    const x = p.left+p.width/2, y = p.top+p.height/2
                    return Math.abs(p.width-26) < 1 && Math.abs(y-n.top+3)<2 &&
                        Math.abs(x-(node.closest('.lhs') ? n.left-6 : n.right+6)) < 2 &&
                        document.elementFromPoint(x,y) === plus
                })())
                """
            check(evaluate(plusVisible) == "true", "single selected root has an accessible add button at startup")
            capture(controller.window, "-root")
            func checkEditExit(_ key: String) {
                _ = evaluate("""
                    document.querySelector('.map-container').dispatchEvent(
                        new KeyboardEvent('keydown',{key:'F2',bubbles:true,cancelable:true}))
                    """)
                check(evaluate("String(!!document.getElementById('input-box') && document.getElementById('add-child').hidden)") == "true",
                      "editing hides the plus")
                _ = evaluate("""
                    document.getElementById('input-box').dispatchEvent(
                        new KeyboardEvent('keydown',{key:'\(key)',bubbles:true,cancelable:true}))
                    """)
                check(evaluate(plusVisible) == "true", "plus restored after unchanged edit with \(key)")
            }
            checkEditExit("Escape")
            checkEditExit("Enter")
            _ = evaluate("document.getElementById('larger').click()")
            check(wait { evaluate(plusVisible) == "true" }, "node button stays aligned after zoom")
            _ = evaluate("document.getElementById('center').click();document.getElementById('add-child').click()")
            guard wait({ evaluate("String(!!document.getElementById('input-box'))") == "true" }) else {
                print("plugin FAIL missing input", evaluate("document.body.innerText")); return 1
            }
            check(evaluate("document.getElementById('input-box').textContent") == "新主题", "new topics follow language")
            check(evaluate(edit) == "ok", "inline edit")
            SettingsStore.shared.mutate { $0 = startupSettings }
            check(wait { evaluate("""
                String(document.documentElement.classList.contains('dark') &&
                  document.querySelector('#undo').textContent==='Undo' &&
                  document.querySelector('#input-box')?.textContent==='中文测试 🌿' &&
                  document.querySelector('.me-epd')?.title==='Collapse branch')
                """) == "true" }, "switch back during a live edit without losing text")
            check(wait { buffer.content.contains("中文测试") && !buffer.pending }, "inline checkpoint")
            func labelCommandS(extra: String = "") -> String {
                evaluate("""
                    String(document.querySelector('#input-box').dispatchEvent(new KeyboardEvent('keydown',
                        {key:'s', metaKey:true, bubbles:true, cancelable:true, \(extra)})))
                    """)
            }
            check(labelCommandS(extra: "shiftKey:true") == "true", "leave Save As to the host")
            _ = evaluate("document.dispatchEvent(new Event('compositionstart'))")
            _ = labelCommandS()
            check((try? web.flush()) == nil && doc.isDirty, "IME rejects premature save")
            check(try Data(contentsOf: name) == initial, "no overwrite")
            _ = evaluate("document.dispatchEvent(new Event('compositionend'))")
            _ = labelCommandS()
            guard wait({ !doc.isDirty }) else { print("plugin FAIL Command-S during inline edit"); return 1 }
            let saved = try String(contentsOf: name, encoding: .utf8)
            check(saved.contains("中文测试") && !doc.isDirty, "save commits inline edit")
            check(wait { evaluate(plusVisible) == "true" }, "child button follows new selection after inline edit")
            check(!saved.contains("add-child"), "node control is not serialized")
            check(evaluate("""
                String(document.querySelector('.me-main .me-tpc').getBoundingClientRect().left >
                       document.querySelector('.me-root .me-tpc').getBoundingClientRect().right)
                """) == "true", "first child appears to the right of the root")
            checkEditExit("Escape")
            checkEditExit("Enter")
            check(!doc.isDirty, "unchanged child edit keeps the file clean")
            capture(controller.window, "-map")
            controller.undo(nil)
            try web.flush()
            check(doc.isDirty && !buffer.content.contains("中文测试"), "undo")
            controller.redo(nil)
            try web.flush()
            check(!doc.isDirty && buffer.content.contains("中文测试"), "redo to saved state")
            _ = evaluate("""
                document.querySelector('.map-container').dispatchEvent(new KeyboardEvent('keydown',
                    {key:'ArrowLeft',ctrlKey:true,bubbles:true,cancelable:true}))
                """)
            try web.flush()
            check(doc.isDirty && evaluate(selectedLayout) == "left",
                  "keyboard direction changes use layout history")
            controller.undo(nil)
            try web.flush()
            check(!doc.isDirty && buffer.content == saved && evaluate(selectedLayout) == "right", "undo layout restores saved node edit")
            let loaded = try Document.load(url: name)
            check(loaded.webDocument?.content == saved, "read native format")
            controller.undo(nil)
            try web.flush()
            try controller.saveSession(to: paths.session)
            let legacySession = home.appendingPathComponent("previous-session.json")
            let raw = try String(contentsOf: paths.session, encoding: .utf8)
            let previousSession = raw.replacingOccurrences(of: PluginLibrary.mapID, with: "org.sublimelite.mindmap")
                .replacingOccurrences(of: "lightning-text.mindmap", with: "sublime-lite.mindmap")
            try Data(previousSession.utf8).write(to: legacySession)
            let priorDraft = try EditorSession.read(from: legacySession).entries.last?.restore()
            check(priorDraft?.webDocument?.plugin.id == PluginLibrary.mapID && priorDraft?.isDirty == true,
                  "pre-rename mind map draft retains its editor")
            let session = try EditorSession.read(from: paths.session)
            let draft = try session.entries.last?.restore()
            check(draft?.webDocument?.content == buffer.content && draft?.isDirty == true, "restore dirty session")
            try library.update(id) { $0.enabled = false }
            let fallback = try session.entries.last?.restore()
            check(fallback?.webDocument == nil && fallback?.length ?? 0 > 0 && fallback?.isDirty == true, "disabled plug-in preserves draft as text")
            try library.update(id) { $0.enabled = true }
            controller.redo(nil)
            try web.flush()
            let original = web.webView.map(ObjectIdentifier.init)
            controller.tabBar(didSelect: 0)
            spin(0.2)
            stage("hidden")
            let resume = Date()
            controller.tabBar(didSelect: 1)
            check(web.ready && web.webView.map(ObjectIdentifier.init) == original, "reuse hidden editor")
            print("resume_ms", Date().timeIntervalSince(resume) * 1000)
            SettingsStore.shared.mutate { $0.diagramKeepAliveSeconds = 0 }
            controller.tabBar(didSelect: 0)
            check(wait { web.webView == nil }, "evict on hide")
            stage("evicted")
            let reload = Date()
            controller.tabBar(didSelect: 1)
            check(wait { web.ready } && evaluate(selectedLayout) == "right" && evaluate("document.body.innerText").contains("中文测试"), "reopen in WebKit")
            print("reload_ms", Int(Date().timeIntervalSince(reload) * 1000))
            let regexp = try NSRegularExpression(pattern: "中文测试")
            let excluded = ProjectSearch.search(root: home, snapshots: [], expression: regexp,
                                                excludedSuffixes: [".mindmap"], cancelled: { false })
            check(!excluded.hits.contains { $0.source.url == name }, "skip plug-in files in project replace")
            controller.performTabAction(.reopenText)
            check(controller.activeDocument.webDocument == nil && controller.activeDocument.length > 0, "reopen as source")

            let priorMap = home.appendingPathComponent("previous.mindmap")
            let oldText = saved.replacingOccurrences(of: "lightning-text.mindmap", with: "sublime-lite.mindmap")
            try Data(oldText.utf8).write(to: priorMap)
            controller.open(urls: [priorMap])
            check(oldText != saved && wait { controller.activeWebEditor?.ready == true } &&
                  evaluate("document.body.innerText").contains("中文测试"), "old mind map renders with the current editor")
            controller.closeTabAction(nil)

            // A legacy file without explicit directions or layout preferences.
            let originalSettings = SettingsStore.shared.settings
            SettingsStore.shared.mutate { $0.language = "zh-Hans"; $0.colorScheme = "Light" }
            let sample = home.appendingPathComponent("layout.mindmap")
            let branches = ["Research", "Design", "Build", "Launch"].enumerated().map { i, title in
                ["id": "b\(i)", "topic": title, "children": [
                    ["id": "n\(i)", "topic": ["Interviews", "Sketches", "Prototype", "Pilot"][i]],
                    ["id": "m\(i)", "topic": ["Analysis", "Review", "Testing", "Feedback"][i]]
                ]] as [String: Any]
            }
            let tree: [String: Any] = ["id": "root", "topic": "Project", "children": branches]
            try JSONSerialization.data(withJSONObject: ["format": "lightning-text.mindmap",
                "version": 1, "data": ["nodeData": tree]]).write(to: sample)
            controller.open(urls: [sample])
            guard wait({ controller.activeWebEditor?.ready == true }), let map = controller.activeWebEditor else { return 1 }
            func chooseLayout(_ layout: String) {
                _ = evaluate("document.querySelector('#layouts [data-layout=\(layout)]').click()")
            }
            check(evaluate(selectedLayout) == "balanced" && evaluate("document.querySelector('#layouts [aria-checked=true]').title") == "双向展开",
                  "localized default layout for old files")
            let balancedHeight = evaluate("String(document.querySelector('.me-nodes').offsetHeight)")
            check(evaluate("""
                String((() => {
                  const group = document.querySelector('#redo + #layouts[role=radiogroup]')
                  const items = [...group.querySelectorAll('button[role=radio]')]
                  return items.length === 5 && items.filter(b=>b.tabIndex===0).length===1 &&
                    items.every(b=>b.title && b.querySelector('svg') && b.offsetWidth>0 &&
                      b.offsetTop===items[0].offsetTop && b.title===b.getAttribute('aria-label'))
                })())
                """) == "true", "five labeled inline layout icons beside redo")
            capture(controller.window, "-layouts")
            chooseLayout("balanced")
            check(!controller.activeDocument.isDirty, "reselecting current layout leaves document clean")
            _ = evaluate("""
              document.querySelector('#layouts [aria-checked=true]').dispatchEvent(
                new KeyboardEvent('keydown',{key:'ArrowRight', bubbles:true, cancelable:true}))
              """)
            check(evaluate(selectedLayout) == "right", "keyboard selects next layout")
            controller.undo(nil)
            check(wait { evaluate(selectedLayout) == "balanced" }, "keyboard layout changes undo")
            for layout in ["right", "left", "compact", "balanced", "down"] {
                chooseLayout(layout)
                let geometry = evaluate("""
                    (() => {
                      const root = document.querySelector('.me-root .me-tpc').getBoundingClientRect()
                      const boxes = [...document.querySelectorAll('.me-main > .me-wrapper > .me-parent > .me-tpc')]
                        .map(n => n.getBoundingClientRect())
                      if (boxes.length !== 4 || document.querySelectorAll('.me-tpc').length !== 13) return 'missing'
                      if (boxes.every(b => b.left > root.right)) return 'right'
                      if (boxes.every(b => b.right < root.left)) return 'left'
                      if (boxes.every(b => b.top > root.bottom)) return 'down'
                      if (!boxes.some(b => b.left > root.right) || !boxes.some(b => b.right < root.left)) return 'missing side'
                      return document.querySelector('.me-nodes').offsetHeight < \(balancedHeight)
                        ? 'compact' : 'balanced'
                    })()
                    """)
                check(geometry == layout && evaluate(selectedLayout) == layout, "layout geometry and picker agree for \(layout)")
                check(evaluate(plusVisible) == "true", "selected topic survives \(layout) layout")
                capture(controller.window, "-" + layout)
            }
            try map.flush()
            check(controller.activeDocument.isDirty, "layout change marks map dirty")
            controller.undo(nil)
            try map.flush()
            check(evaluate(selectedLayout) == "balanced", "undo layout change")
            controller.redo(nil)
            try map.flush()
            check(evaluate(selectedLayout) == "down", "redo layout change")
            guard let window = controller.window, let canvas = map.webView,
                  let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                      context: nil, characters: "s", charactersIgnoringModifiers: "s", isARepeat: false, keyCode: 1) else { return 1 }
            window.makeFirstResponder(canvas)
            canvas.keyDown(with: key)
            guard wait({ !controller.activeDocument.isDirty }) else { print("plugin FAIL Command-S on canvas"); return 1 }
            controller.closeTabAction(nil)
            controller.open(urls: [sample])
            check(wait { controller.activeWebEditor?.ready == true } && evaluate(selectedLayout) == "down" &&
                  evaluate("String(document.querySelectorAll('.me-main.down .me-tpc').length)") == "12",
                  "saved layout and topics reopen together")
            controller.closeTabAction(nil)
            SettingsStore.shared.mutate { $0 = originalSettings }

            // Exercise a third-party package with no file extension or save action.
            let testRoot = home.appendingPathComponent("test-tool")
            try fm.createDirectory(at: testRoot, withIntermediateDirectories: true)
            tool.id = "test.lightningtext.tool"
            tool.permissions = []
            tool.name = ["en": "Scratch Tool"]
            let html = #"<script src="tool.js"></script>"#
            try Data(html.utf8).write(to: testRoot.appendingPathComponent("index.html"))
            let js = "SL.register({open({tool}){document.title = tool ? 'TOOL' : 'ERROR'}})"
            try Data(js.utf8).write(to: testRoot.appendingPathComponent("tool.js"))
            func installTool(_ version: String) throws {
                tool.version = version
                try JSONEncoder().encode(tool).write(to: testRoot.appendingPathComponent("manifest.json"))
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
                process.currentDirectoryURL = testRoot
                process.arguments = ["-q", "tool.zip", "manifest.json", "index.html", "tool.js"]
                try process.run()
                process.waitUntilExit()
                try library.install(PluginLibrary.Package(url: testRoot.appendingPathComponent("tool.zip")))
            }
            try installTool("1.0.0")
            let originalCount = controller.tabs.count
            guard let source = icon(tool.id), let map = icon() else { print("plugin FAIL tool icon"); return 1 }
            let startPoint = source.frame.center, end = map.frame.center
            let store = SettingsStore.shared
            source.mouseDown(with: mouse(.leftMouseDown, startPoint))
            source.mouseDragged(with: mouse(.leftMouseDragged, end, 2.9))
            source.mouseUp(with: mouse(.leftMouseUp, end, 3.1))
            check(store.settings.pluginIconOrder.isEmpty && controller.tabs.count == originalCount, "early motion cancels hold")
            source.mouseDown(with: mouse(.leftMouseDown, startPoint))
            source.mouseDragged(with: mouse(.leftMouseDragged, end, 3.1))
            source.mouseUp(with: mouse(.leftMouseUp, bar.newTabButton.frame.center, 3.2))
            check(store.settings.pluginIconOrder.isEmpty && map.frame.center == end && source.alphaValue == 1,
                  "drop outside plug-in icons cancels")
            bar.window?.sendEvent(mouse(.leftMouseDown, startPoint))
            spin(3.15)
            check(source.alphaValue == 0, "hold provides visual feedback after three seconds")
            bar.window?.sendEvent(mouse(.leftMouseDragged, end))
            check(map.frame.center == startPoint && store.settings.pluginIconOrder.isEmpty, "preview before committing")
            bar.window?.sendEvent(mouse(.leftMouseUp, end))
            let savedOrder = store.settings.pluginIconOrder
            check(icon(tool.id)?.frame.center == end && icon()?.frame.center == startPoint && controller.tabs.count == originalCount,
                  "reordering does not launch a plug-in")
            let orderFile = home.appendingPathComponent("order.json")
            let disk = SettingsStore(url: orderFile)
            check(!savedOrder.isEmpty && disk.update { $0.pluginIconOrder = savedOrder } &&
                  SettingsStore(url: orderFile).settings.pluginIconOrder == savedOrder, "icon order survives restart")
            choose(icon(tool.id)?.menu, hide)
            check(visibilityMenu()?.items.prefix { !$0.isSeparatorItem }.compactMap { $0.identifier?.rawValue } == savedOrder &&
                  library.enabled(tool.id)?.pinned == false, "hidden third-party icon keeps its menu position")
            choose(visibilityMenu(), tool.title)
            check(icon(tool.id)?.frame.center == end, "show restores dragged position")
            choose(icon(tool.id)?.menu, disable)
            check(icon(tool.id) == nil && library.enabled(tool.id) == nil, "third party disable")
            try library.update(tool.id) { $0.enabled = true }
            check(icon(tool.id)?.frame.center == end, "re-enable restores saved position")
            if let diagram = icon(PluginLibrary.drawIOID) {
                let dismissDiagram = Timer(timeInterval: 0.15, repeats: false) { _ in
                    configuredID = (NSApp.modalWindow as? PluginOptionsPanel)?.plugin.id
                    NSApp.stopModal(withCode: .cancel)
                }
                RunLoop.main.add(dismissDiagram, forMode: .modalPanel)
                choose(diagram.menu, configure)
                dismissDiagram.invalidate()
                check(configuredID == PluginLibrary.drawIOID, "diagram plug-in settings")
                let origin = diagram.frame.center
                diagram.mouseDown(with: mouse(.leftMouseDown, origin))
                diagram.mouseDragged(with: mouse(.leftMouseDragged, startPoint, 3.1))
                diagram.mouseUp(with: mouse(.leftMouseUp, startPoint, 3.2))
                check(bar.diagramButton?.frame.center == startPoint && icon(tool.id)?.frame.center == origin, "diagram can move across icons")
                choose(bar.diagramButton?.menu, disable)
                check(library.enabled(PluginLibrary.drawIOID) == nil && bar.diagramButton == nil,
                      "disable diagram plug-in")
                try library.update(PluginLibrary.drawIOID) { $0.enabledOverride = nil }
                check(bar.diagramButton?.frame.center == startPoint, "diagram position restored")
            } else { check(false, "movable diagram button") }
            let installedID = tool.id
            tool.id = "org.example.third"
            try installTool("1.0.0")
            let width = bar.frame.width
            bar.setFrameSize(NSSize(width: 1000, height: bar.frame.height))
            check(icon(tool.id) != nil && icon(installedID) != nil && icon() != nil, "wide window shows third pinned plug-in")
            let installedX = icon(installedID)?.frame.minX
            bar.setFrameSize(NSSize(width: 480, height: bar.frame.height))
            check(icon(tool.id) == nil && bar.creationButtons.last?.toolTip == L("Plug-ins") &&
                  bar.creationButtons.allSatisfy { $0.frame.maxX <= bar.windowDragView.frame.minX },
                  "overflow menu protects the title bar drag area")
            check(visibilityMenu(true)?.items.first { $0.identifier?.rawValue == tool.id }?.state == .on,
                  "overflow does not unpin icons")
            bar.setFrameSize(NSSize(width: width, height: bar.frame.height))
            check(icon(tool.id) != nil && installedX != nil && icon(installedID)?.frame.minX == installedX,
                  "expanding restores saved icon positions")
            try library.uninstall(tool.id)
            tool.id = installedID
            try library.update(tool.id) { $0.pinned = false }
            try installTool("1.1.0")
            check(library.enabled(tool.id)?.manifest.version == "1.1.0" && library.enabled(tool.id)?.pinned == false,
                  "update preserves pin preference")
            try library.update(tool.id) { $0.pinned = true }
            guard let shortcut = icon(tool.id) else { print("plugin FAIL missing shortcut"); return 1 }
            shortcut.mouseDown(with: mouse(.leftMouseDown, shortcut.frame.center))
            shortcut.mouseUp(with: mouse(.leftMouseUp, shortcut.frame.center, 0.1))
            check(wait { controller.activeWebEditor?.ready == true } && evaluate("document.title") == "TOOL", "tool without document")
            let save = NSMenuItem(title: "", action: #selector(MainWindowController.saveDocument(_:)), keyEquivalent: "")
            check(!controller.validateMenuItem(save) && !controller.activeDocument.isDirty, "tool cannot save")

            let recovery = home.appendingPathComponent("crash/session.json")
            let child = Process()
            child.executableURL = Bundle.main.executableURL
            child.arguments = ["--plugintest"]
            child.environment = ProcessInfo.processInfo.environment.merging(["LT_TEST_MAP_SESSION": recovery.path]) { _, v in v }
            try child.run()
            let topics = ["分支1", "分支2", "分支3"]
            let captured = wait {
                guard let draft = try? EditorSession.read(from: recovery).entries.last?.draft else { return false }
                return draft.pluginID == id && topics.allSatisfy { draft.text?.contains($0) == true }
            }
            if child.isRunning { kill(child.processIdentifier, SIGKILL) }
            child.waitUntilExit()
            check(captured && child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL,
                  "automatic untitled mind map draft before abrupt exit")
            try controller.restoreSession(from: recovery)
            check(wait { controller.activeWebEditor?.ready == true } && controller.activeDocument.url == nil &&
                  controller.activeDocument.isDirty && controller.activeDocument.webDocument?.plugin.id == id,
                  "restore untitled dirty mind map after abrupt exit")
            let rendered = evaluate("document.getElementById('map').textContent")
            check(topics.allSatisfy { rendered.contains($0) }, "all three unsaved node labels rendered after restore")
        } catch {
            print("plugin FAIL", error)
            return 1
        }
        print("plugin \(checks) checks, \(failures) failures")
        return failures == 0 ? 0 : 1
    }
}
