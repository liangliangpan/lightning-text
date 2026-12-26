import AppKit

enum PluginWebLink {
    static func parse(_ raw: String) -> URL? {
        guard raw.utf8.count <= 8192, !raw.contains("\\"),
              raw.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", url.host?.isEmpty == false,
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    // Use the HTTPS handler even for AI Hub's separate local HTML preview.
    static var openInBrowser: (URL, @escaping (Bool) -> Void) -> Void = { url, completion in
        let workspace = NSWorkspace.shared
        guard let scheme = URL(string: "https://example.com/"),
              let browser = workspace.urlForApplication(toOpen: scheme) else { completion(false); return }
        workspace.open([url], withApplicationAt: browser, configuration: .init()) { _, error in
            DispatchQueue.main.async { completion(error == nil) }
        }
    }

    static func request(_ url: URL, from plugin: InstalledPlugin, in window: NSWindow,
                        isCurrent: @escaping () -> Bool, completion: @escaping (String?) -> Void) {
        func open() {
            guard isCurrent() else { completion("CANCELLED"); return }
            openInBrowser(url) { completion($0 ? nil : "OPEN_FAILED") }
        }
        if plugin.isBuiltIn { open(); return }
        guard window.attachedSheet == nil else { completion("BUSY"); return }

        // A third-party plug-in can put selection or file data in a URL even
        // without an HTTP grant. Show the complete destination before handoff.
        let alert = NSAlert()
        alert.messageText = T("Open link in the default browser?", "在默认浏览器中打开链接？")
        alert.informativeText = "\(plugin.title) (\(plugin.id))\n" +
            T("Check the address for private information.", "请检查网址中是否含有隐私信息。")
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 380, height: 88))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let address = NSTextView(frame: NSRect(origin: .zero, size: scroll.contentSize))
        address.isEditable = false
        address.isRichText = false
        address.font = .systemFont(ofSize: 13)
        address.textContainerInset = NSSize(width: 6, height: 5)
        address.string = url.absoluteString
        scroll.documentView = address
        alert.accessoryView = scroll
        alert.addButton(withTitle: T("Open", "打开")).keyEquivalent = ""
        alert.addButton(withTitle: T("Cancel", "取消")).keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { completion("CANCELLED"); return }
            open()
        }
    }
}
