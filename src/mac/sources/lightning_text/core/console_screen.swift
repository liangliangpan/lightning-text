import Foundation
import Darwin

/// A bounded terminal grid. Ignore OSC/DCS payloads (including clipboard and
/// title requests). Only text, rendition, cursor and screen controls affect UI.
final class ConsoleScreen {
    struct Ink: Equatable {
        var fg = -1, bg = -1
        var bold = false, inverse = false
    }
    struct Cell {
        var text = " "
        var ink = Ink()
    }
    typealias Row = [Cell]
    private(set) var columns = 80, height = 20
    private(set) var lines: [Row] = [[]]
    private(set) var x = 0, y = 0
    private(set) var bracketedPaste = false, cursorVisible = true, applicationKeys = false
    private(set) var epoch = 0
    var firstVisibleRow: Int { top }
    private var saved = (0,0)
    // Only automatic wraps continue a diagnostic onto the next grid row.
    private(set) var continuation = [false]
    private var original: ([Row],Int,Int,[Bool])?
    private var ink = Ink()
    private enum Mode { case plain, escape, csi, payload, terminator, charset }
    private var mode = Mode.plain
    private var csi = [UInt8](), utf8 = [UInt8]()
    private var top: Int { max(0, lines.count - height) }
    private var last: Int { top + height - 1 }

    func resize(cols: Int, rows: Int) {
        columns = min(512,max(8,cols))
        height = min(160,max(2,rows))
        x = min(x,columns-1)
        y = max(top,y)
    }
    func clear() {
        epoch &+= 1
        lines = [[]]
        continuation = [false]
        x = 0; y = 0
    }
    private func addRow() {
        lines.append([])
        continuation.append(false)
        if original != nil, lines.count > height { lines.removeFirst(); continuation.removeFirst(); y -= 1 }
        // Evict in batches. Cap both rows and the size of wide terminals.
        if lines.count > height + min(1500, 160_000/columns) {
            epoch &+= 1
            lines.removeFirst(128)
            continuation.removeFirst(128)
            y -= 128
        }
    }
    private func move(_ column: Int, _ row: Int) {
        x = max(0,min(column,columns-1))
        y = max(top,min(row,last))
        while lines.count <= y { addRow() }
    }
    private func advance(wrapped: Bool = false) {
        y += 1
        if y == lines.count { addRow() }
        continuation[y] = wrapped
    }

    func feed(_ data: Data) {
        for b in data {
            switch mode {
            case .plain:
                if b >= 128 {
                    if b >= 192 { utf8.removeAll(keepingCapacity: true) }
                    utf8.append(b)
                    let n = utf8[0] >= 240 ? 4 : (utf8[0] >= 224 ? 3 : 2)
                    if utf8.count >= n {
                        let s = String(decoding: utf8, as: UTF8.self)
                        if let scalar = s.unicodeScalars.first {
                            let w = wcwidth(wchar_t(scalar.value))
                            put(s, width: w < 0 ? (scalar.value >= 0x2e80 ? 2 : 1) : Int(w))
                        }
                        utf8.removeAll(keepingCapacity: true)
                    }
                    continue
                }
                if !utf8.isEmpty { utf8.removeAll(keepingCapacity: true); put("�", width: 1) }
                switch b {
                case 8: x = max(0,x-1)
                case 9: x = min(columns-1,8*(1+x/8))
                case 10...12: advance()
                case 13: x = 0
                case 27: mode = .escape
                case 32...126: put(String(Unicode.Scalar(b)), width: 1)
                default: break
                }
            case .escape:
                mode = .plain
                switch b {
                case 91: mode = .csi; csi.removeAll(keepingCapacity: true)
                case 93,80,94,95: mode = .payload
                case 40,41: mode = .charset
                case 55: saved = (x,y)
                case 56: move(saved.0,saved.1)
                case 68: advance()
                case 77: move(x,y-1)
                case 99: clear(); ink = Ink()
                default: break
                }
            case .charset: mode = .plain
            case .payload: if b == 7 { mode = .plain } else if b == 27 { mode = .terminator }
            case .terminator: mode = b == 92 ? .plain : .payload
            case .csi:
                if b >= 64 { control(b); mode = .plain }
                else if csi.count < 96 { csi.append(b) }
            }
        }
    }

