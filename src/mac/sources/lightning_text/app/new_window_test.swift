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
            let screen = first.window!.screen!.visibleFrame
            let firstFrame = NSRect(x: screen.minX + 19, y: screen.minY + 23, width: 628, height: 411)
            first.window?.setFrame(firstFrame, display: false)
            try first.saveSession()
            let blank = MainWindowController()
            try blank.restoreSession(from: owner.primarySession)
            try check(blank.window?.frame == firstFrame && blank.activeDocument.url == nil, "restore empty editor frame")
            let sample = base.appendingPathComponent("example.txt")
            try "original".write(to: sample, atomically: true, encoding: .utf8)
            first.open(urls: [sample])
            try openWindow()
            try check(owner.editors.count == 2, "two editor windows")
            let second = owner.editors[1]
            let secondFrame = NSRect(x: screen.minX + 63, y: screen.minY + 76, width: 731, height: 512)
            second.window?.setFrame(secondFrame, display: false)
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
            let thirdFrame = NSRect(x: screen.minX + 40, y: screen.minY + 47, width: 675, height: 465)
            third.window?.setFrame(thirdFrame, display: false)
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
            try openWindow()
            let replacement = owner.editors[2]
            try check(replacement.window?.frame == thirdFrame && replacement.activeDocument.url == nil,
                      "reuse a closed window's frame without reopening its files")
            replacement.window?.performClose(nil)
            try check(owner.applicationShouldTerminate(app) == .terminateNow, "save all open windows")
            let files = owner.sessionFiles()
            try check(files.count == 2, "no recovery record for closed window")
            let sessions = try files.map(EditorSession.read(from:))
            try check(sessions[0].entries.last?.draft == nil &&
                      sessions[1].entries.last?.draft?.text == "draft:original", "separate worktree drafts")
            let relaunched = AppDelegate()
            guard let primary = relaunched.createEditor(restoring: files[0]),
                  let restored = relaunched.createEditor(restoring: files[1]) else { return 1 }
            try check(primary.window?.frame == firstFrame && restored.window?.frame == secondFrame,
                      "each restored window gets its own position and size instead of cascading")
            try check(restored.activeDocument.lineText(0) == "draft:original", "recover secondary draft")
            try restored.installSession(sessions[0], switching: true)
            try check(restored.window?.frame == secondFrame, "switching workspaces leaves the window in place")
            primary.window?.close()
            restored.window?.close()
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
