import AppKit

enum LargeLogOpen {
    case tail, normal, cancel

    static func shouldOffer(_ url: URL, size: Int) -> Bool {
        guard size > 512 * 1024 * 1024 else { return false }
        let name = url.lastPathComponent.lowercased()
        if name.hasSuffix(".log") { return true }
        guard let split = name.range(of: ".log.", options: .backwards) else { return false }
        let rotation = name[split.upperBound...]
        return rotation.first?.isNumber == true && rotation.allSatisfy { $0.isNumber || ".-_".contains($0) }
    }

    static func prompt(_ url: URL, size: Int) -> Self {
        let alert = NSAlert()
        let length = ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)
        alert.messageText = T("Large log file", "大型日志文件")
        alert.informativeText = url.lastPathComponent + "  ·  " + length + "\n\n" +
            T("Monitor the latest lines without loading the entire log. Opening normally may use substantial memory.",
              "从尾部监控只读取最近的记录。正常打开整个日志可能占用大量内存。")
        alert.addButton(withTitle: T("Monitor from End", "从尾部监控"))
        alert.addButton(withTitle: T("Open Normally", "正常打开"))
        alert.addButton(withTitle: L("Cancel")).keyEquivalent = "\u{1b}"
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .tail
        case .alertSecondButtonReturn: return .normal
        default: return .cancel
        }
    }
}

private enum PreparedData {
    case tree(JSONNode)
    case csv(CSVTable)
    case changes(StructuredFormat.Changes)
}

extension MainWindowController {
    var workspaces: SessionLibrary { SessionLibrary(folder: libraryRoot.appendingPathComponent("workspaces")) }
    var archives: SessionLibrary { SessionLibrary(folder: libraryRoot.appendingPathComponent("history")) }

    func canRun(_ tool: DataTool) -> Bool {
        if tool == .archive { return activeDocument.url == nil && activeDocument.needsRecovery }
        if !tool.needsText { return true }
        return isTextEditor && !toolBusy && (activeDocument.length > 0 || tool == .csv) &&
            !activeEditorForPreview.hasMarkedText()
    }
    @objc func performTool(_ sender: NSMenuItem) {
        if let value = sender.representedObject as? String, let tool = DataTool(rawValue: value) { runTool(tool) }
    }
    func runTool(_ tool: DataTool) {
        guard canRun(tool) else { NSSound.beep(); return }
        let title = L(tool.rawValue)
        switch tool {
        case .drafts: showDraftSearch()
        case .archive:
            do { toolStatus(T("Archived · ","已存入历史 · ") + (try archiveTemporary())) }
            catch { showToolError(error, title: title) }
        case .history, .switchSpace: showLibrary(tool)
        case .saveSpace:
            let initial = workspaces.uniqueName(projectRoot?.lastPathComponent ?? T("Workspace","工作区"))
            guard let name = SessionWindow.nameDialog(title: title, value: initial) else { return }
            do {
                try saveWorkspace(as: name)
                toolStatus(T("Workspace saved · ","已保存工作区 · ") + name)
            } catch { showToolError(error, title: title) }
        case .log: showLog(monitor: false)
        default: prepare(tool)
        }
    }

    @objc func monitorFileFromEnd(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.title = L("Monitor File from End…")
        panel.prompt = T("Monitor", "监控")
        panel.message = T("Choose a UTF-8 log. Only recent lines will be loaded.", "选择 UTF-8 日志，只读取末尾的记录。")
        panel.allowsMultipleSelection = true
        panel.directoryURL = projectRoot ?? activeDocument.url?.deletingLastPathComponent()
        if panel.runModal() == .OK {
            for url in panel.urls { monitorTail(url) }
        }
    }

    @discardableResult
    func monitorTail(_ url: URL, ssh: SSHSession? = nil) -> LogWindow {
        if let existing = dataWindows.values.compactMap({ $0 as? LogWindow }).first(where: { $0.tailURL == url }) {
            existing.window?.makeKeyAndOrderFront(nil)
            return existing
        }
        let view = LogWindow(tail: url, clipboard: pasteboard, owner: window, ssh: ssh)
        showDataWindow(view)
        return view
    }

    var activeLogMonitor: LogWindow? {
        dataWindows.values.compactMap { $0 as? LogWindow }.first {
            if let file = activeDocument.remote { return $0.tailURL == file.url && $0.ssh != nil }
            return $0.monitors(activeDocument.url)
        }
    }

