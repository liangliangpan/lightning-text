import AppKit

struct Shortcut: Equatable {
    let key: String
    let modifiers: NSEvent.ModifierFlags
    static let mask: NSEvent.ModifierFlags = [.control,.option,.shift,.command]
    private static let glyphs: [(NSEvent.ModifierFlags, String)] = [(.control,"⌃"),(.option,"⌥"),(.shift,"⇧"),(.command,"⌘")]
    init(_ key: String, _ flags: NSEvent.ModifierFlags) {
        self.key = key
        modifiers = key.isEmpty ? [] : flags.intersection(Self.mask)
    }
    init(_ item: NSMenuItem) { self.init(item.keyEquivalent, item.keyEquivalentModifierMask) }
    init?(event: NSEvent) {
        guard let chars = event.charactersIgnoringModifiers, chars.count == 1 else { return nil }
        let flags = event.modifierFlags.intersection(Self.mask)
        self.init(flags.contains(.shift) ? chars.uppercased() : chars.lowercased(), flags)
        if !valid { return nil }
    }
    private var valid: Bool {
        guard key.unicodeScalars.count == 1, let c = key.unicodeScalars.first else { return false }
        if (NSF1FunctionKey...NSF20FunctionKey).contains(Int(c.value)) { return true }
        return !modifiers.intersection([.command, .control]).isEmpty &&
            (c.value >= 32 || ["\t","\r"].contains(key)) && key != "\u{7f}"
    }
    init?(stored: String) {
        if stored.isEmpty { self.init("", []); return }
        var tail = stored[...], flags: NSEvent.ModifierFlags = []
        for (flag, symbol) in Self.glyphs where tail.hasPrefix(symbol) {
            flags.insert(flag)
            tail.removeFirst()
        }
        self.init(String(tail), flags)
        if !valid { return nil }
    }
    private var prefix: String { Self.glyphs.compactMap { modifiers.contains($0.0) ? $0.1 : nil }.joined() }
    var stored: String { prefix + key }
    var display: String {
        let aliases = ["\t":"⇥","\r":"↩"," ":"Space","\u{f700}":"↑","\u{f701}":"↓","\u{f702}":"←","\u{f703}":"→"]
        if let c = key.unicodeScalars.first, (NSF1FunctionKey...NSF20FunctionKey).contains(Int(c.value)) {
            return prefix + "F\(Int(c.value) - NSF1FunctionKey + 1)"
        }
        return prefix + (aliases[key] ?? key.uppercased())
    }
    var reserved: Bool { ["⌘K","⌘B","⌘Q","⌘H","⌥⌘H","⌘Space","⌘⇥","⇧⌘⇥","⌃⌘Q","⌘\u{60}"].contains(display) }
}

// Capture defaults once per menu. Titles can change with state and language.
final class ShortcutMenu: NSMenu {
    struct Entry {
        let id: String
        let section: String
        let item: NSMenuItem
        let original: Shortcut
    }
    private func entries(_ menu: NSMenu) -> [Entry] {
        var list: [Entry] = []
        for item in menu.items {
            guard let id = item.identifier?.rawValue else { continue }
            if let sub = item.submenu {
                if sub !== NSApp.servicesMenu && id != "Open Recent" {
                    list += entries(sub)
                }
            } else if item.action != nil, !id.isEmpty, !(item.representedObject is TextCommandMenu),
                      item.action != #selector(NSApplication.terminate(_:)),
                      item.action != #selector(NSApplication.hide(_:)),
                      item.action != #selector(NSApplication.hideOtherApplications(_:)) {
                list.append(Entry(id: id, section: menu.title, item: item, original: Shortcut(item)))
            }
        }
        return list
    }
    lazy var commands = entries(self)
    func conflict(_ shortcut: Shortcut, except item: NSMenuItem) -> String? {
        guard !shortcut.key.isEmpty else { return nil }
        if shortcut.reserved { return T("System or editor shortcut", "系统或编辑器快捷键") }
        func find(_ menu: NSMenu) -> String? {
            for other in menu.items where other !== item {
                if !other.keyEquivalent.isEmpty, Shortcut(other).display == shortcut.display { return other.title }
                if let child = other.submenu, let title = find(child) { return title }
            }
            return nil
        }
        return find(self)
    }
    func apply(_ bindings: [String:String]) {
        // Free changed keys before assigning their replacements.
        for entry in commands {
            let value = bindings[entry.id].flatMap(Shortcut.init(stored:))
            entry.item.keyEquivalent = value == nil ? entry.original.key : ""
            entry.item.keyEquivalentModifierMask = entry.original.modifiers
        }
        for entry in commands {
            guard let raw = bindings[entry.id], let shortcut = Shortcut(stored: raw) else { continue }
            let binding = conflict(shortcut, except: entry.item) == nil ? shortcut : entry.original
            entry.item.keyEquivalent = binding.key
            entry.item.keyEquivalentModifierMask = binding.modifiers
        }
    }
}
