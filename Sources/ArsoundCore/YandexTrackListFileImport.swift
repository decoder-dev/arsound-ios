import Foundation

/// Errors intentionally contain no raw file text, account details, paths or URLs.
public enum YandexTrackListFileError: Error, Equatable, Sendable {
    case unsupportedFormat, fileTooLarge, invalidEncoding, empty, invalidHeader
    /// One-based physical starting line (TXT/CSV/TSV) or one-based item (JSON).
    case malformedRow(Int)
    case invalidJSON, tooManyTracks, metadataTooLarge
}

/// Offline parser for a user-selected track list, not an archive, account importer or service API.
/// - TXT: UTF-8 "artist — title" lines, following the pasted-list rules.
/// - CSV/TSV: header-directed artist/title columns; extra columns are discarded. CSV accepts
///   comma or semicolon, TSV tab; delimiters/newlines inside quoted fields and doubled quotes work.
/// - JSON: precisely [{"artist":"…","title":"…"}] or {"tracks":[…]}.
/// No traversal of unknown JSON/history structures, fetches, logging, URL resolution or audio.
public enum YandexTrackListFileImport {
    public static let maxFileBytes = 2 * 1_024 * 1_024
    private static let artists: Set<String> = [
        "artist", "artists", "artist name", "artist names", "artist name(s)", "artist(s)", "artist(s) name",
        "artistname", "artistnames",
        "исполнитель", "исполнители", "исполнитель(и)", "имя исполнителя", "исполнители трека", "артист", "артисты"
    ]
    private static let titles: Set<String> = [
        "title", "track", "track title", "track name", "song", "song title", "song name", "name",
        "trackname", "tracktitle", "название", "название трека", "название композиции", "название песни", "композиция", "песня", "трек"
    ]

    public static func parse(data: Data, fileExtension: String) throws -> [YandexTrackReference] {
        let type = fileExtension.lowercased()
        guard ["txt", "tsv", "csv", "json", ".txt", ".tsv", ".csv", ".json"].contains(type) else {
            throw YandexTrackListFileError.unsupportedFormat
        }
        guard data.count <= maxFileBytes else { throw YandexTrackListFileError.fileTooLarge }
        let bom: [UInt8] = [0xEF, 0xBB, 0xBF]
        let payload = data.dropFirst(data.starts(with: bom) ? 3 : 0)
        guard !payload.contains(0), let text = String(data: payload, encoding: .utf8) else {
            throw YandexTrackListFileError.invalidEncoding
        }
        do {
            let result: [YandexTrackReference]
            switch type {
            case "txt", ".txt":
                result = try YandexPlaylistImport.parse(text)
            case "json", ".json":
                var reader = JSONTrackList(bytes: Array(payload))
                result = try reader.read()
            default:
                let isTSV = type == "tsv" || type == ".tsv"
                result = try delimited(Array(payload), separators: isTSV ? [9] : [44, 59])
            }
            guard !result.isEmpty else { throw YandexTrackListFileError.empty }
            return result
        } catch YandexImportError.invalidLine(let number) {
            throw YandexTrackListFileError.malformedRow(number)
        } catch YandexImportError.tooManyTracks {
            throw YandexTrackListFileError.tooManyTracks
        } catch YandexImportError.textTooLarge {
            throw YandexTrackListFileError.metadataTooLarge
        }
    }

    private static func header(_ value: String) -> String {
        value.replacingOccurrences(of: "_", with: " ").split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ").lowercased(with: Locale(identifier: "en_US_POSIX"))
            .precomposedStringWithCanonicalMapping
    }

    private static func delimited(_ bytes: [UInt8], separators: [UInt8]) throws -> [YandexTrackReference] {
        var selected: (reader: DelimitedTrackList, artist: Int, title: Int, width: Int)?
        var sawNonblank = false
        var sawMalformed: YandexTrackListFileError?
        for separator in separators {
            var reader = DelimitedTrackList(bytes: bytes, separator: separator)
            let first: DelimitedTrackList.Row
            do {
                guard let row = try reader.next() else { continue }
                first = row
            } catch let error as YandexTrackListFileError {
                sawNonblank = true
                sawMalformed = error
                continue
            }
            sawNonblank = true
            let names = first.fields.map(header)
            let artist = names.indices.filter { artists.contains(names[$0]) }
            let title = names.indices.filter { titles.contains(names[$0]) }
            guard artist.count == 1, title.count == 1 else { continue }
            // Never guess if both delimiters give a plausible header.
            guard selected == nil else { throw YandexTrackListFileError.invalidHeader }
            selected = (reader, artist[0], title[0], names.count)
        }
        guard var table = selected else {
            if !sawNonblank { throw YandexTrackListFileError.empty }
            if separators.count == 1, let error = sawMalformed { throw error }
            throw YandexTrackListFileError.invalidHeader
        }
        var collector = YandexPlaylistImport.TrackCollector()
        while let row = try table.reader.next() {
            guard row.fields.count == table.width else { throw YandexTrackListFileError.malformedRow(row.line) }
            try collector.append(artist: row.fields[table.artist], title: row.fields[table.title], row: row.line)
        }
        return collector.result
    }
}

/// Byte-based ASCII CSV syntax avoids splitting quoted fields on embedded delimiters or treating
/// Unicode grapheme boundaries as file syntax. Rows are processed individually; no table is kept.
private struct DelimitedTrackList {
    struct Row { let fields: [String]; let line: Int }
    let bytes: [UInt8]
    let separator: UInt8
    private var cursor = 0
    private var line = 1

