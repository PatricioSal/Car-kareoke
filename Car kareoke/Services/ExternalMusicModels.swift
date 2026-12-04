//
//  ExternalMusicModels.swift
//  Car kareoke
//
//  Models for connected streaming sources (Apple Music & Spotify)
//  and synced lyrics providers (LRCLIB & optional Musixmatch).
//

import Foundation

public nonisolated enum PlaybackSource: String, Codable, CaseIterable, Identifiable, Sendable {
    case appleMusic
    case spotify

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .appleMusic: return "Apple Music"
        case .spotify: return "Spotify"
        }
    }
}

public nonisolated enum SourcePriorityPreference: String, Codable, CaseIterable, Identifiable, Sendable {
    case spotify
    case appleMusic
    case lastUsed

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .spotify: return "Spotify"
        case .appleMusic: return "Apple Music"
        case .lastUsed: return "Last used"
        }
    }
}

public nonisolated enum LyricsProviderPreference: String, Codable, CaseIterable, Identifiable, Sendable {
    case lrclibOnly
    case musixmatchThenLRCLIB

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .lrclibOnly: return "LRCLIB (Free, No Key)"
        case .musixmatchThenLRCLIB: return "Musixmatch Key + LRCLIB Fallback"
        }
    }
}

public nonisolated struct ExternalTrackInfo: Equatable, Hashable, Sendable {
    public let source: PlaybackSource
    public let title: String
    public let artist: String
    public let album: String?
    public let duration: TimeInterval
    /// Progress snapshot at `capturedAt` (used directly when paused).
    public let progress: TimeInterval
    public let isPlaying: Bool
    public let capturedAt: Date
    /// Canonical wall-clock timestamp when track time `0:00` began (`capturedAt - progress`).
    /// Allows drift-free elapsed calculation (`now - playbackStartDate`) without continuous polling.
    public let playbackStartDate: Date?

    public init(
        source: PlaybackSource,
        title: String,
        artist: String,
        album: String? = nil,
        duration: TimeInterval,
        progress: TimeInterval,
        isPlaying: Bool,
        capturedAt: Date = Date(),
        playbackStartDate: Date? = nil
    ) {
        let safeDuration = max(duration, 1.0)
        let safeProgress = min(max(0, progress), safeDuration)
        self.source = source
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = safeDuration
        self.progress = safeProgress
        self.isPlaying = isPlaying
        self.capturedAt = capturedAt
        if let explicitStart = playbackStartDate {
            self.playbackStartDate = isPlaying ? explicitStart : nil
        } else {
            self.playbackStartDate = isPlaying ? capturedAt.addingTimeInterval(-safeProgress) : nil
        }
    }

    /// Stable identity key for detecting track changes without false positives on time ticks.
    public var trackKey: String {
        "\(source.rawValue)|\(title.lowercased())|\(artist.lowercased())"
    }

    /// Computes live playback position from `playbackStartDate + elapsed` when playing,
    /// or returns the frozen `progress` when paused.
    public func estimatedCurrentTime(at now: Date = Date()) -> TimeInterval {
        guard isPlaying, let start = playbackStartDate else {
            return min(progress, duration)
        }
        let elapsed = max(0, now.timeIntervalSince(start))
        return min(elapsed, duration)
    }

    /// Effective start date shifted by the user's sync buffer (`syncOffsetSeconds`).
    /// Positive `syncOffsetSeconds` shifts the start date earlier so lyrics advance sooner.
    public func effectiveStartDate(syncOffsetSeconds: TimeInterval) -> Date? {
        guard let start = playbackStartDate else { return nil }
        return start.addingTimeInterval(-syncOffsetSeconds)
    }

    /// Returns a copy pinned to `playbackStartDate` while optionally retaining an earlier `progress`/`capturedAt`.
    internal func anchoring(
        playbackStartDate: Date,
        progress: TimeInterval? = nil,
        capturedAt: Date? = nil
    ) -> ExternalTrackInfo {
        ExternalTrackInfo(
            source: source,
            title: title,
            artist: artist,
            album: album,
            duration: duration,
            progress: progress ?? self.progress,
            isPlaying: isPlaying,
            capturedAt: capturedAt ?? self.capturedAt,
            playbackStartDate: playbackStartDate
        )
    }
}

public nonisolated struct LyricsFetchResult: Equatable, Hashable, Sendable {
    public let title: String
    public let artist: String
    public let lines: [LyricLine]
    public let providerName: String
    public let isTimeSynced: Bool

    public init(
        title: String,
        artist: String,
        lines: [LyricLine],
        providerName: String,
        isTimeSynced: Bool
    ) {
        self.title = title
        self.artist = artist
        self.lines = lines
        self.providerName = providerName
        self.isTimeSynced = isTimeSynced
    }
}
