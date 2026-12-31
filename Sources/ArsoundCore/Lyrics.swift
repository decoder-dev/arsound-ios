import Foundation

/// A purely local representation of a user-supplied plain-text or LRC file.
/// Cue times are stored in integer milliseconds; display and seeks use seconds.
public struct LyricsDocument: Equatable, Sendable {
    public struct Cue: Identifiable, Equatable, Sendable {
        public let id: Int
        public let milliseconds: Int
        public let text: String
        public var time: TimeInterval { Double(milliseconds) / 1_000 }
    }

    public enum ParseError: Error, Equatable, Sendable {
        case tooLarge, tooManyLines, tooManyCues, cueTooLong, unsupportedText, unsupportedEncoding
    }

    public static let maximumBytes = 1_048_576
    public static let maximumLines = 32_768
    public static let maximumCues = 16_384
    public static let maximumCueTextBytes = 4_096
    private static let maximumMilliseconds = 86_400_000

    /// Verbatim human-readable fallback (newlines normalized; initial UTF BOM removed).
    public let plainText: String
    public let cues: [Cue]

    /// Decode a Files import deterministically. Byte order must be explicit for
    /// UTF-16. No lossy conversion, network lookup, or locale guessing. The
    /// limit applies to both the source bytes and the UTF-8 text persisted.
    public static func decodeFile(_ bytes: Data) throws -> String {
        guard bytes.count <= maximumBytes else { throw ParseError.tooLarge }
        let decoded: String?
        if bytes.starts(with: [0x00, 0x00, 0xFE, 0xFF]) || bytes.starts(with: [0xFF, 0xFE, 0x00, 0x00]) {
            throw ParseError.unsupportedEncoding
        } else if bytes.starts(with: [0xFF, 0xFE]) || bytes.starts(with: [0xFE, 0xFF]) {
            let littleEndian = bytes.first == 0xFF
            let payload = bytes.dropFirst(2)
            guard payload.count.isMultiple(of: 2) else { throw ParseError.unsupportedEncoding }
            var units: [UInt16] = []
            units.reserveCapacity(payload.count / 2)
            var cursor = payload.makeIterator()
            while let a = cursor.next(), let b = cursor.next() {
                let hi = UInt16(littleEndian ? b : a), lo = UInt16(littleEndian ? a : b)
                units.append((hi << 8) | lo)
            }
            // String(decoding:as:) is loss-tolerant, so reject unmatched UTF-16
            // surrogates first instead of quietly changing a user's text.
            var expectsLow = false
            for unit in units {
                if expectsLow {
                    guard (0xDC00...0xDFFF).contains(unit) else { throw ParseError.unsupportedEncoding }
                    expectsLow = false
                } else if (0xD800...0xDBFF).contains(unit) {
                    expectsLow = true
                } else if (0xDC00...0xDFFF).contains(unit) {
                    throw ParseError.unsupportedEncoding
                }
            }
            guard !expectsLow else { throw ParseError.unsupportedEncoding }
            decoded = String(decoding: units, as: UTF16.self)
        } else {
            let payload = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? bytes.dropFirst(3) : bytes[...]
            decoded = String(bytes: payload, encoding: .utf8)
        }
        guard let decoded else { throw ParseError.unsupportedEncoding }
        guard decoded.utf8.count <= maximumBytes else { throw ParseError.tooLarge }
        return decoded
    }