    init(bytes: [UInt8], separator: UInt8) { self.bytes = bytes; self.separator = separator }

    private static func newline(_ c: UInt8) -> Bool { c == 10 || c == 13 }

    /// The caller has seen a CR or LF. A CRLF pair is one physical line ending.
    private mutating func endLine() {
        let cr = bytes[cursor] == 13
        cursor += 1
        if cr && cursor < bytes.count && bytes[cursor] == 10 { cursor += 1 }
        line += 1
    }

    mutating func next() throws -> Row? {
        while cursor < bytes.count {
            if Self.newline(bytes[cursor]) { endLine(); continue }
            let startLine = line
            var fields: [String] = []
            while true {
                guard fields.count < 64 else { throw YandexTrackListFileError.malformedRow(startLine) }
                let value = try field(at: startLine)
                fields.append(value)
                if cursor < bytes.count && bytes[cursor] == separator { cursor += 1; continue }
                if cursor < bytes.count { endLine() }
                break
            }
            if fields.count == 1 && fields[0].allSatisfy({ $0.isWhitespace }) { continue }
            return Row(fields: fields, line: startLine)
        }
        return nil
    }

    private mutating func field(at startLine: Int) throws -> String {
        if cursor < bytes.count && bytes[cursor] == 34 {
            cursor += 1
            var value: [UInt8] = []
            while cursor < bytes.count {
                let b = bytes[cursor]
                if b == 34 {
                    cursor += 1
                    if cursor < bytes.count && bytes[cursor] == 34 {
                        cursor += 1
                        value.append(34)
                    } else {
                        guard cursor == bytes.count || bytes[cursor] == separator || Self.newline(bytes[cursor]) else {
                            throw YandexTrackListFileError.malformedRow(startLine)
                        }
                        return String(decoding: value, as: UTF8.self)
                    }
                } else if Self.newline(b) {
                    endLine()
                    value.append(10)
                } else {
                    cursor += 1
                    value.append(b)
                }
                guard value.count <= 64 * 1_024 else { throw YandexTrackListFileError.malformedRow(startLine) }
            }
            throw YandexTrackListFileError.malformedRow(startLine)
        }
        let start = cursor
        while cursor < bytes.count && bytes[cursor] != separator && !Self.newline(bytes[cursor]) {
            guard bytes[cursor] != 34, cursor - start < 64 * 1_024 else {
                throw YandexTrackListFileError.malformedRow(startLine)
            }
            cursor += 1
        }
        return String(decoding: bytes[start..<cursor], as: UTF8.self)
    }
}

/// Only the documented flat metadata grammar is accepted. Foundation handles Unicode escape
/// decoding. Parsing one item at a time bounds memory for many tiny rows, rejects duplicate
/// keys instead of choosing one, and never deserializes nested account data.
private struct JSONTrackList {
    let bytes: [UInt8]
    private var cursor = 0
    private let decoder = JSONDecoder()

    init(bytes: [UInt8]) { self.bytes = bytes }

    private mutating func whitespace() {
        while cursor < bytes.count {
            switch bytes[cursor] { case 9, 10, 13, 32: cursor += 1; default: return }
        }
    }

    private mutating func consume(_ byte: UInt8) -> Bool {
        whitespace()
        guard cursor < bytes.count && bytes[cursor] == byte else { return false }
        cursor += 1
        return true
    }

    private mutating func string() throws -> String {
        whitespace()
        let start = cursor
        guard consume(34) else { throw YandexTrackListFileError.invalidJSON }
        var escaped = false
        while cursor < bytes.count && cursor - start <= 32 * 1_024 {
            let b = bytes[cursor]
            cursor += 1
            guard b >= 32 else { break }
            if escaped { escaped = false; continue }
            if b == 92 { escaped = true; continue }
            if b == 34 {
                if let value = try? decoder.decode(String.self, from: Data(bytes[start..<cursor])) { return value }
                break
            }
        }
        throw YandexTrackListFileError.invalidJSON
    }

    mutating func read() throws -> [YandexTrackReference] {
        whitespace()
        guard cursor < bytes.count else { throw YandexTrackListFileError.empty }
        let wrapped = consume(123)
        if wrapped {
            guard try string() == "tracks", consume(58) else { throw YandexTrackListFileError.invalidJSON }
        }
        guard consume(91) else { throw YandexTrackListFileError.invalidJSON }
        var collector = YandexPlaylistImport.TrackCollector()
        var index = 0
        if !consume(93) {
            while true {
                index += 1
                guard index <= YandexPlaylistImport.maxTracks else { throw YandexTrackListFileError.tooManyTracks }
                guard consume(123) else { throw YandexTrackListFileError.malformedRow(index) }
                var artist: String?, title: String?
                for field in 0..<2 {
                    if field > 0 && !consume(44) { throw YandexTrackListFileError.malformedRow(index) }
                    let key = try string()
                    guard consume(58) else { throw YandexTrackListFileError.invalidJSON }
                    switch key {
                    case "artist" where artist == nil: artist = try string()
                    case "title" where title == nil: title = try string()
                    default: throw YandexTrackListFileError.malformedRow(index)
                    }
                }
                guard consume(125), let artist, let title else { throw YandexTrackListFileError.malformedRow(index) }
                try collector.append(artist: artist, title: title, row: index)
                if consume(93) { break }
                guard consume(44) else { throw YandexTrackListFileError.invalidJSON }
            }
        }
        if wrapped && !consume(125) { throw YandexTrackListFileError.invalidJSON }
        whitespace()
        guard cursor == bytes.count else { throw YandexTrackListFileError.invalidJSON }
        return collector.result
    }
}
