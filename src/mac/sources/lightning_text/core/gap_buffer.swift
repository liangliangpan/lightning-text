import Foundation

/// UTF-16 offsets match AppKit and Core Text. Ordinary documents use a
/// movable gap. Large ASCII files keep immutable byte pages until edited.
struct GapBuffer {
    private var pages: PagedText?
    var compactASCII: Bool { pages?.isASCII == true }
    init(ascii: Data) {
        self.init()
        pages = PagedText(ascii: ascii)
    }
    private var storage: [UInt16]
    private var gapStart: Int
    private var gapEnd: Int

    init() {
        storage = []
        gapStart = 0
        gapEnd = 0
    }

    init(units: [UInt16]) {
        storage = units
        gapStart = units.count
        gapEnd = units.count
    }

    init(string: String) {
        self.init(units: Array(string.utf16))
    }

    var count: Int { pages?.count ?? (storage.count - (gapEnd - gapStart)) }

    var units: [UInt16] {
        if let pages { return pages.units(0..<pages.count) }
        if gapStart == gapEnd { return storage }
        var out = [UInt16]()
        out.reserveCapacity(count)
        out.append(contentsOf: storage[0..<gapStart])
        if gapEnd < storage.count {
            out.append(contentsOf: storage[gapEnd..<storage.count])
        }
        return out
    }

    func simpleColumns(_ range: Range<Int>) -> Bool {
        if let pages { return pages.simpleColumns(range) }
        for index in range {
            let value = unit(at: index)
            if value == 9 || value > 127 { return false }
        }
        return true
    }

    func unit(at index: Int) -> UInt16 {
        if let pages { return pages.unit(at: index) }
        if index < gapStart { return storage[index] }
        return storage[gapEnd + (index - gapStart)]
    }

    mutating func insert(_ newUnits: [UInt16], at index: Int) {
        guard !newUnits.isEmpty else { return }
        if pages != nil { pages!.replace(index..<index, with: newUnits); return }
        moveGap(to: index)
        growGap(to: newUnits.count)
        for (i, u) in newUnits.enumerated() { storage[gapStart + i] = u }
        gapStart += newUnits.count
    }

    @discardableResult
    mutating func remove(_ range: Range<Int>) -> [UInt16] {
        guard !range.isEmpty else { return [] }
        if pages != nil {
            let removed = pages!.units(range)
            pages!.replace(range, with: [])
            return removed
        }
        var out = [UInt16]()
        out.reserveCapacity(range.count)
        for i in range.lowerBound..<range.upperBound { out.append(unit(at: i)) }
        moveGap(to: range.lowerBound)
        gapEnd += range.count
        return out
    }

    func substring(_ range: Range<Int>) -> String {
        guard !range.isEmpty else { return "" }
        if let pages { return pages.string(range) }
        if range.upperBound <= gapStart { return String(decoding: storage[range], as: UTF16.self) }
        if range.lowerBound >= gapStart {
            let gap = gapEnd - gapStart
            return String(decoding: storage[(range.lowerBound + gap)..<(range.upperBound + gap)], as: UTF16.self)
        }
        var out = [UInt16]()
        out.reserveCapacity(range.count)
        for i in range.lowerBound..<range.upperBound { out.append(unit(at: i)) }
        return String(decoding: out, as: UTF16.self)
    }

    private mutating func growGap(to capacity: Int) {
        let gapSize = gapEnd - gapStart
        guard capacity > gapSize else { return }
        // Reserve a useful typing run without repeatedly copying a large
        // document every 256 characters, or reserving a fraction of a huge file.
        let newSize = max(capacity, max(gapSize * 2, min(65_536, max(256, count / 16))))
        var rebuilt = [UInt16]()
        rebuilt.reserveCapacity(storage.count + (newSize - gapSize))
        rebuilt.append(contentsOf: storage[0..<gapStart])
        rebuilt.append(contentsOf: repeatElement(0, count: newSize))
        if gapEnd < storage.count {
            rebuilt.append(contentsOf: storage[gapEnd..<storage.count])
        }
        storage = rebuilt
        gapEnd = gapStart + newSize
    }

    private mutating func moveGap(to index: Int) {
        let gapSize = gapEnd - gapStart
        if index == gapStart { return }
        if gapSize == 0 { gapStart = index; gapEnd = index; return }
        if index < gapStart {
            storage.withUnsafeMutableBufferPointer { bytes in
                let base = bytes.baseAddress!
                memmove(base + index + gapSize, base + index, (gapStart - index) * MemoryLayout<UInt16>.stride)
            }
            gapStart = index
            gapEnd = index + gapSize
        } else {
            let move = index - gapStart
            storage.withUnsafeMutableBufferPointer { bytes in
                let base = bytes.baseAddress!
                memmove(base + gapStart, base + gapEnd, move * MemoryLayout<UInt16>.stride)
            }
            gapStart = index
            gapEnd = index + gapSize
        }
    }
}
