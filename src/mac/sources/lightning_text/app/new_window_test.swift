import AppKit

enum NewWindowTest {
    static func run() -> Int32 {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.mainMenu = MainMenu.build(appName: "LightningText")
        SyntaxRegistry.register(DefaultSyntaxes.all)
        let manager = FileManager.default
        let base = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let owner = AppDelegate()
        owner.primarySession = base.appendingPathComponent("session.json")
        app.delegate = owner
        defer {
            app.delegate = nil
            for editor in owner.editors { editor.window?.close() }
            try? manager.removeItem(at: base)
        }
        var count = 0
        func check(_ ok: Bool, _ label: String) throws {
            guard ok else { throw FileActionError(label) }
            count += 1
        }
        func openWindow() throws {
            let action = #selector(NSApplication.newLightningWindow(_:))
            guard let file = app.mainMenu?.items.compactMap(\.submenu).first(where: { $0.title == "File" }),
                  let item = file.item(withTitle: "New Window") else { throw FileActionError("New Window is missing") }
            try check(item.action == action && item.keyEquivalent == "N" &&
                      item.keyEquivalentModifierMask.contains([.command, .shift]), "New Window shortcut")
            try check(app.sendAction(action, to: item.target, from: item), "dispatch new window")
        }
        do {
            try manager.createDirectory(at: base, withIntermediateDirectories: true)
            guard let first = owner.createEditor() else { return 1 }
            let sample = base.appendingPathComponent("example.txt")
            try "original".write(to: sample, atomically: true, encoding: .utf8)
            first.open(urls: [sample])
            try openWindow()
            try check(owner.editors.count == 2, "two editor windows")
            let second = owner.editors[1]
            try check(second.window !== first.window && first.window?.isVisible == true && second.window?.isVisible == true,
                      "both windows remain visible")
            try check(second.projectRoot == nil && second.activeDocument.url == nil && second.activeDocument.length == 0,
                      "blank independent window")
            second.open(urls: [sample])
            second.activeDocument.insertText("draft:")
            try check(!first.canCommitGitFile(sample).boolValue, "Git sees edits in other windows")
            try first.changeSidebarItem(.changeName("renamed.txt"), at: sample) { _, _ in false }
            try check(first.activeDocument.url == second.activeDocument.url &&
                      second.activeDocument.url?.lastPathComponent == "renamed.txt" && second.activeDocument.isDirty,
                      "renames update both windows")
            try check(first.activeDocument.lineText(0) == "original", "second window editing is independent")
            try openWindow()
            try check(owner.editors.count == 3, "third window")
            let third = owner.editors[2]
            let svg = base.appendingPathComponent("diagram.svg")
            let drawing = #"<svg xmlns="http://www.w3.org/2000/svg" width="32" height="16"/>"#
            try drawing.write(to: svg, atomically: true, encoding: .utf8)
            owner.application(app, openFiles: [svg.path])
            try check(third.activeDocument.url == svg && third.activeDocument.lineText(0) == drawing &&
                      second.activeDocument.isDirty, "Finder opens SVG as editable markup in the focused window")
            try third.saveSession()
            third.window?.performClose(nil)
            try check(owner.editors.count == 2 && first.window?.isVisible == true && second.window?.isVisible == true,
                      "close only the requested window")
            try check(owner.applicationShouldTerminate(app) == .terminateNow, "save all open windows")
            let files = owner.sessionFiles()
            try check(files.count == 2, "no recovery record for closed window")
            let sessions = try files.map(EditorSession.read(from:))
            try check(sessions[0].entries.last?.draft == nil &&
                      sessions[1].entries.last?.draft?.text == "draft:original", "separate worktree drafts")
            let restored = MainWindowController()
            try restored.restoreSession(from: files[1])
            try check(restored.activeDocument.lineText(0) == "draft:original", "recover secondary draft")
            first.window?.performClose(nil)
            try check(owner.editors.count == 1 && owner.sessionFiles() == [files[1]], "close primary without resurrecting it")
            try check(Localizer.translations["New Window"] == "新建窗口", "Chinese menu")
        } catch {
            print("new window FAIL after \(count): \(error.localizedDescription)")
            return 1
        }
        print("new window: \(count) passed")
        return 0
    }
}
