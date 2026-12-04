//
//  LRCParser.swift
//  Car kareoke
//
//  Parses standard and multi-timestamp .lrc lyric files into chronological [LyricLine] arrays.
//

import Foundation

public nonisolated struct ParsedLRC: Equatable, Hashable, Sendable {
    public let title: String?
    public let artist: String?
    public let album: String?
    public let offsetMilliseconds: Double
    public let lines: [LyricLine]

    public init(
        title: String? = nil,
        artist: String? = nil,
        album: String? = nil,
        offsetMilliseconds: Double = 0,
        lines: [LyricLine]
    ) {
        self.title = title
        self.artist = artist
        self.album = album
        self.offsetMilliseconds = offsetMilliseconds
        self.lines = lines
    }
}

public nonisolated enum LRCParser {
    /// Parses a full `.lrc` document, extracting metadata tags (`[ti:]`, `[ar:]`, `[al:]`, `[offset:]`)
    /// and all timestamped lyric lines.
    ///
    /// Offset convention (standard LRC): positive `[offset:ms]` shifts lyrics earlier
    /// (subtracts `ms / 1000.0` from each timestamp, clamped at `>= 0`).
    public static func parse(_ content: String) -> ParsedLRC {
        let cleaned = content.replacingOccurrences(of: "\u{FEFF}", with: "")
        let rawLines = cleaned.components(separatedBy: .newlines)

        var title: String?
        var artist: String?
        var album: String?
        var offsetMilliseconds: Double = 0
        var stagedEntries: [(order: Int, rawTime: TimeInterval, text: String)] = []
        var orderCounter = 0

        for rawLine in rawLines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            // Extract leading bracketed tokens: e.g. [00:12.34][01:02.50]Lyric text
            var cursor = trimmed.startIndex
            var timestamps: [TimeInterval] = []
            var handledMetadata = false

            while cursor < trimmed.endIndex, trimmed[cursor] == "[" {
                guard let closingBracket = trimmed[cursor...].firstIndex(of: "]") else {
                    break
                }

                let innerStart = trimmed.index(after: cursor)
                let token = String(trimmed[innerStart..<closingBracket])
                    .trimmingCharacters(in: .whitespaces)

                if let time = parseTimestampToken(token) {
                    timestamps.append(time)
                    cursor = trimmed.index(after: closingBracket)
                    while cursor < trimmed.endIndex, trimmed[cursor].isWhitespace {
                        cursor = trimmed.index(after: cursor)
                    }
                } else if timestamps.isEmpty, parseMetadataToken(
                    token,
                    title: &title,
                    artist: &artist,
                    album: &album,
                    offsetMilliseconds: &offsetMilliseconds
                ) {
                    handledMetadata = true
                    break
                } else {
                    break
                }
            }

            if handledMetadata || timestamps.isEmpty {
                continue
            }

            let lyricText = String(trimmed[cursor...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !lyricText.isEmpty else { continue }

            for time in timestamps {
                stagedEntries.append((order: orderCounter, rawTime: time, text: lyricText))
                orderCounter += 1
            }
        }

        let offsetSeconds = offsetMilliseconds / 1000.0
        let sortedEntries = stagedEntries.sorted { lhs, rhs in
            if lhs.rawTime != rhs.rawTime {
                return lhs.rawTime < rhs.rawTime
            }
            return lhs.order < rhs.order
        }

        let lyricLines = sortedEntries.map { entry in
            LyricLine(
                time: max(0, entry.rawTime - offsetSeconds),
                text: entry.text
            )
        }

        return ParsedLRC(
            title: title,
            artist: artist,
            album: album,
            offsetMilliseconds: offsetMilliseconds,
            lines: lyricLines
        )
    }

    /// Convenience helper returning only the sorted `[LyricLine]` array.
    public static func parseLines(_ content: String) -> [LyricLine] {
        parse(content).lines
    }

    // MARK: - Private Parsing Helpers

    private static func parseMetadataToken(
        _ token: String,
        title: inout String?,
        artist: inout String?,
        album: inout String?,
        offsetMilliseconds: inout Double
    ) -> Bool {
        guard let colonIndex = token.firstIndex(of: ":") else { return false }
        let key = token[..<colonIndex].trimmingCharacters(in: .whitespaces).lowercased()
        let value = token[token.index(after: colonIndex)...].trimmingCharacters(in: .whitespaces)

        switch key {
        case "ti":
            if !value.isEmpty { title = value }
            return true
        case "ar":
            if !value.isEmpty { artist = value }
            return true
        case "al":
            if !value.isEmpty { album = value }
            return true
        case "offset":
            if let parsedOffset = Double(value),
               parsedOffset.isFinite,
               abs(parsedOffset) <= 3_600_000 {
                offsetMilliseconds = parsedOffset
            }
            return true
        case "by", "re", "ve", "length":
            return true
        default:
            return false
        }
    }

    /// Supports `mm:ss`, `mm:ss.x`, `mm:ss.xx`, `mm:ss.xxx`, and `mm:ss:xx`.
    private static func parseTimestampToken(_ token: String) -> TimeInterval? {
        let colonParts = token.split(separator: ":", omittingEmptySubsequences: false)
        guard colonParts.count == 2 || colonParts.count == 3 else { return nil }

        let minutePart = colonParts[0]
        guard !minutePart.isEmpty,
              minutePart.count <= 6,
              minutePart.allSatisfy({ $0.isASCII && $0.isNumber }),
              let minutes = Double(minutePart),
              minutes.isFinite,
              minutes >= 0 else {
            return nil
        }

        if colonParts.count == 3 {
            // Format mm:ss:xx (centiseconds or milliseconds separated by colon)
            let secPart = colonParts[1]
            guard !secPart.isEmpty,
                  secPart.count <= 2,
                  secPart.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let seconds = Double(secPart),
                  seconds.isFinite,
                  seconds >= 0,
                  seconds < 60 else {
                return nil
            }
            let fracString = String(colonParts[2])
            guard let fracValue = parseFractionalSeconds(fracString) else { return nil }
            return minutes * 60.0 + seconds + fracValue
        } else {
            // Format mm:ss or mm:ss.xxx
            let secPart = String(colonParts[1])
            let dotParts = secPart.split(separator: ".", omittingEmptySubsequences: false)
            guard dotParts.count == 1 || dotParts.count == 2 else { return nil }
            let wholeSec = dotParts[0]
            guard !wholeSec.isEmpty,
                  wholeSec.count <= 2,
                  wholeSec.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let seconds = Double(wholeSec),
                  seconds.isFinite,
                  seconds >= 0,
                  seconds < 60 else {
                return nil
            }

            if dotParts.count == 2 {
                guard let fracValue = parseFractionalSeconds(String(dotParts[1])) else { return nil }
                return minutes * 60.0 + seconds + fracValue
            }
            return minutes * 60.0 + seconds
        }
    }

    private static func parseFractionalSeconds(_ digits: String) -> TimeInterval? {
        guard !digits.isEmpty, digits.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        // Cap at 9 digits (nanosecond precision) so oversized inputs cannot overflow pow(10, count) to inf/NaN.
        let capped = String(digits.prefix(9))
        guard let intValue = Double(capped), intValue.isFinite else { return nil }
        let divisor = pow(10.0, Double(capped.count))
        let result = intValue / divisor
        return result.isFinite ? result : nil
    }
}
