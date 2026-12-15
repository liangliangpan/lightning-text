import AppKit
import CryptoKit

@MainActor
final class SSHFolder {
    let session: SSHSession
    let root: URL
    var title: String { "SSH · " + session.profile.label + " · " + (root.path == "/" ? "/" : root.lastPathComponent) }
    var children: [URL: [URL]] = [:]
    var expanded: Set<URL> = []
    var loading: Set<URL> = []
    var opening: Set<URL> = []
    var changing = false
    weak var owner: MainWindowController?

    init(_ session: SSHSession, root: URL, files: [URL], owner: MainWindowController) {
        self.session = session
        self.root = root
        self.owner = owner
        children[root] = files
        expanded.insert(root)
    }

    func contains(_ url: URL) -> Bool {
        url == root || (children[url.deletingLastPathComponent()]?.contains(url) == true)
    }
    func toggle(_ url: URL) {
        if expanded.contains(url) { expanded.remove(url) }
        else if children[url] == nil { refresh(url); return }
        else { expanded.insert(url) }
        owner?.sidebar.list.reloadSSH()
    }
    func refresh(_ url: URL) {
        guard loading.insert(url).inserted else { return }
        expanded.insert(url)
        owner?.sidebar.list.reloadSSH()
        session.submit({ try $0.list(url) }) { [weak self] result in
            guard let self, let owner = self.owner, owner.sshFolder === self else { return }
            self.loading.remove(url)
            do {
                let entries = try result.get()
                self.children[url] = entries
                let live = Set(entries)
                let removed = self.children.keys.filter { $0.deletingLastPathComponent() == url && $0 != url && !live.contains($0) }
                for folder in removed { self.forget(folder) }
            } catch {
                self.expanded.remove(url)
                owner.showToolError(error, title: self.title)
            }
            owner.sidebar.list.reloadSSH()
        }
    }
    func forget(_ url: URL) {
        guard url.hasDirectoryPath else { return }
        let prefix = url.absoluteString
        children = children.filter { !$0.key.absoluteString.hasPrefix(prefix) }
        expanded = expanded.filter { !$0.absoluteString.hasPrefix(prefix) }
    }
}

