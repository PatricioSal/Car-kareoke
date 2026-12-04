//
//  AppleMusicMonitor.swift
//  Car kareoke
//
//  Monitors Apple Music "Now Playing" metadata and live playback position via
//  MPMusicPlayerController.systemMusicPlayer without interrupting audio playback.
//  Uses a background-safe DispatchSourceTimer heartbeat so track changes and seeks
//  are caught even while the iPhone screen is locked in the car.
//

import Combine
import Foundation
import MediaPlayer

@MainActor
public final class AppleMusicMonitor: ObservableObject {
    @Published public private(set) var isAuthorized: Bool = false
    @Published public private(set) var authorizationLabel: String = "Not Connected"
    @Published public private(set) var isMonitoring: Bool = false
    @Published public private(set) var latestTrack: ExternalTrackInfo?
    @Published public private(set) var statusMessage: String = "Connect Apple Music to sync lyrics automatically."

    public var onTrackUpdate: ((ExternalTrackInfo?) -> Void)?

    #if os(iOS)
    private var itemObserver: NSObjectProtocol?
    private var stateObserver: NSObjectProtocol?
    private var heartbeatTimer: DispatchSourceTimer?
    #endif

    public init() {
        refreshAuthorizationStatus()
    }

    deinit {
        #if os(iOS)
        if let observer = itemObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = stateObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        heartbeatTimer?.cancel()
        #endif
    }

    public func refreshAuthorizationStatus() {
        #if os(iOS)
        switch MPMediaLibrary.authorizationStatus() {
        case .authorized:
            isAuthorized = true
            authorizationLabel = "Connected"
        case .denied:
            isAuthorized = false
            authorizationLabel = "Denied in Settings"
        case .restricted:
            isAuthorized = false
            authorizationLabel = "Restricted"
        case .notDetermined:
            isAuthorized = false
            authorizationLabel = "Not Connected"
        @unknown default:
            isAuthorized = false
            authorizationLabel = "Unknown"
        }
        #else
        isAuthorized = false
        authorizationLabel = "iOS Only"
        #endif
    }

    public func requestAuthorization() async -> Bool {
        #if os(iOS)
        let status = await withCheckedContinuation { continuation in
            MPMediaLibrary.requestAuthorization { newStatus in
                continuation.resume(returning: newStatus)
            }
        }
        refreshAuthorizationStatus()
        if status == .authorized {
            statusMessage = "Apple Music connected. Play any song in the Music app."
            return true
        } else {
            statusMessage = "Enable Media & Apple Music access in iOS Settings > CarKaraoke."
            return false
        }
        #else
        statusMessage = "Apple Music monitoring requires an iOS device."
        return false
        #endif
    }

    public func startMonitoring() {
        #if os(iOS)
        guard isAuthorized else {
            statusMessage = "Tap Connect Apple Music first."
            return
        }
        stopMonitoring()

        let player = MPMusicPlayerController.systemMusicPlayer
        player.beginGeneratingPlaybackNotifications()

        let center = NotificationCenter.default
        itemObserver = center.addObserver(
            forName: .MPMusicPlayerControllerNowPlayingItemDidChange,
            object: player,
            queue: .main
        ) { [weak self] _ in
            let monitor = self
            Task { @MainActor in monitor?.pollSystemPlayer() }
        }

        stateObserver = center.addObserver(
            forName: .MPMusicPlayerControllerPlaybackStateDidChange,
            object: player,
            queue: .main
        ) { [weak self] _ in
            let monitor = self
            Task { @MainActor in monitor?.pollSystemPlayer() }
        }

        // Background-safe 1.5s heartbeat catches seeks and track changes reliably in CarPlay.
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .milliseconds(1500), repeating: .milliseconds(1500), leeway: .milliseconds(200))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.pollSystemPlayer()
            }
        }
        timer.resume()
        heartbeatTimer = timer

        isMonitoring = true
        pollSystemPlayer()
        #else
        statusMessage = "Apple Music monitoring requires an iOS device."
        #endif
    }

    public func stopMonitoring() {
        #if os(iOS)
        if isMonitoring {
            MPMusicPlayerController.systemMusicPlayer.endGeneratingPlaybackNotifications()
        }
        if let observer = itemObserver {
            NotificationCenter.default.removeObserver(observer)
            itemObserver = nil
        }
        if let observer = stateObserver {
            NotificationCenter.default.removeObserver(observer)
            stateObserver = nil
        }
        heartbeatTimer?.cancel()
        heartbeatTimer = nil
        #endif
        isMonitoring = false
    }

    /// Reads the exact current playback time directly from Apple Music.
    public var currentPlaybackTime: TimeInterval {
        #if os(iOS)
        let raw = MPMusicPlayerController.systemMusicPlayer.currentPlaybackTime
        if raw.isFinite && raw >= 0 {
            return raw
        }
        #endif
        return latestTrack?.estimatedCurrentTime() ?? 0
    }

    /// Preserves `playbackStartDate` across 1.5s heartbeats within a 0.45s deadband so
    /// the Live Activity `ProgressView(timerInterval:)` isn't torn down and rebuilt every line.
    internal nonisolated static func stabilizedTrack(
        _ incoming: ExternalTrackInfo,
        previous: ExternalTrackInfo?
    ) -> ExternalTrackInfo {
        guard let previous,
              previous.trackKey == incoming.trackKey,
              previous.isPlaying,
              incoming.isPlaying,
              let previousStart = previous.playbackStartDate,
              let incomingStart = incoming.playbackStartDate,
              abs(incomingStart.timeIntervalSince(previousStart)) < 0.45 else {
            return incoming
        }
        return ExternalTrackInfo(
            source: incoming.source,
            title: incoming.title,
            artist: incoming.artist,
            album: incoming.album,
            duration: incoming.duration,
            progress: incoming.progress,
            isPlaying: incoming.isPlaying,
            capturedAt: incoming.capturedAt,
            playbackStartDate: previousStart
        )
    }

    public func pollSystemPlayer() {
        #if os(iOS)
        let player = MPMusicPlayerController.systemMusicPlayer
        guard let item = player.nowPlayingItem,
              let title = item.title, !title.isEmpty else {
            latestTrack = nil
            statusMessage = "Waiting for Apple Music playback…"
            onTrackUpdate?(nil)
            return
        }

        let artist = item.artist ?? item.albumArtist ?? "Unknown Artist"
        let duration = item.playbackDuration > 0 ? item.playbackDuration : 180.0
        let rawTime = player.currentPlaybackTime
        let progress = (rawTime.isFinite && rawTime >= 0) ? rawTime : 0
        let playing = player.playbackState == .playing

        let rawInfo = ExternalTrackInfo(
            source: .appleMusic,
            title: title,
            artist: artist,
            album: item.albumTitle,
            duration: duration,
            progress: progress,
            isPlaying: playing,
            capturedAt: Date()
        )
        let info = Self.stabilizedTrack(rawInfo, previous: latestTrack)

        latestTrack = info
        statusMessage = playing
            ? "Following Apple Music: \(title)"
            : "Apple Music paused: \(title)"
        onTrackUpdate?(info)
        #endif
    }
}
