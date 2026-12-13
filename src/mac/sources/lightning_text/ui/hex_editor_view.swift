import AppKit

/// A scrollable, fixed-width grid. Only the rows inside the dirty rect are drawn.
final class HexEditorView: NSView {
    let buffer: BinaryBuffer
    private let columns = 16
    private var font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    private var cell: CGFloat = 8
    private var rowHeight: CGFloat = 20
    private var dragStart: Int?
    private static let hex = (0...255).map { String(format: "%02X", $0) }
    private static let rawType = NSPasteboard.PasteboardType("com.local.lightningtext.bytes")
    var onChange: (() -> Void)?

    init(buffer: BinaryBuffer) {
        self.buffer = buffer
        super.init(frame: .zero)
        updateSize()
        NotificationCenter.default.addObserver(self, selector: #selector(settingsChanged), name: .lightningTextSettingsChanged, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }
    deinit { NotificationCenter.default.removeObserver(self) }
    @objc private func settingsChanged() {
        enclosingScrollView?.backgroundColor = Theme.shared.color("background")
        updateSize()
    }


    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }

    private var addressDigits: Int { max(8, String(buffer.data.count, radix: 16).count) }
    private var hexX: CGFloat { 18 + CGFloat(addressDigits + 3) * cell }
    private var asciiX: CGFloat { hexX + 51 * cell }
    private var rows: Int { buffer.data.count / columns + 1 }

    private func x(_ column: Int, ascii: Bool) -> CGFloat {
        if ascii { return asciiX + CGFloat(column) * cell }
        return hexX + CGFloat(column * 3 + column / 8) * cell
    }

    func updateSize() {
        let settings = SettingsStore.shared.settings
        font = settings.font.isFixedPitch ? settings.font : .monospacedSystemFont(ofSize: settings.fontSize, weight: .regular)
        cell = ("0" as NSString).size(withAttributes: [.font: font]).width
        rowHeight = ceil(font.ascender - font.descender + font.leading) + SettingsStore.shared.settings.linePadding * 2 + 6
        let viewport = enclosingScrollView?.contentSize ?? .zero
        let width = max(viewport.width, asciiX + 18 * cell)
        let height = max(viewport.height, CGFloat(rows + 1) * rowHeight + 8)
        if frame.size != NSSize(width: width, height: height) {
            setFrameSize(NSSize(width: width, height: height))
        }
        needsDisplay = true
    }

    func changed() {
        updateSize()
        let head = buffer.selection.head
        let rect = NSRect(x: x(head % columns, ascii: buffer.ascii) - cell,
                          y: CGFloat(head / columns + 1) * rowHeight,
                          width: cell * 4, height: rowHeight)
        scrollToVisible(rect)
        onChange?()
    }

    override func draw(_ dirtyRect: NSRect) {
        let theme = Theme.shared
        theme.color("background").setFill()
        dirtyRect.fill()
        func label(_ text: String, x: CGFloat, y: CGFloat, color: String) {
            (text as NSString).draw(at: NSPoint(x: x, y: y + 2),
                                    withAttributes: [.font: font, .foregroundColor: theme.color(color)])
        }
        theme.color("gutterDivider").setFill()
        for divider in [hexX - 1.5 * cell, asciiX - 1.5 * cell] {
            NSRect(x: divider, y: dirtyRect.minY, width: 1, height: dirtyRect.height).fill()
        }
        if dirtyRect.minY < rowHeight {
            label(Localizer.chinese ? "偏移" : "OFFSET", x: 18, y: 0, color: "storageType")
            for column in 0..<columns {
                label(Self.hex[column], x: x(column, ascii: false), y: 0, color: "storageType")
            }
            label("ASCII", x: asciiX, y: 0, color: "storageType")
        }

        let first = max(0, Int(dirtyRect.minY / rowHeight) - 1)
        let end = min(rows, Int(ceil(dirtyRect.maxY / rowHeight)))
        guard first < end else { return }
        let active = buffer.offset
        for row in first..<end {
            let y = CGFloat(row + 1) * rowHeight
            let start = row * columns
            let current = active / columns == row
            if current {
                theme.color("lineHighlight").setFill()
                NSRect(x: 0, y: y, width: bounds.width, height: rowHeight).fill()
            }
            label(String(format: "%0*llX", Int32(addressDigits), Int64(start)),
                  x: 18, y: y, color: current ? "foreground" : "gutterForeground")
            for column in 0..<columns {
                let index = start + column
                if index > buffer.data.count { break }
                let hx = x(column, ascii: false)
                let ax = x(column, ascii: true)
                if buffer.range.contains(index) || (index == active && buffer.selection.isEmpty) {
                    theme.color("selection").setFill()
                    NSRect(x: hx - 0.4 * cell, y: y, width: cell * 2.8, height: rowHeight).fill()
                    NSRect(x: ax, y: y, width: cell, height: rowHeight).fill()
                }
                if index == active && buffer.selection.isEmpty {
                    let caret = buffer.ascii ? ax : hx + (buffer.lowNibble ? cell : 0)
                    theme.color("caret").setFill()
                    NSRect(x: caret, y: y + rowHeight - 3, width: cell, height: 2).fill()
                }
                guard index < buffer.data.count else { break }
                let byte = buffer.data[index]
                let printable = (32...126).contains(byte)
                label(Self.hex[Int(byte)], x: hx, y: y, color: buffer.range.contains(index) ? "selectionForeground" : (byte == 0 ? "gutterForeground" : "foreground"))
                label(printable ? String(UnicodeScalar(byte)) : ".", x: ax, y: y,
                      color: buffer.range.contains(index) ? "selectionForeground" : (printable ? "string" : "gutterForeground"))
            }
        }
    }

    func pointForByte(_ offset: Int, ascii: Bool) -> NSPoint {
        NSPoint(x: x(offset % columns, ascii: ascii) + cell / 2,
                y: (CGFloat(offset / columns) + 1.5) * rowHeight)
    }

    private func hit(_ point: NSPoint, ascii: Bool) -> Int {
        let row = max(0, Int(point.y / rowHeight) - 1)
        var column = 0
        while column < columns - 1 && point.x >= x(column + 1, ascii: ascii) - (ascii ? 0 : cell / 2) {
            column += 1
        }
        return min(buffer.data.count, row * columns + column)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        guard point.y >= rowHeight else { return }
        buffer.ascii = point.x >= asciiX - cell
        let index = hit(point, ascii: buffer.ascii)
        if point.x < hexX - cell {
            let start = index / columns * columns
            buffer.select(Selection(start, start + columns))
        } else if event.clickCount > 1 {
            buffer.select(Selection(index, index + 1))
        } else {
            buffer.move(to: index, extend: event.modifierFlags.contains(.shift))
        }
        dragStart = buffer.selection.anchor
        changed()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        let index = hit(convert(event.locationInWindow, from: nil), ascii: buffer.ascii)
        buffer.select(index >= start ? Selection(start, index + 1) : Selection(start + 1, index))
        changed()
    }

    override func mouseUp(with event: NSEvent) { dragStart = nil }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags
        let head = buffer.selection.head
        let extend = flags.contains(.shift)
        let command = flags.contains(.command)
        let line = head / columns * columns
        let page = max(1, Int(visibleRect.height / rowHeight) - 1) * columns
        switch event.keyCode {
        case 48: buffer.ascii.toggle()
        case 53: buffer.select(.caret(head))
        case 51, 117: buffer.delete(backward: event.keyCode == 51)
        case 114: buffer.inserting.toggle()
        case 123, 124:
            let left = event.keyCode == 123
            let target: Int
            if command { target = left ? line : line + columns - 1 }
            else if !extend && !buffer.selection.isEmpty { target = left ? buffer.selection.start : buffer.selection.end }
            else { target = head + (left ? -1 : 1) }
            buffer.move(to: target, extend: extend)
        case 125, 126:
            let up = event.keyCode == 126
            let target = command ? (up ? 0 : buffer.data.count) : head + (up ? -columns : columns)
            buffer.move(to: target, extend: extend)
        case 115, 119: buffer.move(to: event.keyCode == 115 ? 0 : buffer.data.count, extend: extend)
        case 116, 121: buffer.move(to: head + (event.keyCode == 116 ? -page : page), extend: extend)
        default:
            guard !command, !flags.contains(.control), let text = event.characters,
                  text.utf8.count == 1, let byte = text.utf8.first, (32...126).contains(byte) else {
                super.keyDown(with: event)
                return
            }
            if buffer.ascii { buffer.write(Data([byte])) }
            else if let digit = UInt8(text, radix: 16) { buffer.typeHex(digit) }
            else { NSSound.beep(); return }
        }
        changed()
    }