extension MainWindowController {
    @objc func openSSHFolder(_ sender: Any?) {
        guard connectingSSH == nil, checkRemoteSaves(tabs.map { $0.document }) else { return }
        let alert = NSAlert()
        alert.messageText = T("Open SSH Folder", "打开 SSH 远程文件夹")
        alert.informativeText = T("Use a trusted SSH host with a key or SSH Agent. Leave Port blank to use your SSH config.",
                                  "使用已信任的 SSH 主机和密钥或 SSH Agent。端口留空时使用 SSH 配置。")
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 362, height: 108))
        func field(_ label: String, _ hint: String, _ y: CGFloat) -> NSTextField {
            let caption = NSTextField(labelWithString: label)
            caption.frame = NSRect(x: 0, y: y + 4, width: 66, height: 18)
            let text = NSTextField(frame: NSRect(x: 68, y: y, width: 292, height: 25))
            text.placeholderString = hint
            text.setAccessibilityLabel(label)
            text.lineBreakMode = .byTruncatingMiddle
            box.addSubview(caption)
            box.addSubview(text)
            return text
        }
        let host = field(T("Host", "主机"), "user@host", 76)
        let port = field(T("Port", "端口"), T("SSH config or 22", "SSH 配置或 22"), 42)
        let path = field(T("Folder", "文件夹"), "~", 8)
        let profile = activeDocument.remote?.profile ?? sshFolder?.session.profile
        host.stringValue = profile?.host ?? ""
        port.stringValue = profile?.port ?? ""
        path.stringValue = activeDocument.remote?.url.deletingLastPathComponent().path ?? sshFolder?.root.path ?? ""
        alert.accessoryView = box
        alert.window.initialFirstResponder = host
        alert.addButton(withTitle: T("Connect", "连接"))
        alert.addButton(withTitle: L("Cancel"))
        while alert.runModal() == .alertFirstButtonReturn {
            do {
                let profile = try SSHProfile(host.stringValue.trimmingCharacters(in: .whitespaces),
                                             port: port.stringValue.trimmingCharacters(in: .whitespaces))
                connectSSH(SSHSession(profile), path: path.stringValue)
                return
            } catch { alert.informativeText = error.localizedDescription }
        }
    }

    func connectSSH(_ session: SSHSession, path: String) {
        let label = session.profile.label
        connectingSSH = session
        toolStatus(T("Connecting to \(label)…", "正在连接 \(label)…"))
        session.submit({ ssh -> (URL,[URL]) in
            let folder = path == "~" || path.isEmpty ? "." : path.hasPrefix("~/") ? String(path.dropFirst(2)) : path
            let resolved = try ssh.resolve(folder.isEmpty ? "." : folder)
            var components = URLComponents()
            components.scheme = "sftp"
            components.host = "remote"
            components.user = label
            components.path = resolved == "/" ? "/" : resolved + "/"
            guard let root = components.url else { throw CocoaError(.fileReadInvalidFileName) }
            return (root, try ssh.list(root))
        }) { [weak self] result in
            guard let self, self.connectingSSH === session else { session.disconnect(); return }
            self.connectingSSH = nil
            do {
                let (url, files) = try result.get()
                guard self.checkRemoteSaves(self.tabs.map { $0.document }) else { session.disconnect(); return }
                let restoreConsole = self.console?.isHidden == false
                self.disconnectSSH()
                let folder = SSHFolder(session, root: url, files: files, owner: self)
                self.sshFolder = folder
                self.consoleUsesSSH = true
                if restoreConsole && self.console?.isHidden == true { self.toggleConsole(nil) }
                else { self.syncConsole() }
                self.sidebar.list.ssh = folder
                self.projectSearch?.sshLabel = label
                self.updateGitSidebar(refresh: false)
                self.showFilesPanel(nil)
                self.sidebar.list.scrollToVisible(NSRect(x: 0, y: 0, width: 1, height: 1))
                self.toolStatus("SSH  ·  " + label + ":" + url.path)
            } catch {
                session.disconnect()
                self.updateStatusBar()
                self.showToolError(error, title: "SSH · " + label)
            }
        }
    }

    func disconnectSSH() {
        connectingSSH?.disconnect()
        connectingSSH = nil
        guard let folder = sshFolder else { return }
        for case let view as LogWindow in Array(dataWindows.values) where view.ssh === folder.session { view.close() }
        consoleUsesSSH = false
        upload?.cancel()
        folder.session.disconnect()
        sshFolder = nil
        sidebar.list.ssh = nil
        projectSearch?.sshLabel = tabs.isEmpty ? nil : activeDocument.remote?.profile.label
        if !tabs.isEmpty { updateGitSidebar(refresh: false) }
        updateStatusBar()
    }

    func remoteAction(_ action: SidebarAction, at url: URL) {
        guard let folder = sshFolder, folder.contains(url) else { return }
        switch action {
        case .upload:
            let picker = NSOpenPanel()
            picker.title = T("Upload Folder", "上传本地文件夹")
            picker.canChooseDirectories = true
            picker.canChooseFiles = false
            picker.allowsMultipleSelection = false
            picker.prompt = T("Upload", "上传")
            picker.message = folder.session.profile.label + ":" + url.path + "\n" +
                T("Includes hidden files. Links are skipped. Existing folders won’t be overwritten.",
                  "包含隐藏文件，跳过符号链接。不会覆盖同名目录。")
            if picker.runModal() == .OK, let source = picker.url, sshFolder === folder {
                uploadFolder(source, to: url, folder: folder)
            }
        case .disconnect:
            if checkRemoteSaves(tabs.map { $0.document }), console?.disconnect(folder.session.profile) != false { disconnectSSH() }
        case .refresh: folder.refresh(url)
        case .open: openRemote(url, in: folder)
        case .monitorTail: monitorTail(url, ssh: folder.session)
        case .copyPath:
            pasteboard.clearContents()
            pasteboard.setString(url.path, forType: .string)
        case .changeName(let name): changeRemote(url, name: name, create: false, directory: url.hasDirectoryPath)
        case .newFile, .newFolder:
            let directory: Bool
            if case .newFolder = action { directory = true } else { directory = false }
            let alert = NSAlert()
            alert.messageText = directory ? T("New Folder", "新建文件夹") : T("New File", "新建文件")
            alert.informativeText = folder.session.profile.label + ":" + url.path
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
            field.placeholderString = directory ? "folder" : "file.txt"
            alert.accessoryView = field
            alert.window.initialFirstResponder = field
            alert.addButton(withTitle: T("Create", "创建"))
            alert.addButton(withTitle: L("Cancel"))
            if alert.runModal() == .alertFirstButtonReturn {
                changeRemote(url, name: field.stringValue, create: true, directory: directory)
            }
        case .trash:
            guard url != folder.root else { return }
            let alert = NSAlert()
            alert.messageText = T("Permanently delete on server?", "从服务器永久删除？")
            alert.informativeText = folder.session.profile.label + ":" + url.path + "\n" +
                T("This cannot be undone. Folders must be empty.", "无法撤销。仅可删除空文件夹。")
            alert.addButton(withTitle: L("Cancel"))
            alert.addButton(withTitle: T("Delete", "删除")).hasDestructiveAction = true
            if alert.runModal() == .alertSecondButtonReturn {
                changeRemote(url, name: nil, create: false, directory: url.hasDirectoryPath)
            }
        default: break
        }
    }

    func changeRemote(_ url: URL, name: String?, create: Bool, directory: Bool) {
        guard let folder = sshFolder, folder.contains(url), create || url != folder.root else { return }
        guard !folder.changing, folder.loading.isEmpty, folder.opening.isEmpty else { NSSound.beep(); return }
        if !create && directory && upload != nil {
            toolStatus(T("Wait for the upload to finish before moving folders.", "上传结束后才可更改目录位置。"))
            return
        }
        let parent = create ? url : url.deletingLastPathComponent()
        if let name, !SFTP.validName(name) {
            showToolError(CocoaError(.fileWriteInvalidFileName), title: folder.title)
            return
        }
        let target = name.map { parent.appendingPathComponent($0, isDirectory: directory) }
        if target == url { return }
        func affected(_ item: URL?) -> Bool {
            guard let item else { return false }
            return item == url || (url.hasDirectoryPath && item.absoluteString.hasPrefix(url.absoluteString))
        }
        if !create && (tabs.contains { affected($0.document.remote?.url) } ||
                       dataWindows.values.contains { affected(($0 as? LogWindow)?.tailURL) }) {
            showToolError(FileActionError(T("Close affected files and monitors before renaming or deleting.",
                                            "重命名或删除前，请先关闭相关文件和监控窗口。")), title: folder.title)
            return
        }
        folder.changing = true
        folder.session.submit({ ssh in
            if let target {
                if create { try ssh.create(target) }
                else { try ssh.rename(url, to: target) }
            } else { try ssh.remove(url) }
        }) { [weak self, weak folder] result in
            guard let self, let folder, self.sshFolder === folder else { return }
            folder.changing = false
            if case .failure(let error) = result { self.showToolError(error, title: folder.title); return }
            if !create { folder.forget(url) }
            folder.refresh(parent)
            if create, let target, !directory { self.openRemote(target, in: folder) }
        }
    }
}

