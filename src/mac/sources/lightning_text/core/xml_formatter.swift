import Foundation

/// Validate with the system parser, then copy original UTF-8 spans. Re-serializing
/// a DOM would change entities, attribute quoting and empty element syntax.
enum XMLFormatter {
    private struct Element {
        let firstGap: Int
        var literal: Bool
    }

    // After parse() returns, XMLParser may have advanced to the end of the
    // document. Capture the first diagnostic while its location is current.
    private final class Diagnostics: NSObject, XMLParserDelegate {
        var first: (line: Int, column: Int)?

        func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
            if first == nil { first = (parser.lineNumber, parser.columnNumber) }
        }
    }

    static func format(_ text: String, indent: String, origin: Int = 0, base: String = "") throws -> String {
        let bytes = Array(text.utf8)
        var stack: [Element] = []
        var gaps: [(range: Range<Int>, depth: Int)] = []
        var cursor = 0, end = 0
        func error(_ index: Int, _ message: String) -> StructuredFormat.Failure {
            .init(offset: origin + String(decoding: bytes[..<index], as: UTF8.self).utf16.count, reason: message)
        }
        func space(_ byte: UInt8) -> Bool { byte == 32 || byte == 9 || byte == 10 || byte == 13 }
        func starts(_ value: String) -> Bool { bytes[cursor...].starts(with: value.utf8) }
        func scan(to delimiter: String) throws {
            let start = cursor
            while cursor < bytes.count {
                if starts(delimiter) { cursor += delimiter.utf8.count; return }
                cursor += 1
            }
            throw error(start, "Missing \(delimiter)")
        }
        func scanTag(doctype: Bool) throws {
            let start = cursor
            var quote: UInt8?
            while cursor < bytes.count {
                let byte = bytes[cursor]
                cursor += 1
                if let active = quote {
                    if active == byte { quote = nil }
                } else if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") { quote = byte }
                else if byte == UInt8(ascii: ">") { return }
                else if doctype && byte == UInt8(ascii: "[") {
                    // Never hand custom entity declarations to the validator.
                    throw error(start, "Internal DTD subsets are not supported")
                }
            }
            throw error(start, "Unterminated tag")
        }

        var previousWasOpen = false
        while cursor < bytes.count {
            let gap = cursor
            while cursor < bytes.count && bytes[cursor] != UInt8(ascii: "<") { cursor += 1 }
            if !bytes[gap..<cursor].allSatisfy(space), !stack.isEmpty { stack[stack.count - 1].literal = true }
            if cursor == bytes.count { break }
            let start = cursor
            let closing = starts("</")
            if closing && stack.isEmpty { throw error(start, "Unexpected closing tag") }
            if !(closing && previousWasOpen) {
                gaps.append((gap..<start, stack.count - (closing ? 1 : 0)))
            }
            previousWasOpen = false
            if starts("<!--") { try scan(to: "-->") }
            else if starts("<?") { try scan(to: "?>") }
            else if starts("<![CDATA[") {
                if !stack.isEmpty { stack[stack.count - 1].literal = true }
                try scan(to: "]]>")
            } else if starts("<!DOCTYPE") {
                try scanTag(doctype: true)
            } else if starts("<!") {
                throw error(start, "Unexpected declaration")
            } else {
                try scanTag(doctype: false)
                if closing {
                    // Keep the entire subtree intact when intervening spaces
                    // can be significant, even if text followed a nested tag.
                    let element = stack.removeLast()
                    if element.literal { gaps.removeSubrange(element.firstGap...) }
                } else if bytes[cursor - 2] != UInt8(ascii: "/") {
                    let tag = String(decoding: bytes[start..<cursor], as: UTF8.self)
                    stack.append(Element(firstGap: gaps.count, literal: tag.contains("xml:space")))
                    previousWasOpen = true
                }
            }
            end = cursor
        }
        // The editor has already decoded the file. Use UTF-8 for validation
        // only, preserving any original encoding declaration in the result.
        var validation = text
        if text.hasPrefix("<?xml"), let declaration = text.range(of: "?>") {
            validation = text.replacingOccurrences(of: #"(\sencoding\s*=\s*["'])[A-Za-z0-9._-]+(["'])"#,
                with: "$1UTF-8$2", options: .regularExpression, range: text.startIndex..<declaration.lowerBound)
        }
        let parser = XMLParser(data: Data(validation.utf8))
        let diagnostics = Diagnostics()
        parser.delegate = diagnostics
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        guard parser.parse(), diagnostics.first == nil, parser.parserError == nil, stack.isEmpty, end > 0 else {
            let (line, column) = diagnostics.first ?? (parser.lineNumber, parser.columnNumber)
            var start = 0
            for _ in 1..<max(1, line) {
                guard let newline = bytes[start...].firstIndex(of: 10) else { break }
                start = newline + 1
            }
            let end = bytes[start...].firstIndex(of: 10) ?? bytes.count
            let prefix = String(decoding: bytes[start..<end], as: UTF8.self).unicodeScalars.prefix(max(0, column - 1))
            throw error(start + String(prefix).utf8.count, "Malformed XML")
        }
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)
        var copied = 0
        let maxSize = bytes.count + 32 * 1024 * 1024
        for (range, depth) in gaps {
            output += bytes[copied..<range.lowerBound]
            if range.lowerBound > 0 {
                guard output.count + base.utf8.count + indent.utf8.count * depth < maxSize else {
                    throw error(range.lowerBound, "Formatted output is too large")
                }
                output.append(10)
                output += base.utf8
                for _ in 0..<depth { output += indent.utf8 }
            }
            copied = range.upperBound
        }
        output += bytes[copied..<end]
        return String(decoding: output, as: UTF8.self)
    }
}
