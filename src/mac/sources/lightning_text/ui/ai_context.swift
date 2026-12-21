import AppKit
import ImageIO
import UniformTypeIdentifiers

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

    // A clicked local image outside the file browser's scope (or above its
    // transfer limit) gets a bounded, metadata-free rendition. Do not return
    // attachment text, original bytes or a file URL for arbitrary documents.
    static func imagePreview(_ url: URL) -> [String: String]? {
        guard let item = try? attachment(url), item["kind"] == "image",
              let data = item["data"], let type = item["mimeType"] else { return nil }
        return ["path": url.path, "image": "data:" + type + ";base64," + data]
    }

    // Only URLs returned by the native multi-file panel enter this path.
    // Keep image data out of SQLite and bound decoding work before opening it.
    static func attachments(_ urls: [URL], result: @escaping Result) {
        guard urls.count <= 8 else { result(nil, "ATTACHMENT_LIMIT"); return }
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                var files = [[String: String]](), images = 0, text = 0
                for url in urls {
                    let item = try autoreleasepool { try attachment(url) }
                    images += item["data"]?.utf8.count ?? 0
                    text += item["text"]?.utf8.count ?? 0
                    guard images <= 2 << 20 else { throw PluginFileError.tooLarge }
                    guard text <= 512 << 10 else { throw PluginFileError.tooLarge }
                    files.append(item)
                }
                DispatchQueue.main.async { result(["files": files], nil) }
            } catch {
                let code = error as? PluginFileError == .tooLarge ? "ATTACHMENT_LIMIT" : "READ_FAILED"
                DispatchQueue.main.async { result(nil, code) }
            }
        }
    }

    private static func attachment(_ url: URL) throws -> [String: String] {
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw PluginFileError.unavailable }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw PluginFileError.notFile }
        let name = url.lastPathComponent
        let type = UTType(filenameExtension: url.pathExtension)
        let picture = type?.conforms(to: .image) == true && type?.conforms(to: .svg) != true
        let maxBytes = picture ? 24 << 20 : limit
        let reference = ["name": name, "kind": "path", "text": "[Local file] " + url.path]
        guard info.st_size <= maxBytes else { return reference }
        let bytes = try file.read(upToCount: maxBytes + 1) ?? Data()
        guard bytes.count == info.st_size else { throw PluginFileError.unavailable }
        if picture, let source = CGImageSourceCreateWithData(bytes as CFData, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int,
           width > 0, height > 0, width <= 64_000_000 / height {
            var encoded: Data?, mime = "image/png"
            for edge in [1800, 1200, 800] {
                let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: edge]
                guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { break }
                let rep = NSBitmapImageRep(cgImage: image)
                if edge == 1800, let png = rep.representation(using: .png, properties: [:]), png.count <= 384 << 10 {
                    encoded = png
                    break
                }
                if let jpeg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.84]),
                   jpeg.count <= 768 << 10 {
                    encoded = jpeg
                    mime = "image/jpeg"
                    break
                }
            }
            guard let encoded else { return reference }
            return ["name": name, "kind": "image", "text": "[Local image] " + url.path,
                    "mimeType": mime, "data": encoded.base64EncodedString()]
        }
        guard bytes.count <= limit, let content = String(data: bytes, encoding: .utf8),
              !Document.hasBinaryControls(content) else { return reference }
        return ["name": name, "kind": "text", "text": "[File] \(name)\n\(content)"]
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
        if activeDocument.selections.items.contains(where: { !$0.isEmpty }) {
            let append = menu.addItem(withTitle: T("Append to shared scratchpad", "追加到共享便笺"),
                                      action: #selector(composeAI(_:)), keyEquivalent: "")
            append.tag = -1
            append.target = self
        }
    }

    // Accept only a new draft. Never pass the caller's dictionary on to the
    // private AI bridge, even for an already authorized plug-in.
    func composePluginDraft(_ options: [String: Any]) -> String? {
        guard Set(options.keys).isSubset(of: ["title", "text", "cwd", "harness", "model"]),
              let text = options["text"] as? String,
              let title = (options["title"] ?? "") as? String else { return "INVALID_REQUEST" }
        guard text.utf8.count <= 512 * 1024, title.utf8.count <= 512 else { return "REQUEST_TOO_LARGE" }
        guard text.rangeOfCharacter(from: .whitespacesAndNewlines.inverted) != nil,
              !text.contains("\0"),
              title.rangeOfCharacter(from: CharacterSet.controlCharacters.union(.newlines)) == nil
        else { return "INVALID_REQUEST" }
        var draft: [String: Any] = ["title": title.trimmingCharacters(in: .whitespaces), "text": text, "newChat": true]
        // Treat all three fields as untrusted suggestions. Only AI Hub knows
        // the selected host's catalog. Do not probe paths on the sender's Mac.
        for (key, limit) in [("cwd", 1024), ("harness", 64), ("model", 256)] {
            guard let raw = options[key] else { continue }
            guard let value = raw as? String, !value.isEmpty,
                  value.rangeOfCharacter(from: CharacterSet.controlCharacters.union(.newlines)) == nil
            else { return "INVALID_REQUEST" }
            guard value.utf8.count <= limit else { return "REQUEST_TOO_LARGE" }
            if key == "cwd" {
                guard value.hasPrefix("/"), !value.contains("//"),
                      !value.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
                else { return "INVALID_REQUEST" }
                draft[key] = value.count > 1 && value.hasSuffix("/") ? String(value.dropLast()) : value
            } else {
                guard value == value.trimmingCharacters(in: .whitespaces),
                      key != "harness" || value.utf8.allSatisfy({ (97...122).contains($0) ||
                          (48...57).contains($0) || $0 == 45 || $0 == 95 || $0 == 46 })
                else { return "INVALID_REQUEST" }
                draft[key] = value
            }
        }
        guard let hub = PluginLibrary.shared.enabled(PluginLibrary.aiID), hub.isAI, hub.canOpen
        else { return "AI_HUB_UNAVAILABLE" }
        guard aiPending == nil else { return "AI_BUSY" }
        aiPending = draft
        newPlugin(PluginLibrary.aiID)
        guard let editor = activeWebEditor, activeDocument.webDocument?.plugin.isAI == true else {
            aiPending = nil
            return "AI_HUB_UNAVAILABLE"
        }
        editor.aiEvent(["type": "compose"])
        return nil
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
        if sender.tag == -1 {
            guard selected, aiPending == nil else { NSSound.beep(); return }
            aiPending = ["text": text, "appendScratchpad": true]
        } else {
            aiPending = ["text": prefix + doc.displayName + "\n\n" + text, "current": sender.tag == 1]
        }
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
