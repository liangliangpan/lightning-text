import AppKit

enum AIContext {
    typealias Result = ([String: Any]?, String?) -> Void
    static let limit = 480 * 1024

    static func text(_ document: Document, selection: Bool) -> String? {
        guard document.binary == nil, document.webDocument == nil, document.richText == nil else { return nil }
        let value: String
        if selection {
            let ranges = document.selections.items.filter { !$0.isEmpty }
            guard !ranges.isEmpty, ranges.reduce(0, { $0 + $1.length }) <= limit else { return nil }
            value = ranges.map { document.string(in: $0.start..<$0.end) }.joined(separator: "\n")
        } else {
            guard document.length > 0, document.length <= limit else { return nil }
            value = document.deferredDraft ?? document.string(in: 0..<document.length)
        }
        return value.utf8.count <= limit ? value : nil
    }

    /// Reuse the plug-in sandbox's descriptor-relative, no-symlink file access.
    static func read(path: String, in base: URL?, result: @escaping Result) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                guard !path.contains("\0"), !path.contains("://"), !path.hasPrefix("//") else { throw PluginFileError.denied }
                // Foundation can return /var for paths a harness spells /private/var.
                var location = path.hasPrefix("~/") ? (path as NSString).expandingTildeInPath : path
                if let base, base.path.hasPrefix("/var/"), location.hasPrefix("/private/var/") {
                    location.removeFirst("/private".count)
                }
                let url = URL(fileURLWithPath: location, isDirectory: false, relativeTo: base).absoluteURL.standardized
                let dir = base ?? url.deletingLastPathComponent()
                let prefix = dir.path == "/" ? "/" : dir.path + "/"
                guard url.path.hasPrefix(prefix) else { throw PluginFileError.denied }
                let relative = String(url.path.dropFirst(prefix.count))
                let root = try PluginFileRoot(dir)
                let max = base == nil ? limit : 1024 * 1024
                let query = try PluginFileQuery(["path": relative, "length": max + 1])
                let text = try root.read(query, bytes: false, cancelled: { false })
                guard text.utf8.count <= max else { throw PluginFileError.tooLarge }
                guard !Document.hasBinaryControls(text) else { throw PluginFileError.encoding }
                DispatchQueue.main.async {
                    result(["text": text, "path": url.path, "name": url.lastPathComponent,
                            "language": url.pathExtension.lowercased()], nil)
                }
            } catch {
                let code = (error as? PluginFileError)?.rawValue ?? "READ_FAILED"
                DispatchQueue.main.async { result(nil, code) }
            }
        }
    }

    static func git(_ base: URL, result: @escaping Result) {
        DispatchQueue.global(qos: .userInitiated).async {
            let task = Process(), output = Pipe()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            task.arguments = ["--no-pager", "-c", "core.fsmonitor=false", "-C", base.path, "diff",
                              "--no-ext-diff", "--no-textconv", "--ignore-submodules", "--no-color", "HEAD", "--"]
            task.standardInput = FileHandle.nullDevice
            task.standardOutput = output
            task.standardError = FileHandle.nullDevice
            do {
                try task.run()
                DispatchQueue.global().asyncAfter(deadline: .now() + 10) { if task.isRunning { task.terminate() } }
                let reader = output.fileHandleForReading
                var data = Data()
                while let part = try reader.read(upToCount: 32768), !part.isEmpty {
                    data.append(part)
                    if data.count > limit { try reader.close(); task.terminate(); throw PluginFileError.tooLarge }
                }
                task.waitUntilExit()
                guard task.terminationStatus == 0, !data.isEmpty else { throw PluginFileError.unavailable }
                let diff = String(decoding: data, as: UTF8.self)
                DispatchQueue.main.async { result(["name": "Git diff", "text": diff], nil) }
            } catch {
                let code = (error as? PluginFileError) == .tooLarge ? "FILE_TOO_LARGE" : "NO_GIT_DIFF"
                DispatchQueue.main.async { result(nil, code) }
            }
        }
    }
}

extension MainWindowController {
    func appendAIMenu(to menu: NSMenu) {
        guard PluginLibrary.shared.enabled(PluginLibrary.aiID)?.isAI == true, activeDocument.length > 0 else { return }
        let title = T("Send to AI", "发送到 AI")
        let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: title)
        item.submenu = submenu
        let actions = [T("New conversation", "新建对话"), T("Current conversation", "当前对话"),
                       T("Explain", "解释"), T("Optimize", "优化"), T("Translate", "翻译"),
                       T("Check for problems", "检查问题")]
        for (i, label) in actions.enumerated() {
            if i == 2 { submenu.addItem(.separator()) }
            let option = submenu.addItem(withTitle: label, action: #selector(composeAI(_:)), keyEquivalent: "")
            option.target = self
            option.tag = i
        }
    }

    @objc func composeAI(_ sender: NSMenuItem) {
        guard PluginLibrary.shared.enabled(PluginLibrary.aiID)?.isAI == true, isTextEditor else { return }
        let doc = activeDocument
        let selected = doc.selections.items.contains { !$0.isEmpty }
        guard let text = AIContext.text(doc, selection: selected) else {
            let alert = NSAlert()
            alert.messageText = T("Select a smaller excerpt to send to AI.", "请选择一段较短的文本发送到 AI。")
            if let window { alert.beginSheetModal(for: window) }
            return
        }
        let prefix = sender.tag > 1 ? sender.title + "\n\n" : ""
        aiPending = ["text": prefix + doc.displayName + "\n\n" + text, "current": sender.tag == 1]
        aiSource = doc
        newPlugin(PluginLibrary.aiID)
        activeWebEditor?.aiEvent(["type": "compose"])
    }

    func aiContext(source: String?, suggestion: String, result: AIContext.Result) {
        if source == "tabs" {
            var blocks = [String](), remaining = AIContext.limit
            for tab in tabs {
                let doc = tab.document
                guard doc.webDocument == nil, doc.binary == nil, doc.richText == nil, doc.length > 0 else { continue }
                guard doc.length <= remaining, let text = AIContext.text(doc, selection: false) else {
                    result(nil, "FILE_TOO_LARGE"); return
                }
                let block = doc.displayName + "\n" + text
                remaining -= block.utf8.count + 2
                guard remaining >= 0 else { result(nil, "FILE_TOO_LARGE"); return }
                blocks.append(block)
            }
            guard !blocks.isEmpty else { result(nil, "NO_DOCUMENT"); return }
            result(["name": T("Open tabs", "打开的标签页"), "text": blocks.joined(separator: "\n\n")], nil)
            return
        }
        guard let doc = aiSource, tabs.contains(where: { $0.document === doc }),
              source == "file" || source == "selection" || source == "diff" else { result(nil, "NO_DOCUMENT"); return }
        let useSelection = source == "selection" || (source == "diff" && doc.selections.items.contains { !$0.isEmpty })
        guard let value = AIContext.text(doc, selection: useSelection) else {
            result(nil, useSelection ? "NO_SELECTION" : "FILE_TOO_LARGE"); return
        }
        if source == "diff" {
            showAIComparison(original: DiffSnapshot(title: doc.displayName, detail: doc.url?.path ?? "",
                                                   text: value, mode: "Text"), suggestion: suggestion)
            result([:], nil)
        } else { result(["name": doc.displayName, "text": value], nil) }
    }
}
