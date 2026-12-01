import Foundation

/// A small POSIX-shell word splitter: single quotes, double quotes with escapes, `$'…'` and backslash line continuations.
/// Nothing is expanded or executed.
enum ShellWords {
    static func split(_ input: String) throws(CurlParseError) -> [String] {
        let characters = Array(input)
        var words: [String] = []
        var current = ""
        var inWord = false
        var index = 0

        func isNewline(_ character: Character) -> Bool { character == "\n" || character == "\r" || character == "\r\n" }
        func endWord() {
            if inWord { words.append(current) }
            current = ""
            inWord = false
        }

        while index < characters.count {
            let character = characters[index]
            if character == " " || character == "\t" || isNewline(character) {
                endWord()
                index += 1
            } else if character == "\\" {
                if index + 1 < characters.count {
                    if !isNewline(characters[index + 1]) {
                        current.append(characters[index + 1])
                        inWord = true
                    }
                    index += 2
                } else {
                    index += 1
                }
            } else if character == "'" {
                guard let close = characters[(index + 1)...].firstIndex(of: "'") else {
                    throw .malformed("Unterminated single quote")
                }
                current += String(characters[(index + 1)..<close])
                inWord = true
                index = close + 1
            } else if character == "\"" {
                index += 1
                var closed = false
                while index < characters.count {
                    let inner = characters[index]
                    if inner == "\"" {
                        closed = true
                        index += 1
                        break
                    }
                    if inner == "\\", index + 1 < characters.count {
                        let escaped = characters[index + 1]
                        if isNewline(escaped) {
                            index += 2
                        } else if "\"\\$`".contains(escaped) {
                            current.append(escaped)
                            index += 2
                        } else {
                            current.append(inner)
                            index += 1
                        }
                    } else {
                        current.append(inner)
                        index += 1
                    }
                }
                guard closed else { throw .malformed("Unterminated double quote") }
                inWord = true
            } else if character == "$", index + 1 < characters.count, characters[index + 1] == "'" {
                index = try readANSIQuoted(characters, from: index + 2, into: &current)
                inWord = true
            } else {
                current.append(character)
                inWord = true
                index += 1
            }
        }
        endWord()
        return words
    }

    /// Reads `$'…'` content starting after the opening quote; returns the index after the closing quote.
    /// As in bash, a zero byte ends what the quote gives (a program's arguments cannot hold one), and an
    /// escape without its digits is kept as written.
    private static func readANSIQuoted(_ characters: [Character], from start: Int, into output: inout String) throws(CurlParseError) -> Int {
        var index = start
        var read = ""
        var ended = false
        defer { output += read }
        func append(_ value: UInt32) {
            guard value != 0 else { ended = true; return }
            if let scalar = Unicode.Scalar(value), !ended { read.unicodeScalars.append(scalar) }
        }
        func hexRun(_ maxLength: Int) -> UInt32? {
            var digits = ""
            while digits.count < maxLength, index < characters.count, characters[index].isHexDigit {
                digits.append(characters[index])
                index += 1
            }
            return UInt32(digits, radix: 16)
        }
        while index < characters.count {
            let character = characters[index]
            if character == "'" { return index + 1 }
            guard character == "\\", index + 1 < characters.count else {
                if !ended { read.append(character) }
                index += 1
                continue
            }
            let escape = characters[index + 1]
            index += 2
            switch escape {
            case "n": append(0x0A)
            case "t": append(0x09)
            case "r": append(0x0D)
            case "a": append(0x07)
            case "b": append(0x08)
            case "e", "E": append(0x1B)
            case "f": append(0x0C)
            case "v": append(0x0B)
            case "\\", "'", "\"", "?": if !ended { read.append(escape) }
            case "x", "u", "U":
                let maxLength = escape == "x" ? 2 : (escape == "u" ? 4 : 8)
                if let value = hexRun(maxLength) {
                    append(value)
                } else if !ended {
                    read += "\\\(escape)"
                }
            case "0"..."7":
                var digits = String(escape)
                while digits.count < 3, index < characters.count, ("0"..."7").contains(characters[index]) {
                    digits.append(characters[index])
                    index += 1
                }
                if let value = UInt32(digits, radix: 8) { append(value) }
            default:
                if !ended { read += "\\\(escape)" }
            }
        }
        throw .malformed("Unterminated $'…' quote")
    }
}
