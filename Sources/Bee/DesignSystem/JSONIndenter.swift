import Foundation

/// Re-indents JSON text with two spaces without parsing it into values: key order, number spelling and string
/// escapes stay exactly as written.
///
/// Strict (a body being written), the text must be JSON, where a `{{placeholder}}` standing for a value counts
/// as one value. Lenient (a body a server sent), whatever the text holds is indented as well as it reads.
enum JSONIndenter {
    /// Above this size a body is indented only when asked, never just to tell whether it can be.
    static let liveCheckLimit = 200_000

    private static let maxDepth = 256

    static func looksLikeJSON(_ text: String) -> Bool {
        guard let first = text.utf8.first(where: { !isWhitespace($0) }) else { return false }
        return first == Byte.openBrace || first == Byte.openBracket
    }

    /// The text indented; `nil` only when it is strict and not JSON.
    static func indent(_ text: String, lenient: Bool = false) -> String? {
        var writer = Writer(bytes: Array(text.utf8), isStrict: !lenient)
        return writer.write()
    }

    private enum Byte {
        static let quote: UInt8 = 0x22
        static let backslash: UInt8 = 0x5C
        static let openBrace: UInt8 = 0x7B
        static let closeBrace: UInt8 = 0x7D
        static let openBracket: UInt8 = 0x5B
        static let closeBracket: UInt8 = 0x5D
        static let comma: UInt8 = 0x2C
        static let colon: UInt8 = 0x3A
        static let space: UInt8 = 0x20
        static let newline: UInt8 = 0x0A
    }

