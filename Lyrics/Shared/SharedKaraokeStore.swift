//
//  SharedKaraokeStore.swift
//  LyricsExtension (Shared between Car kareoke and LyricsExtension)
//
//  Identical copy of Car kareoke/Shared/SharedKaraokeStore.swift so both
//  folder-synchronized targets compile without modifying Car kareoke.xcodeproj.
//

import Foundation

public nonisolated final class SharedKaraokeStore: Sendable {
    public static let shared = SharedKaraokeStore()

    private enum Keys {
        static let playbackSnapshot = "carkaraoke.playbackSnapshot.v1"
        static let displaySettings = "carkaraoke.displaySettings.v1"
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
        guard let data = defaults.data(forKey: Keys.displaySettings) else {
            return .default
        }
        return (try? JSONDecoder().decode(KaraokeDisplaySettings.self, from: data)) ?? .default
    }
}