extension MainWindowController {
    func openRemote(_ url: URL, in folder: SSHFolder) {
        guard !url.hasDirectoryPath, !folder.changing, folder.opening.insert(url).inserted else { return }
        if let i = tabs.firstIndex(where: { $0.document.remote?.url == url }) {
            folder.opening.remove(url)
            selectTab(at: i)
            return
        }
        let profile = folder.session.profile
        toolStatus(T("Reading \(url.lastPathComponent)…", "正在读取 \(url.lastPathComponent)…"))
        folder.session.submit({ ssh -> Document in
            let data = try ssh.load(url)
            guard let doc = Document.decode(data, url: nil) else {
                throw FileActionError(T("Only text files can be edited over SSH.", "仅支持通过 SSH 编辑文本文件。"))
            }
            doc.remote = RemoteFile(profile: profile, url: url, digest: Data(SHA256.hash(data: data)))
            return doc
        }) { [weak self, weak folder] result in
            guard let self, let folder, self.sshFolder === folder else { return }
            folder.opening.remove(url)
            self.updateStatusBar()
            do {
                let doc = try result.get()
                doc.syntax = SyntaxRegistry.syntax(forURL: url)
                self.insertTab(EditorTab(document: doc, host: self), at: self.tabs.count)
            } catch {
                if (error as? FileActionError)?.errorDescription == SFTP.tooLarge.errorDescription {
                    let alert = NSAlert()
                    alert.messageText = url.lastPathComponent
                    alert.informativeText = error.localizedDescription
                    alert.addButton(withTitle: T("Monitor from End", "从尾部监控"))
                    alert.addButton(withTitle: L("Cancel"))
                    if alert.runModal() == .alertFirstButtonReturn { self.monitorTail(url, ssh: folder.session) }
                } else { self.showToolError(error, title: folder.title) }
            }
        }
    }