    private func put(_ text: String, width: Int) {
        if width == 0 {
            let i = min(x,lines[y].count)-1
            if i >= 0 && lines[y][i].text.utf8.count < 32 { lines[y][i].text += text }
            return
        }
        if x + width > columns { x = 0; advance(wrapped: true) }
        while lines[y].count < x + width { lines[y].append(Cell()) }
        lines[y][x] = Cell(text: text, ink: ink)
        if width == 2 { lines[y][x+1] = Cell(text: "", ink: ink) }
        x += width
    }

    private func control(_ op: UInt8) {
        let privateMode = csi.first == 63
        let numbers = csi.dropFirst(privateMode ? 1 : 0).split(separator: 59, omittingEmptySubsequences: false)
            .map { min(65535, UInt16(String(decoding: $0, as: UTF8.self)) ?? 0) }.map(Int.init)
        let first = numbers.first ?? 0, n = max(first,1)
        if privateMode {
            guard op == 104 || op == 108 else { return }
            let enabled = op == 104
            for code in numbers {
                switch code {
                case 1: applicationKeys = enabled
                case 25: cursorVisible = enabled
                case 2004: bracketedPaste = enabled
                case 47,1047,1049:
                    if enabled && original == nil { original = (lines,x,y,continuation); clear() }
                    else if !enabled, let restore = original {
                        epoch &+= 1
                        original = nil
                        (lines,x,y,continuation) = restore
                        resize(cols: columns, rows: height)
                    }
                default: break
                }
            }
            return
        }
        switch op {
        case 65: move(x,y-n)
        case 66: move(x,y+n)
        case 67: move(x+n,y)
        case 68: move(x-n,y)
        case 69: move(0,y+n)
        case 70: move(0,y-n)
        case 71,96: move(n-1,y)
        case 100: move(x,top+n-1)
        case 72,102: move(numbers.count > 1 ? numbers[1]-1 : 0, top+n-1)
        case 74:
            if first >= 2 { clear() }
            else if first == 0 {
                erase(0)
                if y+1 < lines.count { for row in (y+1)..<lines.count { lines[row] = []; continuation[row] = false } }
            } else {
                erase(1)
                for row in top..<y { lines[row] = []; continuation[row] = false }
            }
        case 75: erase(first)
        case 80:
            if x < lines[y].count { lines[y].removeSubrange(x..<min(lines[y].count,x+n)) }
        case 64:
            if x < lines[y].count {
                lines[y].insert(contentsOf: repeatElement(Cell(),count:min(n,columns)), at: x)
                if lines[y].count > columns { lines[y].removeLast(lines[y].count-columns) }
            }
        case 88:
            if x < lines[y].count { for i in x..<min(lines[y].count,x+n) { lines[y][i] = Cell() } }
        case 109: style(numbers)
        case 115: saved = (x,y)
        case 117: move(saved.0,saved.1)
        default: break
        }
    }
    private func erase(_ how: Int) {
        switch how {
        case 0: if x < lines[y].count { lines[y].removeSubrange(x...) }
        case 1: for i in 0..<min(lines[y].count,x+1) { lines[y][i] = Cell() }
        case 2: lines[y] = []; continuation[y] = false
        default: break
        }
    }
    private func style(_ codes: [Int]) {
        var i = 0
        while i < codes.count {
            let code = codes[i]
            switch code {
            case 0: ink = Ink()
            case 1: ink.bold = true
            case 22: ink.bold = false
            case 7: ink.inverse = true
            case 27: ink.inverse = false
            case 30...37: ink.fg = code-30
            case 90...97: ink.fg = code-90+8
            case 40...47: ink.bg = code-40
            case 100...107: ink.bg = code-100+8
            case 39: ink.fg = -1
            case 49: ink.bg = -1
            case 38,48:
                if i+2 < codes.count && codes[i+1] == 5 {
                    if code == 38 { ink.fg = min(255,codes[i+2]) }
                    else { ink.bg = min(255,codes[i+2]) }
                    i += 2
                } else if i+4 < codes.count && codes[i+1] == 2 { i += 4 }
            default: break
            }
            i += 1
        }
    }
}