    override func selectAll(_ sender: Any?) {
        buffer.select(Selection(0, buffer.data.count))
        changed()
    }

    @discardableResult
    func copyBytes(to board: NSPasteboard) -> Bool {
        guard !buffer.range.isEmpty else { return false }
        let bytes = buffer.data.subdata(in: buffer.range)
        let text = buffer.ascii && bytes.allSatisfy({ (32...126).contains($0) })
            ? String(decoding: bytes, as: UTF8.self)
            : bytes.map { Self.hex[Int($0)] }.joined(separator: " ")
        board.clearContents()
        guard board.setData(bytes, forType: Self.rawType) else { return false }
        board.setString(text, forType: .string)
        return true
    }

    func pasteBytes(from board: NSPasteboard) {
        let raw = board.data(forType: Self.rawType)
        let text = board.string(forType: .string) ?? ""
        guard let bytes = raw ?? BinaryBuffer.parse(text, ascii: buffer.ascii), !bytes.isEmpty else {
            NSSound.beep()
            return
        }
        buffer.write(bytes)
        changed()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        for (name, action) in [("Undo", #selector(MainWindowController.undo(_:))),
                               ("Redo", #selector(MainWindowController.redo(_:))),
                               ("Cut", #selector(MainWindowController.cut(_:))),
                               ("Copy", #selector(MainWindowController.copy(_:))),
                               ("Paste", #selector(MainWindowController.paste(_:))),
                               ("Select All", #selector(selectAll(_:))),
                               ("Find…", #selector(MainWindowController.showFind(_:))),
                               ("Go to Offset…", #selector(MainWindowController.showGotoLine(_:))),
                               ("Insert Mode", #selector(MainWindowController.toggleHexInsert(_:)))] {
            menu.addItem(withTitle: L(name), action: action, keyEquivalent: "")
        }
        return menu
    }
}
