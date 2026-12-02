//
//  KaraokeSharedModels.swift
//  Car kareoke (Shared between Car kareoke and LyricsExtension)
//
//  shortcut: identical copy lives in Lyrics/Shared/ because folder-synchronized
//  targets cannot share a single file without editing Car kareoke.xcodeproj;
//  upgrade by linking one Shared group if project edits are later allowed.
//

#if os(iOS)
import ActivityKit
#endif
import Foundation

// MARK: - App Group Configuration

public enum AppGroupConfig {
    /// Matches Car kareoke/Car kareoke.entitlements.
    public nonisolated static let suiteName = "group.patricios.Car-kareoke"

    /// WidgetKit kind identifier used by both the main app and the widget extension.
    public nonisolated static let widgetKind = "CarKaraokeLyricsWidget"
}

// MARK: - Core Lyric & Song Models

public nonisolated struct LyricLine: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public let time: TimeInterval
    public let text: String

    public init(id: UUID = UUID(), time: TimeInterval, text: String) {
        self.id = id
        self.time = time
        self.text = text
    }
}

public nonisolated struct Song: Identifiable, Codable, Hashable, Sendable {
    public let id: UUID
    public var title: String
    public var artist: String
    public var lyrics: [LyricLine]
    public var duration: TimeInterval

    public init(
        id: UUID = UUID(),
        title: String,
        artist: String,
        lyrics: [LyricLine],
        duration: TimeInterval = 0
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.lyrics = lyrics
        self.duration = duration > 0 ? duration : max((lyrics.last?.time ?? 0) + 6.0, 15.0)
    }
}

// MARK: - Verse / Chunk Pacing (Budget-Friendly CarPlay Engine)

public nonisolated enum LyricPacingMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case lineByLine
    case verseChunks

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .lineByLine: return "Line by Line"
        case .verseChunks: return "Verse Chunks"
        }
    }
}

public nonisolated enum SpotifyPollMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case responsive
    case batterySaver

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .responsive: return "Responsive (3.5s)"
        case .batterySaver: return "Saver (8s)"
        }
    }

    public var activeInterval: TimeInterval {
        switch self {
        case .responsive: return 3.5
        case .batterySaver: return 8.0
        }
    }

    public var pausedInterval: TimeInterval {
        switch self {
        case .responsive: return 5.0
        case .batterySaver: return 6.0
        }
    }
}

public nonisolated struct LyricChunk: Identifiable, Equatable, Hashable, Sendable {
    public let id: Int
    public let startTime: TimeInterval
    public let primaryLine: String
    public let secondaryLine: String
    public let tertiaryLine: String

    public init(
        id: Int,
        startTime: TimeInterval,
        primaryLine: String,
        secondaryLine: String = "",
        tertiaryLine: String = ""
    ) {
        self.id = id
        self.startTime = startTime
        self.primaryLine = primaryLine
        self.secondaryLine = secondaryLine
        self.tertiaryLine = tertiaryLine
    }

    public var lastLine: String {
        if !tertiaryLine.isEmpty { return tertiaryLine }
        if !secondaryLine.isEmpty { return secondaryLine }
        return primaryLine
    }
}