    // Save a specific text revision. New edits start a separate undo group.
    func saveRemoteSnapshot(_ doc: Document, file: RemoteFile, session: SSHSession) {
        if doc.savingRemote { doc.saveAgain = true; return }
        guard doc.isDirty else { return }
        do {
            let bytes = try doc.encodedText()
            doc.endUndoGroup()
            let revision = doc.undo.revision, mode = doc.modeID
            doc.savingRemote = true
            updateStatusBar()
            session.submit({ client -> Data in
                try client.save(bytes, to: file.url, expecting: file.digest)
                return Data(SHA256.hash(data: bytes))
            }) { [weak self] outcome in
                doc.savingRemote = false
                let again = doc.saveAgain
                doc.saveAgain = false
                guard let self, doc.remote?.url == file.url else { return }
                do {
                    doc.remote?.digest = try outcome.get()
                    doc.markRemoteSnapshot(bytes, revision: revision, mode: mode)
                    self.refreshChrome()
                    self.checkpointNow()
                    if again, doc.isDirty, let next = doc.remote, self.sshFolder?.session === session,
                       doc.binary == nil, doc.richText == nil {
                        self.saveRemoteSnapshot(doc, file: next, session: session)
                    }
                } catch {
                    self.refreshChrome()
                    self.showToolError(error, title: file.title)
                }
            }
        } catch { showToolError(error, title: file.title) }
    }

    func checkRemoteSaves(_ documents: [Document]) -> Bool {
        guard let saving = documents.first(where: { $0.savingRemote }) else { return true }
        toolStatus(T("Wait for the SSH save to finish", "请等待 SSH 保存完成") + " · " + saving.displayName)
        NSSound.beep()
        return false
    }

