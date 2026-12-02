//
//  SharedKaraokeStore.swift
//  Car kareoke (Shared between Car kareoke and LyricsExtension)
//
//  Shares current song, lyrics, playback snapshot, and display/sync settings via
//  App Group UserDefaults(suiteName:).
//

import Foundation

public nonisolated final class SharedKaraokeStore: Sendable {
    public static let shared = SharedKaraokeStore()

    private enum Keys {
        static let playbackSnapshot = "carkaraoke.playbackSnapshot.v1"
        static let displaySettings = "carkaraoke.displaySettings.v2"
        static let legacyDisplaySettings = "carkaraoke.displaySettings.v1"
    }

    private let suiteName: String

    public init(suiteName: String = AppGroupConfig.suiteName) {
        self.suiteName = suiteName
    }

    public var isAppGroupAvailable: Bool {
        UserDefaults(suiteName: suiteName) != nil
    }

    private var defaults: UserDefaults {
        UserDefaults(suiteName: suiteName) ?? .standard
    }

    public func savePlaybackSnapshot(_ snapshot: KaraokePlaybackSnapshot) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(snapshot) {
            defaults.set(data, forKey: Keys.playbackSnapshot)
        }
    }

    public func loadPlaybackSnapshot() -> KaraokePlaybackSnapshot {
        guard let data = defaults.data(forKey: Keys.playbackSnapshot) else {
            return .empty
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(KaraokePlaybackSnapshot.self, from: data)) ?? .empty
    }

    public func saveDisplaySettings(_ settings: KaraokeDisplaySettings) {
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: Keys.displaySettings)
        }
    }

    public func loadDisplaySettings() -> KaraokeDisplaySettings {
        if let data = defaults.data(forKey: Keys.displaySettings),
           let decoded = try? JSONDecoder().decode(KaraokeDisplaySettings.self, from: data) {
            return decoded
        }
        // One-time migration from v1: preserve typography/offset while resetting pacing to lineByLine.
        if let legacyData = defaults.data(forKey: Keys.legacyDisplaySettings),
           let legacy = try? JSONDecoder().decode(KaraokeDisplaySettings.self, from: legacyData) {
            let migrated = KaraokeDisplaySettings(
                fontScale: legacy.fontScale,
                lineCount: legacy.lineCount,
                previewAppearance: legacy.previewAppearance,
                syncOffsetMs: legacy.syncOffsetMs,
                pacingMode: .lineByLine,
                spotifyPollMode: .responsive
            )
            saveDisplaySettings(migrated)
            return migrated
        }
        return .default
    }
}