    @objc func toggleLogMonitor(_ sender: Any?) {
        if let monitor = activeLogMonitor { monitor.close(); return }
        guard isTextEditor, !activeDocument.isDirty, activeDocument.encoding == .utf8 else { return }
        if let file = activeDocument.remote, let folder = sshFolder, folder.session.profile == file.profile {
            monitorTail(file.url, ssh: folder.session)
            return
        }
        guard activeDocument.url != nil else { return }
        showLog(monitor: true)
    }

    private func showLog(monitor: Bool) {
        let doc = activeDocument
        let id = UUID(), url = doc.url
        let view = LogWindow(doc: doc, clipboard: pasteboard, owner: window, monitor: monitor)
        view.followChanged = { [weak self] on in self?.followLog(id, url: on ? url : nil) }
        if monitor { followLog(id, url: url) }
        view.jump = { [weak self, weak doc, weak view] line in
            guard let self, let index = self.tabs.firstIndex(where: { $0.document === doc || (url != nil && $0.document.url == url) }) else { return }
            self.selectTab(at: index)
            self.window?.makeKeyAndOrderFront(nil)
            self.jumpToLogLine(line, live: view?.monitoring == true)
        }
        showDataWindow(view, id: id)
    }

    private func prepare(_ tool: DataTool) {
        let doc = activeDocument
        let selections = doc.selections, generation = doc.generation, mode = doc.modeID
        let indent = SettingsStore.shared.settings.indentUnit
        let buffer = doc.buffer
        let tsv = doc.url?.pathExtension.lowercased() == "tsv"
        let title = L(tool.rawValue).replacingOccurrences(of: "…", with: "") + " — " + doc.tabTitle
        let work = {
            Result<PreparedData, Error> {
                switch tool {
                case .tree:
                    let s = selections.primary
                    let range = s.isEmpty ? 0..<buffer.count : s.start..<s.end
                    return .tree(try JSONNode.parse(buffer.substring(range)))
                case .csv: return .csv(try CSVTable(buffer.substring(0..<buffer.count), delimiter: tsv ? "\t" : ","))
                default: return .changes(try tool.changes(buffer: buffer, selections: selections, indent: indent))
                }
            }
        }
        let done = { [weak self, weak doc] (result: Result<PreparedData,Error>) in
            guard let self else { return }
            self.toolBusy = false
            self.updateStatusBar()
            guard let doc, self.activeDocument === doc, doc.generation == generation, doc.modeID == mode,
                  doc.selections.items == selections.items, self.isTextEditor, !self.activeEditorForPreview.hasMarkedText() else { return }
            do {
                switch try result.get() {
                case .tree(let root):
                    self.showDataWindow(TreeWindow(title: title, root: root, clipboard: self.pasteboard, owner: self.window))
                case .csv(let model):
                    let panel = CSVWindow(title: title, model: model, clipboard: self.pasteboard, owner: self.window)
                    panel.apply = { [weak self, weak doc] text in
                        guard let self, let doc, doc.generation == generation, doc.modeID == mode,
                              let i = self.tabs.firstIndex(where: { $0.document === doc }),
                              !self.tabs[i].editor.hasMarkedText() else { return false }
                        self.selectTab(at: i)
                        guard self.isTextEditor, self.activeDocument === doc else { return false }
                        if !doc.string(in: 0..<doc.length).utf8.elementsEqual(text.utf8) {
                            doc.perform([.init(range: 0..<doc.length, units: Array(text.utf16))])
                            self.activeEditorForPreview.afterEdit()
                        }
                        return true
                    }
                    self.showDataWindow(panel)
                case .changes(let changes):
                    // Pasted SQL may already be formatted. Refresh its syntax
                    // without reporting a text edit or moving the caret.
                    if tool == .sql && doc.canInferSyntax {
                        doc.syntax = SyntaxRegistry.syntax(named: "SQL")
                        self.activeEditorForPreview.syntaxDidChange()
                        if changes.edits.isEmpty { self.updateStatusBar() }
                    }
                    guard !changes.edits.isEmpty else { return }
                    doc.perform(changes.edits, selectionAfter: changes.selections)
                    self.window?.makeFirstResponder(self.activeEditorForPreview)
                    self.activeEditorForPreview.afterEdit()
                }
            } catch let error as StructuredFormat.Failure {
                self.toolStatus("JSON · \(error.reason) (\(error.offset + 1))")
                NSSound.beep()
            } catch {
                self.toolStatus(error.localizedDescription)
                NSSound.beep()
            }
        }
        if buffer.count < 65536 { done(work()) }
        else {
            toolBusy = true
            toolStatus(title + "…")
            DispatchQueue.global(qos: .userInitiated).async {
                let result = work()
                DispatchQueue.main.async { done(result) }
            }
        }
    }