public nonisolated enum LyricChunker {
    /// Groups sorted `[LyricLine]` into readable chunks within `minSpacing` and a character budget
    /// so long verses stand on their own without truncation and no lyric lines are ever dropped.
    public static func buildChunks(
        from lyrics: [LyricLine],
        minSpacing: TimeInterval = 8.0,
        maxLinesPerChunk: Int = 2,
        maxPrimaryChars: Int = 48,
        maxCombinedChars: Int = 88
    ) -> [LyricChunk] {
        let sorted = lyrics.sorted { $0.time < $1.time }
        guard !sorted.isEmpty else { return [] }

        let clampedMaxLines = min(max(maxLinesPerChunk, 1), 3)
        var chunks: [LyricChunk] = []
        var index = 0

        while index < sorted.count {
            let chunkStart = sorted[index].time
            let firstText = sorted[index].text
            var collected: [String] = [firstText]
            var totalChars = firstText.count
            index += 1

            if firstText.count <= maxPrimaryChars {
                while index < sorted.count, collected.count < clampedMaxLines {
                    let nextLine = sorted[index]
                    let fitsTime = nextLine.time - chunkStart < minSpacing
                    let fitsLength = totalChars + nextLine.text.count <= maxCombinedChars
                    if fitsTime && fitsLength {
                        collected.append(nextLine.text)
                        totalChars += nextLine.text.count
                        index += 1
                    } else {
                        break
                    }
                }
            }

            chunks.append(
                LyricChunk(
                    id: chunks.count,
                    startTime: chunkStart,
                    primaryLine: collected.indices.contains(0) ? collected[0] : "",
                    secondaryLine: collected.indices.contains(1) ? collected[1] : "",
                    tertiaryLine: collected.indices.contains(2) ? collected[2] : ""
                )
            )
        }

        return chunks
    }

    /// Binary search for the active `LyricChunk` at `time`, returning previous, active, and next chunks.
    public static func resolveChunk(
        in chunks: [LyricChunk],
        at time: TimeInterval
    ) -> (chunk: LyricChunk?, nextChunk: LyricChunk?) {
        let resolved = resolveChunkWindow(in: chunks, at: time)
        return (resolved.current, resolved.next)
    }

    public static func resolveChunkWindow(
        in chunks: [LyricChunk],
        at time: TimeInterval
    ) -> (previous: LyricChunk?, current: LyricChunk?, next: LyricChunk?) {
        guard !chunks.isEmpty else { return (nil, nil, nil) }
        let safeTime = max(0, time)

        if safeTime < chunks[0].startTime {
            return (nil, nil, chunks[0])
        }

        var low = 0
        var high = chunks.count - 1
        var active = 0
        while low <= high {
            let mid = low + (high - low) / 2
            if chunks[mid].startTime <= safeTime {
                active = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }

        let prev = active > 0 ? chunks[active - 1] : nil
        let next = active + 1 < chunks.count ? chunks[active + 1] : nil
        return (prev, chunks[active], next)
    }

    /// Maps the active chunk into `(previous, current, next)` display lines so `primaryLine`
    /// is always in `current` and never hidden on compact 2-line CarPlay tiles.
    public static func displayLines(
        in chunks: [LyricChunk],
        at time: TimeInterval,
        fallbackTitle: String
    ) -> (previous: String, current: String, next: String) {
        let (prev, active, upcoming) = resolveChunkWindow(in: chunks, at: time)
        if let chunk = active {
            let nextLine = chunk.secondaryLine.isEmpty
                ? (upcoming?.primaryLine ?? "")
                : chunk.secondaryLine
            return (
                previous: prev?.lastLine ?? "",
                current: chunk.primaryLine,
                next: nextLine
            )
        } else if let first = upcoming {
            return (
                previous: "",
                current: "♪  \(first.primaryLine)",
                next: first.secondaryLine
            )
        }
        return ("", fallbackTitle, "")
    }

    /// Single shared O(log n) binary search over sorted `[LyricLine]` used by app sync and widget timelines.
    public static func resolveLineWindow(
        in lyrics: [LyricLine],
        at time: TimeInterval
    ) -> (index: Int?, previous: String, current: String, next: String) {
        guard !lyrics.isEmpty else { return (nil, "", "", "") }
        let safeTime = max(0, time)

        if safeTime < lyrics[0].time {
            return (nil, "", "", lyrics[0].text)
        }

        var low = 0
        var high = lyrics.count - 1
        var active = 0
        while low <= high {
            let mid = low + (high - low) / 2
            if lyrics[mid].time <= safeTime {
                active = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }

        let prev = active > 0 ? lyrics[active - 1].text : ""
        let curr = lyrics[active].text
        let next = active + 1 < lyrics.count ? lyrics[active + 1].text : ""
        return (active, prev, curr, next)
    }
}

// MARK: - ActivityKit Attributes

public nonisolated struct KaraokeAttributes: Sendable {
    public nonisolated struct ContentState: Codable, Hashable, Sendable {
        public var previousLine: String
        public var currentLine: String
        public var nextLine: String
        public var songTitle: String
        public var artist: String
        public var isPlaying: Bool
        public var fontScale: Double
        public var maxVisibleLines: Int
        /// Effective wall-clock date when track time `0:00` started (nil when paused/idle).
        public var playbackStartDate: Date?
        public var trackDuration: TimeInterval

        public init(
            previousLine: String,
            currentLine: String,
            nextLine: String,
            songTitle: String,
            artist: String,
            isPlaying: Bool = true,
            fontScale: Double = 1.0,
            maxVisibleLines: Int = 2,
            playbackStartDate: Date? = nil,
            trackDuration: TimeInterval = 0
        ) {
            self.previousLine = previousLine
            self.currentLine = currentLine
            self.nextLine = nextLine
            self.songTitle = songTitle
            self.artist = artist
            self.isPlaying = isPlaying
            self.fontScale = fontScale
            self.maxVisibleLines = maxVisibleLines
            self.playbackStartDate = playbackStartDate
            self.trackDuration = trackDuration
        }
    }

    public var songID: String

    public init(songID: String) {
        self.songID = songID
    }
}

#if os(iOS)
extension KaraokeAttributes: ActivityAttributes {}
#endif

// MARK: - Display Settings & Shared Playback Snapshot

public nonisolated enum PreviewAppearance: String, Codable, CaseIterable, Identifiable, Sendable {
    case dark
    case light

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .dark: return "Dark"
        case .light: return "Light"
        }
    }
}