    private static func isWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
    }

    /// Ends a number, a literal or any other run of bytes.
    private static func isDelimiter(_ byte: UInt8) -> Bool {
        switch byte {
        case Byte.openBrace, Byte.closeBrace, Byte.openBracket, Byte.closeBracket, Byte.colon, Byte.comma, Byte.quote: true
        default: isWhitespace(byte)
        }
    }

    private static func isLiteral(_ text: String) -> Bool {
        if ["true", "false", "null"].contains(text) { return true }
        return text.wholeMatch(of: /-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?/) != nil
    }

    /// What a strict text may hold next, as JSON's grammar says: one pass, nothing kept but the open containers.
    private struct Grammar {
        private enum Expectation { case value, firstKeyOrClose, key, colon, firstValueOrClose, commaOrClose, end }

        /// The open containers, innermost last: true for an object.
        private var containers: [Bool] = []
        private var expected = Expectation.value

        var isComplete: Bool { expected == .end }

        mutating func value() -> Bool {
            guard expected == .value || expected == .firstValueOrClose, containers.count < maxDepth else { return false }
            expected = containers.isEmpty ? .end : .commaOrClose
            return true
        }

        mutating func string() -> Bool {
            guard expected == .firstKeyOrClose || expected == .key else { return value() }
            expected = .colon
            return true
        }

        mutating func open(isObject: Bool) -> Bool {
            guard expected == .value || expected == .firstValueOrClose, containers.count < maxDepth else { return false }
            containers.append(isObject)
            expected = isObject ? .firstKeyOrClose : .firstValueOrClose
            return true
        }

        mutating func close(isObject: Bool) -> Bool {
            let mayClose = expected == .commaOrClose || expected == (isObject ? .firstKeyOrClose : .firstValueOrClose)
            guard mayClose, containers.last == isObject else { return false }
            containers.removeLast()
            expected = containers.isEmpty ? .end : .commaOrClose
            return true
        }

        mutating func colon() -> Bool {
            guard expected == .colon else { return false }
            expected = .value
            return true
        }

        mutating func comma() -> Bool {
            guard expected == .commaOrClose, let isObject = containers.last else { return false }
            expected = isObject ? .key : .value
            return true
        }
    }

    private struct Writer {
        let bytes: [UInt8]
        let isStrict: Bool
        private var output: [UInt8] = []
        private var depth = 0
        private var index = 0
        private var grammar = Grammar()

        init(bytes: [UInt8], isStrict: Bool) {
            self.bytes = bytes
            self.isStrict = isStrict
        }

        /// Refused only when strict: everything else is written as well as it reads.
        private func accepts(_ allowed: Bool) -> Bool { allowed || !isStrict }

        mutating func write() -> String? {
            output.reserveCapacity(bytes.count + bytes.count / 3)
            while index < bytes.count {
                let byte = bytes[index]
                switch byte {
                case Byte.quote:
                    guard let end = stringEnd(), accepts(grammar.string()) else { return nil }
                    output.append(contentsOf: bytes[index...end])
                    index = end + 1
                case Byte.openBrace where isStrict && next(is: Byte.openBrace):
                    // `{{` never opens two objects in JSON (a key is a string): it is a placeholder.
                    guard let end = placeholderEnd(), grammar.value() else { return nil }
                    output.append(contentsOf: bytes[index...end])
                    index = end + 1
                case Byte.openBrace, Byte.openBracket:
                    let isObject = byte == Byte.openBrace
                    guard accepts(grammar.open(isObject: isObject)) else { return nil }
                    var next = index + 1
                    while next < bytes.count, isWhitespace(bytes[next]) { next += 1 }
                    if next < bytes.count, bytes[next] == byte + 2 {
                        // An empty object or array stays on one line.
                        guard accepts(grammar.close(isObject: isObject)) else { return nil }
                        output.append(byte)
                        output.append(bytes[next])
                        index = next + 1
                    } else {
                        output.append(byte)
                        depth += 1
                        newline()
                        index += 1
                    }
                case Byte.closeBrace, Byte.closeBracket:
                    guard accepts(grammar.close(isObject: byte == Byte.closeBrace)) else { return nil }
                    depth = max(depth - 1, 0)
                    newline()
                    output.append(byte)
                    index += 1
                case Byte.comma:
                    guard accepts(grammar.comma()) else { return nil }
                    output.append(byte)
                    newline()
                    index += 1
                case Byte.colon:
                    guard accepts(grammar.colon()) else { return nil }
                    output.append(byte)
                    output.append(Byte.space)
                    index += 1
                case _ where isWhitespace(byte):
                    index += 1
                default:
                    guard writeAtom() else { return nil }
                }
            }
            guard accepts(grammar.isComplete) else { return nil }
            return String(decoding: output, as: UTF8.self)
        }

        private func next(is byte: UInt8) -> Bool {
            index + 1 < bytes.count && bytes[index + 1] == byte
        }

        private mutating func newline() {
            output.append(Byte.newline)
            output.append(contentsOf: repeatElement(Byte.space, count: depth * 2))
        }

        /// Where the string that opens at `index` closes. Lenient, an unclosed string runs to the end of the text;
        /// strict, it is refused, and so is a line break inside it.
        private func stringEnd() -> Int? {
            var end = index + 1
            while end < bytes.count, bytes[end] != Byte.quote {
                if isStrict, bytes[end] == 0x0A || bytes[end] == 0x0D { return nil }
                end += bytes[end] == Byte.backslash ? 2 : 1
            }
            if end < bytes.count { return end }
            return isStrict ? nil : bytes.count - 1
        }

        /// Where the `{{placeholder}}` that opens at `index` closes.
        private func placeholderEnd() -> Int? {
            var end = index + 2
            while end + 1 < bytes.count, !(bytes[end] == Byte.closeBrace && bytes[end + 1] == Byte.closeBrace) {
                end += 1
            }
            return end + 1 < bytes.count ? end + 1 : nil
        }

        /// A number, `true`, `false` or `null`, copied as written. Lenient, any run of other bytes is.
        private mutating func writeAtom() -> Bool {
            var end = index
            while end < bytes.count, !isDelimiter(bytes[end]) { end += 1 }
            let atom = bytes[index..<end]
            if isStrict {
                guard isLiteral(String(decoding: atom, as: UTF8.self)), grammar.value() else { return false }
            }
            output.append(contentsOf: atom)
            index = end
            return true
        }
    }
}