    func showDataWindow(_ inspector: DataWindow, id: UUID = UUID()) {
        dataWindows[id] = inspector
        inspector.onClose = { [weak self] in self?.dataWindows[id] = nil }
        inspector.showWindow(nil)
        inspector.window?.makeKeyAndOrderFront(nil)
    }

    func archiveTemporary() throws -> String {
        guard let tab = tabs.first(where: { $0.document === activeDocument }), tab.document.url == nil else { throw CocoaError(.fileWriteUnknown) }
        try tab.webEditor?.flush()
        let session = try EditorSession(tabs: [tab], activeIndex: 0, root: nil)
        guard session.entries.first?.draft != nil else { throw CocoaError(.fileWriteUnknown) }
        let name = archives.uniqueName(tab.document.tabTitle)
        try archives.save(session, as: name)
        return name
    }

    func reopenArchive(_ name: String) throws {
        let saved = try EditorSession.read(from: archives.file(name))
        guard let entry = saved.entries.first, entry.path == nil, entry.draft != nil, let tab = try entry.makeTab(host: self)
        else { throw CocoaError(.fileReadCorruptFile) }
        insertTab(tab, at: tabs.count)
    }

    private func workspaceSnapshot() throws -> EditorSession {
        for tab in tabs { try tab.webEditor?.flush() }
        return try snapshot()
    }

    func saveWorkspace(as name: String) throws {
        var session = try workspaceSnapshot()
        session.workspace = name
        try workspaces.save(session, as: name)
        workspaceName = name
        checkpointNow()
    }

    func switchWorkspace(to name: String) throws {
        if name == workspaceName { return }
        guard canLeaveTables() else { throw CocoaError(.userCancelled) }
        var incoming = try EditorSession.read(from: workspaces.file(name))
        incoming.workspace = name
        var outgoing = try workspaceSnapshot()
        if workspaceName != nil || !outgoing.entries.isEmpty || outgoing.projectRoot != nil {
            let previous = workspaceName ?? workspaces.uniqueName(T("Previous Workspace","上个工作区"))
            outgoing.workspace = previous
            try workspaces.save(outgoing, as: previous, replace: workspaceName != nil)
            workspaceName = previous
        }
        try installSession(incoming, switching: true)
        checkpointNow()
        toolStatus(T("Workspace · ","工作区 · ") + name)
    }

    func canLeaveTables() -> Bool {
        guard checkRemoteSaves(tabs.map { $0.document }) else { return false }
        if let upload {
            let alert = NSAlert()
            alert.messageText = T("Folder upload in progress", "正在上传文件夹")
            alert.informativeText = T("Keep this window open until the transfer or cancellation finishes so the server can be cleaned up.",
                                      "为便于清理服务器上的临时文件，请在上传完成或取消生效后再关闭窗口。")
            alert.addButton(withTitle: L("OK"))
            if !upload.cancelled { alert.addButton(withTitle: T("Cancel Upload", "取消上传")) }
            if alert.runModal() == .alertSecondButtonReturn { cancelUpload() }
            return self.upload == nil
        }
        for case let csv as CSVWindow in dataWindows.values {
            guard let panel = csv.window, csv.windowShouldClose(panel) else { return false }
        }
        return true
    }

    private func showLibrary(_ tool: DataTool) {
        let spaces = tool == .switchSpace
        let panel = SessionWindow(title: L(tool.rawValue), library: spaces ? workspaces : archives, owner: window)
        panel.open = { [weak self] name in
            if spaces { try self?.switchWorkspace(to: name) }
            else { try self?.reopenArchive(name) }
        }
        if spaces {
            panel.changed = { [weak self] name, replacement in
                guard self?.workspaceName == name else { return }
                self?.workspaceName = replacement
                self?.checkpointNow()
            }
        }
        showDataWindow(panel)
    }
}
