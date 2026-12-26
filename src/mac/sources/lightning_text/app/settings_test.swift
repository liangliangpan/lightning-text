import AppKit
import UniformTypeIdentifiers

enum SettingsTest {
    static func run() -> Int32 {
        NSApplication.shared.setActivationPolicy(.accessory)
        SyntaxRegistry.register(DefaultSyntaxes.all)
        NSApp.mainMenu = MainMenu.build(appName: "LightningText")
        var checks = 0, failures = 0
        func check(_ condition: Bool, _ name: String) {
            checks += 1
            if !condition { failures += 1; print("settings FAIL \(name)") }
        }
        func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.08)) }
        func quickMenu(_ title: String) -> NSMenu? {
            let menu = NSApp.mainMenu?.items.first?.submenu?.items.first { $0.identifier?.rawValue == title }?.submenu
            if let menu { menu.delegate?.menuNeedsUpdate?(menu) }
            return menu
        }
        func verifyAbout(_ language: String) {
            let selector = #selector(NSApplication.showLightningTextAbout(_:))
            guard let item = NSApp.mainMenu?.items.first?.submenu?.items.first(where: { $0.action == selector }),
                  NSApp.sendAction(selector, to: item.target, from: item) else {
                check(false, "About menu action")
                return
            }
            settle()
            func text(_ view: NSView) -> String {
                let value = (view as? NSTextField)?.stringValue ?? (view as? NSTextView)?.string ?? ""
                return value + view.subviews.map(text).joined()
            }
            guard let panel = NSApp.windows.first(where: { window in
                window.isVisible && window.contentView.map { text($0).contains("Fast by nature.") } == true
            }), let view = panel.contentView else {
                check(false, "About panel displays tagline in " + language)
                return
            }
            let content = text(view)
            check(content.contains(AppVersion.current.version) && content.contains(AppVersion.current.buildLabel),
                  "About displays the marketing version and build in " + language)
            check(content.contains("LightningText") && content.contains("天生极速。") == (language == "zh-Hans"),
                  "localized brand and slogan in " + language)
            func hasRepositoryLink(_ view: NSView) -> Bool {
                let address = "https://github.com/liangliangpan/lightning-text"
                if let field = view as? NSTextView, field.isSelectable, !field.isEditable,
                   field.string.hasSuffix(address), let storage = field.textStorage {
                    let start = storage.length - address.utf16.count
                    return (storage.attribute(.link, at: start, effectiveRange: nil) as? URL)?.absoluteString == address
                }
                return view.subviews.contains(where: hasRepositoryLink)
            }
            check(hasRepositoryLink(view), "About ends with a clickable GitHub URL in " + language)
            if let path = ProcessInfo.processInfo.environment["LT_ABOUT_PREVIEW"] {
                Preview.snapshot(window: panel, to: path, suffix: "-" + language)
            }
            panel.close()
        }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: folder) }
        let original = SettingsStore.shared.settings
        defer { SettingsStore.shared.mutate { $0 = original } }
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            verifyAbout("en")
            let url = folder.appendingPathComponent("Preferences.json")
            let oldKeys = #"{"sublimelite_show_sidebar":true,"sublimelite_sidebar_width":361,"sublimelite_opacity":42,"sublimelite_line_padding":3,"lightningtext_line_padding":6,"plugin_icon_order":["org.sublimelite.drawio","org.sublimelite.mindmap","org.example.tool"]}"#
            try Data(oldKeys.utf8).write(to: url)
            let prior = SettingsStore(url: url)
            check(prior.settings.showSidebar && prior.settings.sidebarWidth == 361 && prior.settings.opacity == 42 &&
                  prior.settings.linePadding == 6 && prior.settings.pluginIconOrder == [PluginLibrary.drawIOID, PluginLibrary.mapID, "org.example.tool"],
                  "normalize previous preference keys and built-in IDs with current keys taking precedence")
            check(prior.update { $0.showSidebar = false }, "rewrite legacy preferences")
            let rewritten = try String(contentsOf: url, encoding: .utf8)
            check(!rewritten.contains("sublimelite") && !SettingsStore(url: url).settings.showSidebar, "write current keys only")
            try Data("{ // comment\n \"custom_key\": 17, \"show_diagram_button\": false, \"font_size\": 12, \"lightningtext_line_padding\": 0, }".utf8).write(to: url)
            let migrated = SettingsStore(url: url, legacyOpacity: 35)
            check(migrated.settings.previewTypes.isEmpty, "older preferences keep source editing by default")
            let legacy = folder.appendingPathComponent("legacy-preview.json")
            try Data(#"{"open_in_preview":true}"#.utf8).write(to: legacy)
            let legacyStore = SettingsStore(url: legacy)
            check(legacyStore.settings.previewTypes == Set(PreviewType.allCases), "legacy preview switch enables all formats")
            legacyStore.mutate { $0.previewTypes.remove(.html) }
            let updated = try String(contentsOf: legacy, encoding: .utf8)
            check(SettingsStore(url: legacy).settings.previewTypes == [.markdown, .svg, .mermaid] &&
                  !updated.contains("open_in_preview"), "migrate legacy preview switch")
            check(migrated.settings.diagramKeepAliveSeconds == 60, "existing preferences inherit one minute for diagrams")
            check(migrated.settings.uiFontSize == 13, "older preferences get the 13 pt interface default")
            check(migrated.settings.sidebarWidth == nil, "older preferences use automatic sidebar widths")
            check(migrated.settings.opacity == 35, "old menu transparency survives migration")
            check(migrated.update { $0.tabSize = 2; $0.previewTypes = [.svg] }, "first settings write migrates transparency")
            check(SettingsStore(url: url).settings.previewTypes == [.svg], "preview preference survives restart")
            check(SettingsStore(url: url, legacyOpacity: 80).settings.opacity == 35, "JSON transparency overrides legacy value")
            let disk = SettingsStore(url: url)
            check(disk.settings.fontSize == 12 && disk.settings.linePadding == 0, "explicit JSONC typography survives unrelated changes")
            check(disk.update { $0.lineNumbers = false; $0.fontSize = 21.5; $0.uiFontSize = 16; $0.language = "zh-Hans"; $0.opacity = 40; $0.diagramKeepAliveSeconds = 120
                $0.consoleFontFace = "Monaco"; $0.consoleFontSize = 16.5
                $0.pluginIconOrder = ["org.example.map", ":diagram"]
                $0.colors = ["foreground": "#123456", "selection": "#AABBCC80"]; $0.linePadding = 4 }, "atomic update succeeds")
            let loaded = SettingsStore(url: url)
            check(loaded.settings.consoleFont.fontName == "Monaco" && loaded.settings.consoleFont.pointSize == 16.5,
                  "independent console typography survives restart")
            check(loaded.settings.uiFontSize == 16, "interface size survives restart")
            check(!loaded.settings.lineNumbers, "hidden line numbers survive restart")
            check(!loaded.settings.showDiagramButton && loaded.settings.pluginIconOrder == ["org.example.map", PluginLibrary.drawIOID],
                  "legacy diagram icon position migrates on restart")
            SettingsStore.shared.mutate { $0.showDiagramButton = false }
            let registry = folder.appendingPathComponent("plugins")
            let library = PluginLibrary(directory: registry)
            check(library.enabled(PluginLibrary.drawIOID)?.pinned == false, "old hidden button becomes unpinned")
            try library.update(PluginLibrary.drawIOID) { $0.pinned = true }
            check(PluginLibrary(directory: registry).enabled(PluginLibrary.drawIOID)?.pinned == true,
                  "new pin choice overrides the old preference")
            SettingsStore.shared.mutate { $0 = original }
            check(loaded.settings.diagramKeepAliveSeconds == 120, "diagram retention survives restart")
            check(loaded.settings.fontSize == 21.5 && loaded.settings.language == "zh-Hans"
                    && loaded.settings.linePadding == 4 && loaded.settings.opacity == 40, "preferences survive new store")
            check(loaded.settings.currentTheme.colors["selection"] == "#AABBCC80", "color and alpha persist")
            check(loaded.settings.customThemes[loaded.settings.colorScheme] != nil && loaded.settings.colors.isEmpty,
                  "legacy overrides become an independent theme")
            check(try SettingsStore.parse(Data(contentsOf: url))["custom_key"] as? Int == 17, "unknown advanced settings survive")
            try Data("{bad json".utf8).write(to: url)
            loaded.reloadIfChanged()
            check(loaded.errorMessage != nil && loaded.settings.fontSize == 21.5, "bad external JSON preserves current settings")
            check(!loaded.update { $0.fontSize = 15 }, "invalid JSON is not silently overwritten")
            check(try String(contentsOf: url, encoding: .utf8) == "{bad json", "invalid source preserved")
            try Data("{\"font_size\":18,\"language\":\"en\"}".utf8).write(to: url)
            loaded.reloadIfChanged()
            check(loaded.settings.fontSize == 18 && loaded.errorMessage == nil, "corrected external JSON reloads")
            for json in ["{\"lightningtext_sidebar_width\":true}", "{\"lightningtext_sidebar_width\":\"abc\"}",
                         "{\"open_in_preview\":1}", #"{"preview_file_types":["json"]}"#,
                         "{\"console_font_size\":true}", "{\"console_font_face\":\"Helvetica\"}", "{\"font_size\":true}", "{\"word_wrap\":12}", "{\"language\":\"bad\"}",
                         "{\"plugin_icon_order\":[1]}", "{\"plugin_icon_order\":[\"a\",\"a\"]}", "{\"show_diagram_button\":0}",
                         "{\"diagram_keep_alive_seconds\":true}", "{\"diagram_keep_alive_seconds\":-1}",
                         "{\"diagram_keep_alive_seconds\":1.5}", "{\"diagram_keep_alive_seconds\":3601}",
                         "{\"editor_colors\":{\"selection\":\"#123456GG\"}}", "{\"font_face\":\"no-such-font\"}",
                         "{\"color_scheme\":\"no-such-theme\"}"] {
                do { _ = try SettingsStore.parse(Data(json.utf8)); check(false, "reject \(json)") }
                catch { check(true, "reject invalid values") }
            }
            loaded.startWatching()
            try Data("{\"font_size\":19}".utf8).write(to: url, options: .atomic)
            RunLoop.main.run(until: Date().addingTimeInterval(0.9))
            check(loaded.settings.fontSize == 19, "file watcher reloads atomic external changes")
            try Data("{ broken".utf8).write(to: url)
            check(loaded.resetToDefaults() && loaded.settings.fontSize == 14 && loaded.settings.linePadding == 2,
                  "Restore Defaults repairs invalid JSON and restores typography")
            check(loaded.settings.diagramKeepAliveSeconds == 60, "reset restores the one-minute duration")
            let backups = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.contains(".invalid-") }
            check(backups.count == 1 && (try? String(contentsOf: backups[0], encoding: .utf8)) == "{ broken",
                  "reset keeps a copy of invalid preferences")
            try Data("{\"font_size\":23}".utf8).write(to: url, options: .atomic)
            check(loaded.update { $0.opacity = 25 } && loaded.settings.fontSize == 23 && loaded.settings.opacity == 25,
                  "dialog update merges an external edit before watcher fires")
            var bounds = EditorSettings()
            bounds.apply(["font_size": -5, "lightningtext_line_padding": -50, "tab_size": 1000])
            bounds.apply(["lightningtext_sidebar_width": 50])
            check(bounds.sidebarWidth == 220, "sidebar width has a minimum")
            bounds.apply(["lightningtext_sidebar_width": 0])
            check(bounds.sidebarWidth == nil, "zero selects automatic sidebar widths")
            bounds.apply(["ui_font_size": 40])
            check(bounds.uiFontSize == 18, "upper interface size bound")
            bounds.apply(["ui_font_size": -1])
            check(bounds.uiFontSize == 11, "lower interface size bound")
            check(bounds.fontSize == 6 && bounds.linePadding == 0 && bounds.tabSize == 16, "numeric limits")
            check(NSColor(hexString: "#112233GG") == nil && NSColor(hexString: "#11223380") != nil, "strict color validation")
            let blocked = SettingsStore(url: folder)
            check(!blocked.update { $0.fontSize = 20 } && blocked.errorMessage != nil, "save failure is reported")

            let controller = MainWindowController()
            controller.showWindow(nil)
            controller.openPreferences(nil)
            guard let dialog = controller.settingsWindow else { check(false, "settings dialog"); return 1 }
            settle()
            check(dialog.window?.isVisible == true, "menu opens actual settings dialog")
            let panel = PluginLibrary.shared.enabled(PluginLibrary.mapID).map { PluginOptionsPanel(plugin: $0) }
            func checkAppearance(_ name: NSAppearance.Name) {
                let choices: [NSAppearance.Name] = [.aqua, .darkAqua]
                let background = Theme.shared.chromeColor("sheetBackground").cgColor
                check(controller.window?.effectiveAppearance.bestMatch(from: choices) == name &&
                      dialog.window?.effectiveAppearance.bestMatch(from: choices) == name &&
                      dialog.window?.contentView?.layer?.backgroundColor == background &&
                      dialog.controlsForTesting["pages"]?.effectiveAppearance.bestMatch(from: choices) == name,
                      "settings and editor use \(name.rawValue)")
                check(panel?.effectiveAppearance.bestMatch(from: choices) == name &&
                      panel?.contentView?.layer?.backgroundColor == background,
                      "plug-in settings use \(name.rawValue)")
            }
            checkAppearance(.darkAqua)
            check(dialog.controlsForTesting["font_size"]?.doubleValue == 14 &&
                  dialog.controlsForTesting["lightningtext_line_padding"]?.doubleValue == 2,
                  "fresh settings show 14 pt text and 2 pt padding per side")
            for key in ["font_face", "font_size", "ui_font_size", "lightningtext_line_padding", "language", "color_scheme", "color.foreground",
                        "color.background", "color.selection", "color.selectionForeground", "color.caret", "opacity",
                        "word_wrap", "tab_size", "rulers", "draw_white_space"] {
                check(dialog.controlsForTesting[key] != nil, "dialog includes \(key)")
            }
            if let picker = dialog.controlsForTesting["console_font_face"] as? NSComboBox,
               let size = dialog.controlsForTesting["console_font_size.step"] {
                check(picker.objectValues.contains { $0 as? String == "Monaco" }, "fixed-pitch font available")
                picker.stringValue = "Helvetica"
                dialog.changeForTesting(picker)
                check(dialog.messageForTesting.contains("monospaced") && SettingsStore.shared.settings.consoleFontFace == "Menlo-Regular", "reject proportional console fonts")
                picker.stringValue = "Monaco"
                dialog.changeForTesting(picker)
                size.doubleValue = 17
                dialog.changeForTesting(size)
                let s = SettingsStore.shared.settings
                check(s.consoleFontFace == "Monaco" && s.consoleFontSize == 17 && s.fontSize == 14 && s.fontFace == "Menlo",
                      "console controls leave the editor font unchanged")
            } else { check(false, "console font controls") }
            controller.showReplacePanel(nil)
            let stepSize = dialog.controlsForTesting["ui_font_size.step"]!
            let tabWidth = controller.tabBarForPreview.tabFrameForTesting(at: 0).width
            let sideRow = controller.sidebarForPreview.listForTesting.rowFrameForTesting(at: 1)
            let statusHeight = controller.statusBarForTesting.contentLayout().left.height
            let field = controller.findPanel!.searchField
            let inputHeight = field.inputHeight
            check(stepSize.doubleValue == 13 && field.textView.font?.pointSize == 13, "default interface size")
            dialog.window?.makeFirstResponder(dialog.controlsForTesting["ui_font_size"])
            stepSize.doubleValue = 18; dialog.changeForTesting(stepSize)
            settle()
            let sizeField = dialog.controlsForTesting["ui_font_size"]!
            check(sizeField.doubleValue == 18, "interface stepper updates field, got \(sizeField.stringValue) editing=\(sizeField.currentEditor() != nil)")
            check(Theme.shared.uiFont.pointSize == 18 && Theme.shared.font.pointSize == 14, "UI size is independent from text zoom")
            check(controller.tabBarForPreview.tabFrameForTesting(at: 0).width > tabWidth, "existing tab remeasured")
            check(controller.sidebarForPreview.listForTesting.rowFrameForTesting(at: 1).height > sideRow.height,
                  "sidebar hit targets grow with the font")
            check(controller.statusBarForTesting.contentLayout().left.height > statusHeight, "status text remeasured")
            check(field.textView.font?.pointSize == 18 && field.inputHeight > inputHeight &&
                  controller.findPanel?.replaceField.textView.font?.pointSize == 18, "open search and replacement fields resize")
            stepSize.doubleValue = 13; dialog.changeForTesting(stepSize)
            controller.hideFindPanel()
            let viewMenu = NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "View" }
            check(viewMenu != nil && !viewMenu!.items.contains { $0.title.contains("Transparency") }, "transparency removed from menu")
            check(!CommandCatalog.all.contains { $0.id.hasPrefix("view.opacity.") }, "no obsolete palette transparency commands")
            let opacity = dialog.controlsForTesting["opacity"]!
            opacity.doubleValue = 35; dialog.changeForTesting(opacity)
            check(abs(controller.window!.alphaValue - 0.65) < 0.01, "dialog transparency updates actual window")
            opacity.doubleValue = 0; dialog.changeForTesting(opacity)

            let richDoc = Document(string: "Hello 世界")
            richDoc.enterRichText(); richDoc.richText!.markSaved()
            let rich = RichTextView(buffer: richDoc.richText!, document: richDoc, host: controller, pasteboard: .init(name: .init("settings-test")))
            let binary = BinaryBuffer(data: Data(repeating: 65, count: 120))
            let grid = HexEditorView(buffer: binary)
            let beforePoint = grid.pointForByte(16, ascii: false)
            let diff = DiffPane(source: true)
            let oldHeight = diff.text.rowHeight
            let fontSize = dialog.controlsForTesting["font_size"]!
            fontSize.doubleValue = 22; dialog.changeForTesting(fontSize)
            check(SettingsStore.shared.settings.fontSize == 22 && Theme.shared.font.pointSize == 22, "font size updates shared theme")
            let richFont = rich.textStorage!.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
            check(richFont?.pointSize == 22 && (rich.typingAttributes[.font] as? NSFont)?.pointSize == 22, "existing rich text and typing font update")
            check(!richDoc.isDirty && !richDoc.canUndoContent, "appearance creates no dirty state or undo step")
            check(grid.pointForByte(16, ascii: false).y > beforePoint.y, "Hex grid updates metrics")
            diff.applySettings()
            check(diff.text.rowHeight > oldHeight, "Diff applies font size")
            let padding = dialog.controlsForTesting["lightningtext_line_padding"]!
            padding.doubleValue = 5; dialog.changeForTesting(padding)
            let paragraph = rich.typingAttributes[.paragraphStyle] as? NSParagraphStyle
            check(paragraph?.minimumLineHeight == SettingsStore.shared.settings.lineHeight, "image editor applies line padding")
            check(controller.activeEditorForPreview.lineHeightForPreview == SettingsStore.shared.settings.lineHeight, "text editor applies line padding")
            controller.resetFontSize(nil)
            check(Theme.shared.font.pointSize == 14 && SettingsStore.shared.settings.linePadding == 5,
                  "Reset Font Size restores 14 pt without changing custom padding")
            let foreground = dialog.controlsForTesting["color.foreground"] as! NSColorWell
            check(!foreground.isEnabled && dialog.controlsForTesting["theme.configure"] != nil, "built-ins locked with configuration button")
            let quick = dialog.controlsForTesting["theme.quick"] as! NSButton
            check(quick.isHidden && dialog.consolePreview.font == SettingsStore.shared.settings.consoleFont, "hide locked palette and preview console font")
            let gear = dialog.controlsForTesting["theme.configure"] as! NSButton
            gear.performClick(nil)
            settle()
            check(dialog.window?.attachedSheet != nil, "gear opens theme editor sheet")
            if let sheet = dialog.window?.attachedSheet { dialog.window?.endSheet(sheet) }
            settle()
            let designer = ThemeEditor(store: .shared)
            check(!designer.nameForTesting.isEditable, "built-in cannot be renamed")
            check(!designer.deleteButtonForTesting.isEnabled, "built-in cannot be deleted")
            designer.duplicate()
            designer.nameForTesting.stringValue = "Light"
            designer.save()
            check(SettingsStore.shared.settings.customThemes.isEmpty, "reject built-in name")
            designer.nameForTesting.stringValue = "Lagoon"
            let hex = designer.fieldsForTesting["background"]!
            hex.stringValue = "#XYZ"
            designer.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: hex))
            designer.save()
            check(SettingsStore.shared.settings.customThemes.isEmpty, "invalid hex prevents saving")
            hex.stringValue = "#132235"
            designer.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: hex))
            check(Theme.shared.color("background").preferenceHex != "#132235FF", "draft is isolated")
            if let path = ProcessInfo.processInfo.environment["LT_SETTINGS_PREVIEW"], let sheet = designer.window {
                sheet.makeFirstResponder(nil)
                sheet.orderFront(nil)
                settle()
                sheet.contentView?.layoutSubtreeIfNeeded()
                sheet.effectiveAppearance.performAsCurrentDrawingAppearance {
                    Preview.snapshot(window: sheet, to: path, suffix: "-theme")
                }
                sheet.orderOut(nil)
            }
            designer.save()
            check(foreground.isEnabled && Theme.shared.color("background").preferenceHex == "#132235FF", "apply a cloned palette")
            check(!quick.isHidden && foreground.isHiddenOrHasHiddenAncestor, "custom color shortcuts start collapsed")
            quick.performClick(nil)
            check(!foreground.isHiddenOrHasHiddenAncestor, "reveal custom colors")
            quick.performClick(nil)
            let cancelled = ThemeEditor(store: .shared)
            cancelled.nameForTesting.stringValue = "Discard"
            cancelled.cancelEdits()
            check(SettingsStore.shared.settings.colorScheme == "Lagoon" && SettingsStore.shared.settings.customThemes.count == 1,
                  "cancel preserves active theme")
            let rename = ThemeEditor(store: .shared)
            rename.nameForTesting.stringValue = "Harbor"
            rename.save()
            check(SettingsStore.shared.settings.colorScheme == "Harbor" && SettingsStore.shared.settings.customThemes["Lagoon"] == nil, "rename custom theme")
            if let menu = quickMenu("Theme"), let item = menu.item(withTitle: "Harbor") {
                check(item.state == .on && menu.item(withTitle: "Lagoon") == nil, "theme menu follows rename")
                menu.performActionForItem(at: 1)
                check(SettingsStore.shared.settings.colorScheme == "Light" && quickMenu("Theme")?.items[1].state == .on,
                      "switch to built-in theme from menu")
                menu.performActionForItem(at: menu.indexOfItem(withTitle: "Harbor"))
                check(SettingsStore.shared.settings.colorScheme == "Harbor", "switch to custom theme from menu")
            } else { check(false, "custom theme menu") }
            let copy = ThemeEditor(store: .shared)
            copy.duplicate()
            check(!copy.deleteButtonForTesting.isEnabled, "unsaved duplicate cannot delete its source")
            copy.save()
            check(SettingsStore.shared.settings.customThemes.count == 2, "clone a custom theme")
            let light = CustomTheme(base: "Light", colors: ["keyword": "#001122", "accent": "#446688",
                                                               "sidebarBackground": "#887766", "findCurrentForeground": "#112233"])
            let sample = Theme(preview: light)
            check(sample.color("background").preferenceHex == "#FFFFFFFF" &&
                  sample.color(for: .keyword).preferenceHex == "#001122FF" &&
                  sample.chromeColor("sidebarBackground").preferenceHex == "#887766FF" &&
                  sample.color("findCurrentBackground").preferenceHex == "#446688FF" &&
                  sample.color("findCurrentForeground").preferenceHex == "#112233FF",
                  "light copies inherit base colors and apply syntax, chrome and find overrides")
            let customDisk = SettingsStore(url: folder.appendingPathComponent("themes.json"))
            check(customDisk.update {
                $0 = SettingsStore.shared.settings
                $0.customThemes["Harbor"]?.colors["sidebarBackground"] = "#13579B80"
            }, "persist custom themes")
            let saved = SettingsStore(url: customDisk.url).settings
            check(saved.customThemes["Harbor"]?.colors["sidebarBackground"] == "#13579B80" &&
                  saved.currentTheme.colors["sidebarBackground"] == nil, "independent palettes survive restart")
            foreground.color = NSColor(hexString: "#123456")!; dialog.changeForTesting(foreground)
            check(Theme.shared.color("foreground").preferenceHex == "#123456FF", "color well updates theme")
            check((rich.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)?.preferenceHex == "#123456FF",
                  "existing rich text color updates")
            let theme = dialog.controlsForTesting["color_scheme"] as! NSPopUpButton
            func requestDeletion(_ editor: ThemeEditor, _ response: NSApplication.ModalResponse) {
                var prompted = false
                let timer = Timer(timeInterval: 0.05, repeats: true) { _ in
                    guard NSApp.modalWindow != nil else { return }
                    prompted = true
                    NSApp.stopModal(withCode: response)
                }
                RunLoop.main.add(timer, forMode: .modalPanel)
                editor.deleteButtonForTesting.performClick(nil)
                timer.invalidate()
                check(prompted, "delete requires confirmation")
            }
            let active = SettingsStore.shared.settings
            let deletion = ThemeEditor(store: .shared)
            dialog.window?.beginSheet(deletion.window!)
            settle()
            deletion.nameForTesting.stringValue = "Harbor"
            requestDeletion(deletion, .alertFirstButtonReturn)
            check(SettingsStore.shared.settings == active && deletion.nameForTesting.stringValue == "Harbor" &&
                  dialog.window?.attachedSheet === deletion.window, "cancel keeps the theme and draft open")
            requestDeletion(deletion, .alertSecondButtonReturn)
            settle()
            check(dialog.window?.attachedSheet == nil && SettingsStore.shared.settings.customThemes.keys.sorted() == ["Harbor"] &&
                  theme.item(withTitle: active.colorScheme) == nil, "delete targets the saved theme despite a pending rename")
            check(SettingsStore.shared.settings.colorScheme == active.currentTheme.base && !foreground.isEnabled &&
                  theme.selectedItem?.representedObject as? String == active.currentTheme.base, "restore base theme and refresh settings")
            let inactive = ThemeEditor(store: customDisk)
            customDisk.update { $0.colorScheme = "Harbor" }
            requestDeletion(inactive, .alertSecondButtonReturn)
            let reopened = SettingsStore(url: customDisk.url).settings
            check(reopened.colorScheme == "Harbor" && reopened.customThemes.keys.sorted() == ["Harbor"],
                  "deletion persists and preserves a different active theme")
            theme.selectItem(at: 1); dialog.changeForTesting(theme)
            check(Theme.shared.color("background").preferenceHex == "#FFFFFFFF" && SettingsStore.shared.settings.colors.isEmpty,
                  "light theme switches palette and clears overrides")
            checkAppearance(.aqua)
            theme.selectItem(at: 0); dialog.changeForTesting(theme)
            checkAppearance(.darkAqua)
            check(dialog.controlsForTesting["color_scheme"] === theme, "theme refresh keeps existing controls")
            selectPage(dialog, 1)
            SettingsStore.shared.mutate { $0.colorScheme = "Light" }
            checkAppearance(.aqua)
            check((dialog.controlsForTesting["pages"] as? NSSegmentedControl)?.selectedSegment == 1,
                  "a settings notification preserves the selected page")
            selectPage(dialog, 0)
            check(!richDoc.isDirty, "theme change preserves document clean state")

            let language = dialog.controlsForTesting["language"] as! NSPopUpButton
            language.selectItem(at: 1); dialog.changeForTesting(language)
            settle()
            verifyAbout("zh-Hans")
            check(dialog.window?.title == "设置", "dialog switches to Chinese immediately")
            checkAppearance(.aqua)
            check(L("Keep web editors (s)") == "网页编辑器保留时间（秒）", "localized diagram retention")
            check((dialog.controlsForTesting["fileAssociations"] as? NSButton)?.title == "设为默认文本编辑器",
                  "file association action follows the interface language")
            let menus = NSApp.mainMenu!.items.compactMap(\.submenu)
            check(menus.contains { $0.title == "文件" } && menus.contains { $0.title == "选择" }, "main menu switches language")
            check(CommandCatalog.all.first?.title == "文件：新建文件", "command palette switches language")
            check(controller.statusBarForTesting.contentLayout().text.contains("字符"), "status bar is localized")
            check(controller.tabBar(menuFor: 0)?.items.first?.title == "设为对比源", "tab context menu is localized")
            check(controller.tabBar(menuFor: 0)?.item(withTitle: "在右侧打开") != nil &&
                  controller.tabBarForPreview.splitButton.toolTip == "左右分屏", "split controls are localized")
            check(menus.first { $0.title == "文件" }?.items.first { $0.identifier?.rawValue == "Open Recent" }?.submenu?.delegate === controller,
                  "recent files delegate survives language switch")
            let contextEvent = NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: controller.window!.windowNumber, context: nil,
                eventNumber: 1, clickCount: 1, pressure: 1)!
            check(controller.activeEditorForPreview.menu(for: contextEvent)?.items.first?.title == "撤销",
                  "text context menu follows interface language")
            check(grid.menu(for: contextEvent)?.items.first?.title == "撤销",
                  "Hex context menu follows interface language")
            let selectionMenu = menus.first { $0.title == "选择" }!
            check(selectionMenu.items.contains { $0.title == "重做选择" && $0.keyEquivalent == "U" }, "localized menu preserves shortcuts: " + selectionMenu.items.map { "\($0.title):\($0.keyEquivalent)" }.joined(separator: ", "))
            let pages = dialog.controlsForTesting["pages"] as! NSSegmentedControl
            check(pages.trackingMode == .selectOne && pages.segmentCount == 5 &&
                  (0..<5).map { pages.label(forSegment: $0) } == ["Appearance", "Editing", "File Associations", "Plug-ins", "Keyboard Shortcuts"].map(L),
                  "settings uses five localized native tabs")
            selectPage(dialog, 0)
            CommandCatalog.perform(id: "help.shortcuts", on: controller)
            check(pages.selectedSegment == 4, "help and palette open keyboard settings")
            let console = CommandCatalog.all.first { $0.id == "view.console" }
            check(console?.menuItem?.action == #selector(MainWindowController.toggleConsole(_:)) &&
                  console?.shortcut == "⌃`" && console?.match("terminal") != nil, "palette uses console menu shortcut")
            guard let keys = dialog.shortcuts, let menu = NSApp.mainMenu as? ShortcutMenu,
                  let save = menu.commands.first(where: { $0.id == "Save" }) else { check(false,"shortcut catalog"); return 1 }
            keys.filter.stringValue = L("Save")
            keys.refresh()
            check(keys.table.numberOfRows > 0 && keys.table.numberOfRows < menu.commands.count, "shortcut filter")
            keys.filter.stringValue = ""
            keys.refresh()
            guard let index = menu.commands.firstIndex(where: { $0.id == "Save" }) else { return 1 }
            keys.table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            func press(_ key: String, _ flags: NSEvent.ModifierFlags, _ code: UInt16) {
                keys.beginRecording()
                keys.handle(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                    windowNumber: dialog.window!.windowNumber, context: nil, characters: key,
                    charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)!)
            }
            press("o", .command, 31)
            check(save.item.keyEquivalent == "s", "conflicting shortcut rejected")
            press("y", [.control,.option,.command], 16)
            check(Shortcut(save.item).display == "⌃⌥⌘Y" && CommandCatalog.all.first { $0.id == "file.save" }?.shortcut == "⌃⌥⌘Y",
                  "shortcut updates menu and command palette")
            let encoded = try JSONSerialization.data(withJSONObject: SettingsStore.shared.settings.json)
            var roundTrip = EditorSettings.defaults
            roundTrip.apply(try SettingsStore.parse(encoded))
            check(roundTrip.shortcuts["Save"] == "⌃⌥⌘y", "shortcut persistence")
            press("\u{1b}", [], 53)
            check(save.item.keyEquivalent == "y", "Escape cancels recording")
            keys.restore()
            check(Shortcut(save.item).display == "⌘S" && SettingsStore.shared.settings.shortcuts["Save"] == nil, "reset one shortcut")
            selectPage(dialog, 1)
            let english = dialog.controlsForTesting["language"] as! NSPopUpButton
            english.selectItem(at: 0); dialog.changeForTesting(english)
            check(dialog.window?.title == "Settings" && NSApp.mainMenu!.items.compactMap(\.submenu).contains { $0.title == "Selection" },
                  "switch back to English")

            check(pages.selectedSegment == 1 && pages.label(forSegment: 1) == "Editing", "language change preserves the active settings tab")
            guard let seconds = dialog.controlsForTesting["diagram_keep_alive_seconds"] as? NSTextField,
                  let step = dialog.controlsForTesting["diagram_keep_alive_seconds.step"] as? NSStepper else {
                check(false, "diagram retention controls"); return 1
            }
            check(!seconds.isHiddenOrHasHiddenAncestor && seconds.integerValue == 60 && step.integerValue == 60,
                  "Editing shows a 60 second default")
            seconds.integerValue = 90
            dialog.changeForTesting(seconds)
            check(SettingsStore.shared.settings.diagramKeepAliveSeconds == 90 && step.integerValue == 90,
                  "diagram retention field updates the stepper")
            step.integerValue = 0
            dialog.changeForTesting(step)
            check(SettingsStore.shared.settings.diagramKeepAliveSeconds == 0 && seconds.integerValue == 0,
                  "zero enables immediate release")
            step.integerValue = 60
            dialog.changeForTesting(step)
            check(dialog.controlsForTesting["open_in_preview"] == nil, "no legacy preview checkbox")
            if let menu = quickMenu("Open in Preview") {
                check(menu.items.map(\.title) == ["Markdown", "HTML", "SVG", "Mermaid"] &&
                      menu.items.allSatisfy { $0.state == .off }, "preview menu opts in by format")
                menu.performActionForItem(at: 2)
                menu.performActionForItem(at: 0)
                menu.performActionForItem(at: 3)
                check(SettingsStore.shared.settings.previewTypes == [.svg, .markdown, .mermaid] &&
                      quickMenu("Open in Preview")?.items.map(\.state) == [.on, .off, .on, .on], "independent preview checkmarks")
                menu.performActionForItem(at: 3)
                menu.performActionForItem(at: 2)
                menu.performActionForItem(at: 0)
            } else { check(false, "preview menu") }
            let wrap = dialog.controlsForTesting["word_wrap"] as! NSButton
            wrap.performClick(nil)
            check(SettingsStore.shared.settings.wordWrap, "editing page checkbox changes editor setting")
            wrap.performClick(nil)
            selectPage(dialog, 0)
            let font = dialog.controlsForTesting["font_face"]!
            let previous = SettingsStore.shared.settings.fontFace
            font.stringValue = "not a font"; dialog.changeForTesting(font)
            check(SettingsStore.shared.settings.fontFace == previous && dialog.messageForTesting.contains("installed"), "invalid font displays inline error")
            let bar = controller.tabBarForPreview
            for i in 0..<40 { controller.addTab(document: Document(string: "Tab \(i)")) }
            controller.window!.setContentSize(NSSize(width: 480, height: 400)); controller.layoutChrome()
            check(bar.windowDragView.frame.width >= 60 && bar.windowDragView.frame.maxX == bar.splitButton.frame.minX &&
                  bar.splitButton.frame.maxX <= bar.bounds.maxX, "drag zone reserved at minimum window width")
            check(bar.windowDragView.toolTip == nil, "blank drag space has no hover prompt")
            check(bar.subviews.compactMap { $0 as? NSButton }.filter { !$0.isHidden }.allSatisfy { !$0.frame.intersects(bar.windowDragView.frame) },
                  "overflow arrows never cover drag zone")
            let point = NSPoint(x: bar.windowDragView.frame.midX, y: bar.windowDragView.frame.midY)
            check(bar.hitTest(point) === bar.windowDragView, "drag zone receives mouse events with many tabs")
            var dragged = false
            bar.windowDragView.onDragForTesting = { dragged = true }
            let event = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                                          timestamp: 0, windowNumber: controller.window!.windowNumber, context: nil,
                                          eventNumber: 1, clickCount: 1, pressure: 1)!
            bar.windowDragView.mouseDown(with: event)
            check(dragged, "drag target dispatches independently of tab reorder")
            bar.windowDragView.onDragForTesting = nil

            if let path = ProcessInfo.processInfo.environment["LT_SETTINGS_PREVIEW"] {
                controller.window!.setContentSize(NSSize(width: 1000, height: 620)); controller.layoutChrome()
                for language in ["en", "zh-Hans"] {
                    for scheme in ["Monokai", "Light"] {
                        SettingsStore.shared.mutate { $0 = .defaults; $0.language = language; $0.colorScheme = scheme }
                        settle()
                        let prefix = path + (scheme == "Light" ? "-light" : "")
                        for page in 0...3 {
                            selectPage(dialog, page)
                            settle()
                            guard let window = dialog.window, let view = window.contentView else { continue }
                            view.layoutSubtreeIfNeeded()
                            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                            window.effectiveAppearance.performAsCurrentDrawingAppearance {
                                view.cacheDisplay(in: view.bounds, to: rep)
                            }
                            let url = URL(fileURLWithPath: "\(prefix)-\(language)-\(page).png")
                            try rep.representation(using: .png, properties: [:])?.write(to: url)
                        }
                    }
                }
            }
            checkAssociations(dialog, check)
            dialog.close()
            controller.window?.orderOut(nil)
        } catch { failures += 1; print("settings FAIL \(error)") }
        print("settings: \(checks - failures)/\(checks) passed")
        return failures == 0 ? 0 : 1
    }

    private static func selectPage(_ dialog: SettingsWindow, _ index: Int) {
        let pages = dialog.controlsForTesting["pages"] as! NSSegmentedControl
        pages.selectedSegment = index
        pages.sendAction(pages.action, to: pages.target)
    }

    private static func checkAssociations(_ dialog: SettingsWindow, _ check: (Bool, String) -> Void) {
        guard let action = dialog.controlsForTesting["fileAssociations"] as? NSButton else {
            check(false, "File Associations page"); return
        }
        // Exercise real controls and type resolution, never change Finder defaults.
        let app = URL(fileURLWithPath: "/Applications/Test Editor.app", isDirectory: true)
        let types = TextFileAssociations.extensions
        let required = Set("txt json yaml java py swift c cpp js tsx jsonl log md css svg xml drawio gitignore sh".split(separator: " ").map(String.init))
        check(required.isSubset(of: Set(types)) && !types.contains("ts") && !types.contains("html"),
              "text associations cover requested formats without claiming video or HTML")
        var calls: [UTType] = []
        var defaults: [UTType: URL] = [.plainText: app]
        let original = dialog.associations
        defer {
            dialog.associations = original
            selectPage(dialog, 0)
        }
        dialog.associations.applicationURL = app
        dialog.associations.current = { defaults[$0] }
        dialog.associations.assign = { url, type in
            calls.append(type)
            if type == .json { throw CocoaError(.fileWriteNoPermission) }
            if type != .xml { defaults[type] = url }
        }
        selectPage(dialog, 2)
        check(!action.isHiddenOrHasHiddenAncestor && calls.isEmpty, "opening settings makes no association changes")
        func run() -> TextFileAssociations.Result? {
            action.performClick(nil)
            let deadline = Date().addingTimeInterval(3)
            while dialog.associationResultForTesting == nil && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            return dialog.associationResultForTesting
        }
        let partial = run()
        check(calls.contains { $0.preferredFilenameExtension == "gitignore" } &&
              calls.contains { $0 == .shellScript }, "specific Git ignore and shell script types")
        check(calls.contains { $0.preferredFilenameExtension == "drawio" && $0 != .xml },
              "visual diagram association is independent of generic XML")
        let declared = Bundle.main.object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? [[String: Any]]
        check(calls.contains(.svg) && !calls.contains(.image) && declared?.contains {
            ($0["LSItemContentTypes"] as? [String]) == [UTType.svg.identifier] &&
            $0["CFBundleTypeRole"] as? String == "Editor" && $0["LSHandlerRank"] as? String == "Alternate"
        } == true, "SVG is a distinct, opt-in Finder editor association")
        check(Set(calls).count == calls.count && !calls.contains(.plainText) &&
              !calls.contains(.data) && !calls.contains(.text) && !calls.contains(.sourceCode),
              "skip existing handlers, aliases and broad types")
        check(partial?.associated == types.count - 2 && Set(partial?.failed ?? []) == ["json", "xml"],
              "report both rejected and unverified changes and continue")
        calls.removeAll()
        dialog.associations.assign = { url, type in calls.append(type); defaults[type] = url }
        let retry = run()
        check(Set(calls) == [.json, .xml] && retry?.associated == types.count && retry?.failed.isEmpty == true,
              "retry only missing handlers and verify all formats")
        defaults.removeAll()
        calls.removeAll()
        dialog.associations.assign = { _, type in calls.append(type); throw CocoaError(.userCancelled) }
        check(run()?.stopped == true && calls.count == 1, "declining consent stops the remaining requests")
        calls.removeAll()
        dialog.associations.assign = { _, type in
            calls.append(type)
            try await Task.sleep(nanoseconds: 2_000_000_000)
        }
        action.performClick(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        action.performClick(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        check(dialog.associationResultForTesting?.stopped == true && calls.count == 1 && action.isEnabled,
              "Stop cancels the batch without issuing further requests")
        calls.removeAll()
        dialog.associations.resolve = { $0 == "svg" ? .xml : .data }
        check(run()?.failed.count == types.count && calls.isEmpty, "SVG must not take over generic XML")
        dialog.associations.resolve = { _ in .data }
        check(run()?.failed.count == types.count && calls.isEmpty, "never assign a non-text type")
    }
}