public nonisolated struct KaraokeDisplaySettings: Codable, Hashable, Sendable {
    /// Multiplier applied to base lyric font sizes (0.85...1.45).
    public var fontScale: Double
    /// Maximum number of lyric lines shown at once (1, 2, or 3).
    public var lineCount: Int
    /// Light or dark preview mode in Settings.
    public var previewAppearance: PreviewAppearance
    /// Sync buffer adjustment in milliseconds (-3000...+3000).
    /// Positive shifts lyrics earlier (fixes lyrics arriving late); negative delays lyrics.
    public var syncOffsetMs: Int
    /// Pacing mode for CarPlay Live Activity & Widget (`lineByLine` default; `verseChunks` for long drives).
    public var pacingMode: LyricPacingMode
    /// Spotify polling cadence (`responsive` default; `batterySaver` for lower request rate).
    public var spotifyPollMode: SpotifyPollMode

    public init(
        fontScale: Double = 1.0,
        lineCount: Int = 2,
        previewAppearance: PreviewAppearance = .dark,
        syncOffsetMs: Int = 0,
        pacingMode: LyricPacingMode = .lineByLine,
        spotifyPollMode: SpotifyPollMode = .responsive
    ) {
        self.fontScale = min(max(fontScale, 0.85), 1.45)
        self.lineCount = min(max(lineCount, 1), 3)
        self.previewAppearance = previewAppearance
        self.syncOffsetMs = min(max(syncOffsetMs, -3000), 3000)
        self.pacingMode = pacingMode
        self.spotifyPollMode = spotifyPollMode
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawScale = try container.decodeIfPresent(Double.self, forKey: .fontScale) ?? 1.0
        let rawLines = try container.decodeIfPresent(Int.self, forKey: .lineCount) ?? 2
        let rawTheme = try container.decodeIfPresent(PreviewAppearance.self, forKey: .previewAppearance) ?? .dark
        let rawOffset = try container.decodeIfPresent(Int.self, forKey: .syncOffsetMs) ?? 0
        let rawPacing = try container.decodeIfPresent(LyricPacingMode.self, forKey: .pacingMode) ?? .lineByLine
        let rawPoll = try container.decodeIfPresent(SpotifyPollMode.self, forKey: .spotifyPollMode) ?? .responsive
        self.init(
            fontScale: rawScale,
            lineCount: rawLines,
            previewAppearance: rawTheme,
            syncOffsetMs: rawOffset,
            pacingMode: rawPacing,
            spotifyPollMode: rawPoll
        )
    }

    public var syncOffsetSeconds: TimeInterval {
        Double(syncOffsetMs) / 1000.0
    }

    public static let `default` = KaraokeDisplaySettings()
}

public nonisolated struct KaraokePlaybackSnapshot: Codable, Hashable, Sendable {
    public var song: Song?
    public var currentLineIndex: Int?
    public var previousLine: String
    public var currentLine: String
    public var nextLine: String
    public var isPlaying: Bool
    /// Effective wall-clock date corresponding to track time `0:00` (already incorporates `syncOffsetMs`).
    public var playbackStartDate: Date?
    public var playbackTime: TimeInterval
    public var updatedAt: Date

    public init(
        song: Song? = nil,
        currentLineIndex: Int? = nil,
        previousLine: String = "",
        currentLine: String = "",
        nextLine: String = "",
        isPlaying: Bool = false,
        playbackStartDate: Date? = nil,
        playbackTime: TimeInterval = 0,
        updatedAt: Date = Date()
    ) {
        self.song = song
        self.currentLineIndex = currentLineIndex
        self.previousLine = previousLine
        self.currentLine = currentLine
        self.nextLine = nextLine
        self.isPlaying = isPlaying
        self.playbackStartDate = playbackStartDate
        self.playbackTime = playbackTime
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.song = try container.decodeIfPresent(Song.self, forKey: .song)
        self.currentLineIndex = try container.decodeIfPresent(Int.self, forKey: .currentLineIndex)
        self.previousLine = try container.decodeIfPresent(String.self, forKey: .previousLine) ?? ""
        self.currentLine = try container.decodeIfPresent(String.self, forKey: .currentLine) ?? ""
        self.nextLine = try container.decodeIfPresent(String.self, forKey: .nextLine) ?? ""
        self.isPlaying = try container.decodeIfPresent(Bool.self, forKey: .isPlaying) ?? false
        self.playbackTime = try container.decodeIfPresent(TimeInterval.self, forKey: .playbackTime) ?? 0
        self.updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
        if let storedStart = try container.decodeIfPresent(Date.self, forKey: .playbackStartDate) {
            self.playbackStartDate = storedStart
        } else if self.isPlaying {
            self.playbackStartDate = self.updatedAt.addingTimeInterval(-self.playbackTime)
        } else {
            self.playbackStartDate = nil
        }
    }

    public var resolvedPlaybackStartDate: Date? {
        guard isPlaying else { return nil }
        return playbackStartDate ?? updatedAt.addingTimeInterval(-playbackTime)
    }

    public static let empty = KaraokePlaybackSnapshot()
}