    /// A valid [offset:N] applies to the whole file, regardless of tag position.
    /// Positive N makes the cue display earlier; negative N delays it. The last
    /// valid offset wins. Invalid timestamps are not interpreted as controls.
    public init(parsing input: String) throws {
        guard input.utf8.count <= Self.maximumBytes else { throw ParseError.tooLarge }
        guard !input.utf8.contains(where: { $0 < 32 && ![9, 10, 13].contains($0) }) else {
            throw ParseError.unsupportedText
        }
        var text = input.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        self.plainText = text
        let lines = text.split(separator: "\n", maxSplits: Self.maximumLines,
                               omittingEmptySubsequences: false)
        guard lines.count <= Self.maximumLines else { throw ParseError.tooManyLines }
        var entries: [(id: Int, time: Int, text: String)] = []
        var offset = 0
        for line in lines {
            var rest = line.drop(while: { $0 == " " || $0 == "\t" })
            guard rest.first == "[" else { continue }
            if let value = Self.offset(from: rest) {
                offset = value
                continue
            }
            var times: [Int] = []
            while rest.first == "[", let end = rest.firstIndex(of: "]") {
                let tag = rest[rest.index(after: rest.startIndex)..<end]
                guard let ms = Self.timestamp(tag) else { break }
                guard entries.count + times.count < Self.maximumCues else { throw ParseError.tooManyCues }
                times.append(ms)
                rest = rest[rest.index(after: end)...].drop(while: { $0 == " " || $0 == "\t" })
            }
            guard !times.isEmpty else { continue }
            // One allocation per source line, shared by every cue on that line.
            // A blank timed line is an instrumental gap, not a missing entry.
            let words = String(rest).trimmingCharacters(in: .whitespaces)
            guard words.utf8.count <= Self.maximumCueTextBytes else { throw ParseError.cueTooLong }
            for ms in times { entries.append((entries.count, ms, words)) }
        }
        cues = entries.map {
            Cue(id: $0.id, milliseconds: max(0, $0.time - offset), text: $0.text)
        }.sorted {
            $0.milliseconds == $1.milliseconds ? $0.id < $1.id : $0.milliseconds < $1.milliseconds
        }
    }

    /// The group with the latest timestamp not after the playback position.
    /// Simultaneous lines remain visible/active together. Two logarithmic
    /// bisections keep seek and playback updates cheap even on a large file.
    public func activeRange(at seconds: TimeInterval) -> Range<Int>? {
        guard seconds.isFinite, seconds >= 0 else { return nil }
        var low = 0, high = cues.count
        while low < high {
            let middle = low + (high - low) / 2
            if cues[middle].time <= seconds { low = middle + 1 } else { high = middle }
        }
        guard low > 0 else { return nil }
        let end = low, timestamp = cues[end - 1].milliseconds
        low = 0; high = end
        while low < high {
            let middle = low + (high - low) / 2
            if cues[middle].milliseconds < timestamp { low = middle + 1 } else { high = middle }
        }
        return low..<end
    }

    private static func offset(from line: Substring) -> Int? {
        // Only a short, standalone [offset:+/-ms] is a timing tag.
        guard line.utf8.prefix(25).count < 25 else { return nil }
        let token = line.trimmingCharacters(in: .whitespaces).lowercased()
        guard token.hasPrefix("[offset:"), token.hasSuffix("]") else { return nil }
        let number = token.dropFirst(8).dropLast()
        let digits = (number.first == "+" || number.first == "-") ? number.dropFirst() : number
        guard !digits.isEmpty, digits.utf8.allSatisfy({ (48...57).contains($0) }),
              let n = Int(number), (-maximumMilliseconds...maximumMilliseconds).contains(n) else { return nil }
        return n
    }

    private static func timestamp(_ tag: Substring) -> Int? {
        // mm:ss, mm:ss.f, mm:ss.ff, mm:ss.fff, or the common mm:ss:ff
        // variant. Parse ASCII digits explicitly, never locale-dependent floats.
        guard tag.utf8.prefix(13).count < 13 else { return nil }
        let bytes = Array(tag.utf8)
        guard let colon = bytes.firstIndex(of: 58), (1...4).contains(colon),
              colon + 3 <= bytes.count else { return nil }
        func decimal(_ digits: ArraySlice<UInt8>) -> Int? {
            guard !digits.isEmpty else { return nil }
            var value = 0
            for b in digits {
                guard (48...57).contains(b) else { return nil }
                value = value * 10 + Int(b - 48)
            }
            return value
        }
        guard let minutes = decimal(bytes[..<colon]),
              let seconds = decimal(bytes[(colon + 1)...(colon + 2)]), seconds < 60 else { return nil }
        var fraction = 0
        if colon + 3 < bytes.count {
            let separator = bytes[colon + 3]
            let digits = bytes[(colon + 4)...]
            guard (separator == 46 || separator == 58), (1...3).contains(digits.count),
                  let value = decimal(digits) else { return nil }
            fraction = value * (digits.count == 1 ? 100 : digits.count == 2 ? 10 : 1)
        }
        let ms = (minutes * 60 + seconds) * 1_000 + fraction
        return ms <= maximumMilliseconds ? ms : nil
    }
}
