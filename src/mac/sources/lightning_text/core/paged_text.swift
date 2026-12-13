import Foundation

/// Immutable byte slices share the disk snapshot. Only touched pages expand
/// into UTF-16. The small index also makes a background search snapshot cheap.
struct PagedText {
    private static let size = 16_384
    private struct Page {
        var start: Int
        var ascii: Data?
        var edited: [UInt16] = []
        var count: Int { ascii?.count ?? edited.count }
        func unit(_ i: Int) -> UInt16 {
            if let ascii { return UInt16(ascii[ascii.startIndex + i]) }
            return edited[i]
        }
        func slice(_ range: Range<Int>) -> [UInt16] {
            if let ascii { return ascii[(ascii.startIndex + range.lowerBound)..<(ascii.startIndex + range.upperBound)].map(UInt16.init) }
            return Array(edited[range])
        }
    }
    private var pages: [Page] = []
    private(set) var count: Int
    private(set) var isASCII = true

    init(ascii: Data) {
        count = ascii.count
        for i in stride(from: 0, to: count, by: Self.size) {
            let start = ascii.startIndex + i
            pages.append(Page(start: i, ascii: ascii[start..<min(ascii.endIndex, start + Self.size)]))
        }
    }

    private func page(at index: Int) -> Int {
        var lo = 0, hi = pages.count
        let guess = index / Self.size
        if guess < hi, pages[guess].start <= index, index < pages[guess].start + pages[guess].count { return guess }
        while lo + 1 < hi {
            let m = (lo + hi) / 2
            if pages[m].start <= index { lo = m } else { hi = m }
        }
        return lo
    }

    func unit(at index: Int) -> UInt16 {
        let p = pages[page(at: index)]
        return p.unit(index - p.start)
    }

    /// Bulk extraction preserves UTF-16 code units for undo, even when a
    /// replacement begins or ends inside a surrogate pair.
    func units(_ range: Range<Int>) -> [UInt16] {
        guard !range.isEmpty else { return [] }
        if range.count == 1 { return [unit(at: range.lowerBound)] }
        var result: [UInt16] = []
        result.reserveCapacity(range.count)
        for i in page(at: range.lowerBound)...page(at: range.upperBound - 1) {
            let p = pages[i]
            let start = max(0, range.lowerBound - p.start)
            let end = min(p.count, range.upperBound - p.start)
            if let bytes = p.ascii {
                bytes.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
                    for j in start..<end { result.append(UInt16(b[j])) }
                }
            } else {
                result.append(contentsOf: p.edited[start..<end])
            }
        }
        return result
    }

    /// Scan contiguous slices rather than looking up a page for each glyph.
    func simpleColumns(_ range: Range<Int>) -> Bool {
        guard !range.isEmpty else { return true }
        var offset = range.lowerBound
        var index = page(at: offset)
        while offset < range.upperBound {
            let p = pages[index]
            let start = offset - p.start
            let end = min(p.count, range.upperBound - p.start)
            if let bytes = p.ascii {
                if bytes.withUnsafeBytes({ (b: UnsafeRawBufferPointer) in
                    memchr(b.baseAddress!.advanced(by: start), 9, end - start) != nil
                }) { return false }
            } else if p.edited[start..<end].contains(where: { $0 == 9 || $0 > 127 }) {
                return false
            }
            offset += end - start
            index += 1
        }
        return true
    }

    func string(_ range: Range<Int>) -> String {
        guard !range.isEmpty else { return "" }
        let first = page(at: range.lowerBound)
        let p = pages[first]
        if range.upperBound <= p.start + p.count {
            let start = range.lowerBound - p.start
            if let ascii = p.ascii {
                let i = ascii.startIndex + start
                return String(decoding: ascii[i..<(i + range.count)], as: UTF8.self)
            }
            return String(decoding: p.edited[start..<(start + range.count)], as: UTF16.self)
        }
        var result = ""
        result.reserveCapacity(range.count)
        var pending: [UInt16] = []
        for i in first...page(at: range.upperBound - 1) {
            let p = pages[i]
            let start = max(0, range.lowerBound - p.start), end = min(p.count, range.upperBound - p.start)
            // Combine adjacent non-ASCII pages before decoding a split surrogate.
            if let bytes = p.ascii {
                if !pending.isEmpty {
                    result += String(decoding: pending, as: UTF16.self)
                    pending.removeAll(keepingCapacity: true)
                }
                result += String(decoding: bytes[(bytes.startIndex + start)..<(bytes.startIndex + end)], as: UTF8.self)
            } else {
                pending.append(contentsOf: p.edited[start..<end])
            }
        }
        return result + String(decoding: pending, as: UTF16.self)
    }

    mutating func replace(_ range: Range<Int>, with units: [UInt16]) {
        let a = page(at: range.lowerBound)
        let b = range.isEmpty ? a : page(at: range.upperBound - 1)
        let origin = pages.isEmpty ? 0 : pages[a].start
        let delta = units.count - range.count
        if isASCII && units.contains(where: { $0 >= 128 }) { isASCII = false }
        if !pages.isEmpty && a == b && pages[a].ascii == nil &&
            (1...Self.size * 2).contains(pages[a].count + delta) {
            pages[a].edited.replaceSubrange((range.lowerBound-origin)..<(range.upperBound-origin), with: units)
            if delta != 0 { for i in (a + 1)..<pages.count { pages[i].start += delta } }
        } else {
            var joined = pages.isEmpty ? [] : pages[a].slice(0..<(range.lowerBound-origin))
            joined.append(contentsOf: units)
            if !pages.isEmpty {
                joined += pages[b].slice((range.upperBound-pages[b].start)..<pages[b].count)
            }
            let replacements = stride(from: 0, to: joined.count, by: Self.size).map { i in
                Page(start: origin+i, edited: Array(joined[i..<min(i+Self.size, joined.count)]))
            }
            pages.replaceSubrange(a..<(pages.isEmpty ? 0 : b + 1), with: replacements)
            for i in (a + replacements.count)..<pages.count { pages[i].start += delta }
        }
        count += delta
    }
}
