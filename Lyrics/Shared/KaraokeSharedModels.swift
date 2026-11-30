//
//  KaraokeSharedModels.swift
//  LyricsExtension (Shared between Car kareoke and LyricsExtension)
//
//  NOTE: Identical copy of Car kareoke/Shared/KaraokeSharedModels.swift so both
//  folder-synchronized targets compile without modifying Car kareoke.xcodeproj.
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
        /// Enables system-rendered live progress bars inside the Live Activity even when suspended.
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

    public init(
        fontScale: Double = 1.0,
        lineCount: Int = 2,
        previewAppearance: PreviewAppearance = .dark,
        syncOffsetMs: Int = 0
    ) {
        self.fontScale = min(max(fontScale, 0.85), 1.45)
        self.lineCount = min(max(lineCount, 1), 3)
        self.previewAppearance = previewAppearance
        self.syncOffsetMs = min(max(syncOffsetMs, -3000), 3000)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawScale = try container.decodeIfPresent(Double.self, forKey: .fontScale) ?? 1.0
        let rawLines = try container.decodeIfPresent(Int.self, forKey: .lineCount) ?? 2
        let rawTheme = try container.decodeIfPresent(PreviewAppearance.self, forKey: .previewAppearance) ?? .dark
        let rawOffset = try container.decodeIfPresent(Int.self, forKey: .syncOffsetMs) ?? 0
        self.init(
            fontScale: rawScale,
            lineCount: rawLines,
            previewAppearance: rawTheme,
            syncOffsetMs: rawOffset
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
    /// Widgets compute every future lyric line's exact display date as `playbackStartDate + line.time`.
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

    /// Resolves the canonical wall-clock start date for track `t = 0:00` when playing.
    public var resolvedPlaybackStartDate: Date? {
        guard isPlaying else { return nil }
        return playbackStartDate ?? updatedAt.addingTimeInterval(-playbackTime)
    }

    public static let empty = KaraokePlaybackSnapshot()
}