    // Save All and the close confirmation both need the real write result.
    // Pump a modal panel during transfer, keeping the buffer fixed until commit.
    func saveRemote(_ document: Document, file: RemoteFile, checkpoint: Bool) -> Bool {
        guard let session = sshFolder?.session, session.profile == file.profile else {
            showToolError(FileActionError(T("Reconnect to \(file.profile.label) using File → Open SSH Folder, or save a local copy with Save As.",
                                            "通过“文件 → 打开 SSH 远程文件夹”重新连接 \(file.profile.label)，或另存本地副本。")), title: file.title)
            return false
        }
        guard document.isDirty else { return true }
        do {
            let bytes = try document.binary?.data ?? document.encodedText()
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 370, height: 72),
                                styleMask: [.titled], backing: .buffered, defer: false)
            panel.title = T("Saving to \(file.profile.label)…", "正在保存到 \(file.profile.label)…")
            let label = NSTextField(labelWithString: file.url.path)
            label.lineBreakMode = .byTruncatingMiddle
            label.frame = NSRect(x: 22, y: 37, width: 326, height: 19)
            let bar = NSProgressIndicator(frame: NSRect(x: 22, y: 15, width: 326, height: 14))
            bar.isIndeterminate = true
            panel.contentView?.addSubview(label)
            panel.contentView?.addSubview(bar)
            panel.center()
            bar.startAnimation(nil)
            var outcome: Result<SHA256.Digest,Error>?
            session.submit({ ssh in
                try ssh.save(bytes, to: file.url, expecting: file.digest)
                return SHA256.hash(data: bytes)
            }) { result in
                outcome = result
                if NSApp.modalWindow === panel { NSApp.stopModal() }
            }
            NSApp.runModal(for: panel)
            panel.orderOut(nil)
            guard let outcome else { return false }
            document.remote?.digest = Data(try outcome.get())
            document.markRemoteSaved(bytes)
            refreshChrome()
            if checkpoint { checkpointNow() }
            return true
        } catch {
            showToolError(error, title: file.title)
            return false
        }
    }
}

extension MainWindowController {
    @objc func cancelUpload() {
        guard let upload else { return }
        upload.cancel()
        statusBar.showUpload(T("Cancelling and cleaning up…", "正在取消并清理…"))
        statusBar.cancelUploadButton?.isEnabled = false
    }

    func uploadFolder(_ source: URL, to parent: URL, folder: SSHFolder) {
        guard upload == nil, sshFolder === folder, parent.hasDirectoryPath, folder.contains(parent) else { return }
        let transfer = FolderUpload()
        upload = transfer
        let session = folder.session
        let name = source.lastPathComponent
        statusBar.showUpload(T("Preparing upload…", "正在准备上传…") + "  " + name, target: self)
        let slot = DispatchSemaphore(value: 1)
        DispatchQueue.global(qos: .utility).async { [weak self, weak folder] in
            let result = Result {
                try transfer.run(source, into: parent, session: session) { progress in
                    guard slot.wait(timeout: .now()) == .success else { return }
                    DispatchQueue.main.async { [weak self] in
                        defer { slot.signal() }
                        guard let self, self.upload === transfer, !transfer.cancelled else { return }
                        let done = progress.completed, total = progress.files
                        let fraction = progress.bytes == 0 ? CGFloat(done)/CGFloat(max(1,total)) :
                            CGFloat(progress.sent)/CGFloat(progress.bytes)
                        let count = T("↑ \(done)/\(total) files", "↑ \(done)/\(total) 个文件")
                        let sent = ByteCountFormatter.string(fromByteCount: progress.sent, countStyle: .file)
                        let size = ByteCountFormatter.string(fromByteCount: progress.bytes, countStyle: .file)
                        self.statusBar.showUpload(count + "   ·   " + sent + " / " + size + "   ·   " + name, fraction: fraction)
                    }
                }
            }
            DispatchQueue.main.async { [weak self, weak folder] in
                guard let self, self.upload === transfer else { return }
                self.upload = nil
                self.statusBar.showUpload(nil)
                switch result {
                case .success(let summary):
                    guard let folder, self.sshFolder === folder else { return }
                    folder.refresh(parent)
                    let bytes = ByteCountFormatter.string(fromByteCount: summary.sent, countStyle: .file)
                    var note = T("Uploaded \(summary.completed) files", "已上传 \(summary.completed) 个文件") + "  ·  " + bytes
                    if summary.skipped > 0 { note += T("  ·  \(summary.skipped) skipped", "  ·  跳过 \(summary.skipped) 项") }
                    self.toolStatus(note)
                case .failure(let error):
                    if error is CancellationError { self.toolStatus(T("Upload cancelled", "已取消上传")) }
                    else { self.showToolError(error, title: T("Could not upload ", "上传失败 ") + name) }
                }
            }
        }
    }
}
