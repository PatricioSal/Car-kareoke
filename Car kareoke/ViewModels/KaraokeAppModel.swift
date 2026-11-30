//
//  KaraokeAppModel.swift
//  Car kareoke
//
//  Streamlined coordinator connecting Apple Music, Spotify, LRCLIB/Musixmatch
//  synced lyrics lookup, LyricSyncEngine (playbackStartDate + elapsed + ms buffer),
//  single-session LiveActivityManager, App Group persistence, and budget-safe
//  WidgetKit timeline reloads. Uses NO silent audio.
//

import Combine
import Foundation
import WidgetKit
#if canImport(UIKit)
import UIKit
#endif

public enum AppTab: Hashable {
    case player
    case connect
    case settings
}

@MainActor
public final class KaraokeAppModel: ObservableObject {
    @Published public var currentSong: Song?
    @Published public var settings: KaraokeDisplaySettings
    @Published public var selectedTab: AppTab = .player
    @Published public var alertMessage: String?

    @Published public private(set) var activeSource: PlaybackSource?
    @Published public private(set) var externalTrack: ExternalTrackInfo?
    @Published public private(set) var isFetchingLyrics: Bool = false
    @Published public private(set) var isResyncing: Bool = false
    @Published public private(set) var lastResyncDate: Date?
    @Published public private(set) var lyricsSourceNote: String = ""
    @Published public private(set) var widgetReloadCount: Int = 0

    /// Optional passenger mode: keeps the iPhone screen awake while CarKaraoke is visible
    /// so Spotify polling & CarPlay Live Activity updates continue without needing an APNs backend.
    @Published public var keepScreenAwake: Bool {
        didSet {
            UserDefaults.standard.set(keepScreenAwake, forKey: Self.keepAwakePrefKey)
            applyIdleTimerSetting()
        }
    }

    @Published public var lyricsProviderPreference: LyricsProviderPreference {
        didSet {
            UserDefaults.standard.set(lyricsProviderPreference.rawValue, forKey: Self.providerPrefKey)
        }
    }
    @Published public var musixmatchAPIKey: String {
        didSet {
            KeychainStore.save(musixmatchAPIKey, for: .musixmatchAPIKey)
        }
    }

    public let syncEngine = LyricSyncEngine()
    public let liveActivityManager = LiveActivityManager()
    public let appleMusicMonitor = AppleMusicMonitor()
    public let spotifyClient = SpotifyClient()
    public let lyricsService = LyricsLookupService()

    private let store: SharedKaraokeStore
    private var cancellables: Set<AnyCancellable> = []
    private var lastFetchedTrackKey: String?
    private var lyricsFetchTask: Task<Void, Never>?

    #if canImport(UIKit)
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var backgroundObserver: NSObjectProtocol?
    private var foregroundObserver: NSObjectProtocol?
    #endif

    private static let providerPrefKey = "carkaraoke.lyricsProviderPreference.v1"
    private static let keepAwakePrefKey = "carkaraoke.keepScreenAwake.v1"

    public init(store: SharedKaraokeStore = .shared) {
        self.store = store
        self.settings = store.loadDisplaySettings()
        self.keepScreenAwake = UserDefaults.standard.bool(forKey: Self.keepAwakePrefKey)

        if let savedRaw = UserDefaults.standard.string(forKey: Self.providerPrefKey),
           let pref = LyricsProviderPreference(rawValue: savedRaw) {
            self.lyricsProviderPreference = pref
        } else {
            self.lyricsProviderPreference = .lrclibOnly
        }
        self.musixmatchAPIKey = KeychainStore.load(.musixmatchAPIKey) ?? ""

        wireCallbacks()
        observeAppLifecycle()
        applyIdleTimerSetting()

        // Auto-resume Apple Music or Spotify monitoring if already authorized.
        if appleMusicMonitor.isAuthorized {
            followAppleMusic(switchToPlayer: false)
        } else if spotifyClient.isConnected {
            followSpotify(switchToPlayer: false)
        }
    }

    deinit {
        #if canImport(UIKit)
        if let observer = backgroundObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = foregroundObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        #endif
    }

    // MARK: - Playback Time (Computed from Playback Start Timestamp + Elapsed)

    public var isCurrentlyPlaying: Bool {
        externalTrack?.isPlaying ?? false
    }

    public var currentDuration: TimeInterval {
        max(externalTrack?.duration ?? currentSong?.duration ?? 180.0, 1.0)
    }

    /// Raw playback position computed from `playbackStartDate + elapsed` (Spotify)
    /// or `MPMusicPlayerController.systemMusicPlayer.currentPlaybackTime` (Apple Music).
    public var rawPlaybackTime: TimeInterval {
        switch activeSource {
        case .appleMusic:
            return appleMusicMonitor.currentPlaybackTime
        case .spotify:
            return spotifyClient.currentPlaybackTime
        case nil:
            return 0
        }
    }

    /// Playback position adjusted by the user's sync buffer (`syncOffsetMs`).
    public var adjustedPlaybackTime: TimeInterval {
        max(0, rawPlaybackTime + settings.syncOffsetSeconds)
    }

    /// Effective wall-clock date corresponding to track `0:00` (already shifted by `syncOffsetMs`),
    /// shared with both the CarPlay Widget timeline and the Live Activity progress bar.
    public var effectivePlaybackStartDate: Date? {
        guard isCurrentlyPlaying else { return nil }
        if activeSource == .spotify, let start = externalTrack?.effectiveStartDate(syncOffsetSeconds: settings.syncOffsetSeconds) {
            return start
        }
        return Date().addingTimeInterval(-adjustedPlaybackTime)
    }

    public var isAppGroupAvailable: Bool {
        store.isAppGroupAvailable
    }

    // MARK: - Apple Music & Spotify Connections

    public func connectAndFollowAppleMusic() async {
        let granted: Bool
        if appleMusicMonitor.isAuthorized {
            granted = true
        } else {
            granted = await appleMusicMonitor.requestAuthorization()
        }
        guard granted else {
            alertMessage = appleMusicMonitor.statusMessage
            return
        }
        followAppleMusic(switchToPlayer: true)
    }

    public func followAppleMusic(switchToPlayer: Bool = true) {
        spotifyClient.stopMonitoring()
        syncEngine.stopSyncing()
        lyricsFetchTask?.cancel()
        lastFetchedTrackKey = nil
        activeSource = .appleMusic
        lyricsSourceNote = "Listening for Apple Music…"
        applyIdleTimerSetting()

        // Start the persistent Live Activity while foregrounded so subsequent updates
        // reuse the active session cleanly.
        liveActivityManager.ensureRunning(with: buildStandbyContentState(source: .appleMusic))
        appleMusicMonitor.startMonitoring()

        if switchToPlayer {
            selectedTab = .player
        }
    }

    public func connectSpotifyWithOAuth() async {
        do {
            try await spotifyClient.connectWithOAuth()
            followSpotify(switchToPlayer: true)
        } catch {
            alertMessage = error.localizedDescription
        }
    }

    public func followSpotify(switchToPlayer: Bool = true) {
        guard spotifyClient.isConnected else {
            alertMessage = "Connect Spotify first before following playback."
            return
        }
        appleMusicMonitor.stopMonitoring()
        syncEngine.stopSyncing()
        lyricsFetchTask?.cancel()
        lastFetchedTrackKey = nil
        activeSource = .spotify
        lyricsSourceNote = "Checking Spotify playback…"
        applyIdleTimerSetting()

        liveActivityManager.ensureRunning(with: buildStandbyContentState(source: .spotify))
        spotifyClient.startMonitoring()

        if switchToPlayer {
            selectedTab = .player
        }
    }

    public func stopFollowing() {
        appleMusicMonitor.stopMonitoring()
        spotifyClient.stopMonitoring()
        endBackgroundGraceTask()
        lyricsFetchTask?.cancel()
        syncEngine.reset()
        liveActivityManager.stop()
        activeSource = nil
        externalTrack = nil
        currentSong = nil
        lastFetchedTrackKey = nil
        isFetchingLyrics = false
        lyricsSourceNote = ""
        applyIdleTimerSetting()
        persistSnapshot(reloadWidget: true)
    }

    // MARK: - Manual Resync & Sync Buffer

    /// Immediately re-queries Apple Music or Spotify, anchors `playbackStartDate`,
    /// applies `syncOffsetMs`, snaps the lyric line, and refreshes Live Activity + CarPlay Widget.
    public func resyncNow() async {
        guard let source = activeSource else {
            reloadWidgetTimeline()
            return
        }

        isResyncing = true
        defer { isResyncing = false }

        switch source {
        case .appleMusic:
            appleMusicMonitor.pollSystemPlayer()
        case .spotify:
            await spotifyClient.pollOnce()
        }

        let snappedTime = adjustedPlaybackTime
        syncEngine.update(for: snappedTime, forceNotify: true)

        if let song = currentSong {
            liveActivityManager.ensureRunning(with: buildContentState(for: song))
        } else {
            liveActivityManager.ensureRunning(with: buildStandbyContentState(source: source))
        }

        lastResyncDate = Date()
        persistSnapshot(reloadWidget: true)
    }

    /// Updates typography, line count, preview theme, or ms sync buffer immediately.
    public func updateSettings(_ newSettings: KaraokeDisplaySettings) {
        let clamped = KaraokeDisplaySettings(
            fontScale: newSettings.fontScale,
            lineCount: newSettings.lineCount,
            previewAppearance: newSettings.previewAppearance,
            syncOffsetMs: newSettings.syncOffsetMs
        )
        let offsetChanged = clamped.syncOffsetMs != settings.syncOffsetMs
        settings = clamped
        store.saveDisplaySettings(clamped)

        if offsetChanged, activeSource != nil {
            syncEngine.update(for: adjustedPlaybackTime, forceNotify: true)
        }

        if let song = currentSong, liveActivityManager.isActive {
            liveActivityManager.updateIfNeeded(
                state: buildContentState(for: song),
                forceImmediate: true
            )
        }
        persistSnapshot(reloadWidget: true)
    }

    public func reloadWidgetTimeline() {
        widgetReloadCount += 1
        WidgetCenter.shared.reloadTimelines(ofKind: AppGroupConfig.widgetKind)
    }

    public func clearLyricsCache() {
        lyricsService.clearCache()
        alertMessage = "Cleared cached lyrics."
    }

    // MARK: - Legitimate App Lifecycle & Short Background Grace Window

    private func observeAppLifecycle() {
        #if canImport(UIKit)
        let center = NotificationCenter.default

        backgroundObserver = center.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            let model = self
            Task { @MainActor in
                model?.handleDidEnterBackground()
            }
        }

        foregroundObserver = center.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            let model = self
            Task { @MainActor in
                model?.handleWillEnterForeground()
            }
        }
        #endif
    }

    private func handleDidEnterBackground() {
        guard activeSource != nil else { return }
        // Push one fresh snapshot with canonical `playbackStartDate` right as we background
        // so the Widget's pre-scheduled full-song timeline is anchored accurately.
        persistSnapshot(reloadWidget: true)

        #if canImport(UIKit)
        // Request Apple's legitimate short background execution window (~25–30s)
        // to let in-flight lyric fetches and immediate line transitions finish cleanly.
        endBackgroundGraceTask()
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "CarKaraokeLiveSync") { [weak self] in
            Task { @MainActor in
                self?.endBackgroundGraceTask()
            }
        }
        #endif
    }

    private func handleWillEnterForeground() {
        endBackgroundGraceTask()
        applyIdleTimerSetting()

        guard activeSource != nil else { return }
        // Immediately compute the exact current line from `playbackStartDate + elapsed`,
        // then confirm with Spotify / Apple Music in case the track changed while suspended.
        syncEngine.update(for: adjustedPlaybackTime, forceNotify: true)
        Task {
            await resyncNow()
        }
    }

    private func endBackgroundGraceTask() {
        #if canImport(UIKit)
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
        #endif
    }

    private func applyIdleTimerSetting() {
        #if canImport(UIKit)
        UIApplication.shared.isIdleTimerDisabled = keepScreenAwake && (activeSource != nil)
        #endif
    }

    // MARK: - External Track Sync Handling

    private func handleExternalTrackUpdate(_ track: ExternalTrackInfo?) {
        guard let source = activeSource else { return }

        let previousTrack = externalTrack
        externalTrack = track

        guard let track else {
            syncEngine.stopSyncing()
            if previousTrack != nil {
                liveActivityManager.updateIfNeeded(
                    state: buildStandbyContentState(source: source),
                    forceImmediate: true
                )
                persistSnapshot(reloadWidget: true)
            }
            return
        }

        // Track changed -> fetch synced lyrics automatically.
        if track.trackKey != lastFetchedTrackKey {
            lastFetchedTrackKey = track.trackKey
            fetchLyricsForExternalTrack(track)
            return
        }

        let liveAdjusted = adjustedPlaybackTime
        let drift = abs(liveAdjusted - syncEngine.currentTime)
        let playStateChanged = previousTrack?.isPlaying != track.isPlaying

        if track.isPlaying {
            startExternalSyncTimer(for: source)
        } else {
            syncEngine.stopSyncing()
            syncEngine.update(for: liveAdjusted, forceNotify: false)
        }

        // Only reload WidgetKit on actual play/pause transitions or significant seeks (> 2.5s)
        // so we preserve WidgetKit's daily budget (~40–70 reloads/24h).
        if playStateChanged || drift > 2.5 {
            if let song = currentSong {
                liveActivityManager.ensureRunning(with: buildContentState(for: song))
            }
            persistSnapshot(reloadWidget: true)
        }
    }

    private func fetchLyricsForExternalTrack(_ track: ExternalTrackInfo) {
        lyricsFetchTask?.cancel()
        isFetchingLyrics = true
        lyricsSourceNote = "Fetching lyrics…"

        let placeholderSong = Song(
            title: track.title,
            artist: track.artist,
            lyrics: [],
            duration: track.duration
        )
        currentSong = placeholderSong
        syncEngine.load(lyrics: [], at: adjustedPlaybackTime)
        liveActivityManager.ensureRunning(with: buildContentState(for: placeholderSong))

        let preference = lyricsProviderPreference
        let apiKey = musixmatchAPIKey

        lyricsFetchTask = Task { [weak self] in
            guard let self else { return }
            do {
                let result = try await self.lyricsService.fetchLyrics(
                    title: track.title,
                    artist: track.artist,
                    album: track.album,
                    duration: track.duration,
                    preference: preference,
                    musixmatchAPIKey: apiKey
                )
                guard !Task.isCancelled, self.lastFetchedTrackKey == track.trackKey else { return }

                let loadedSong = Song(
                    title: result.title,
                    artist: result.artist,
                    lyrics: result.lines,
                    duration: track.duration
                )

                self.isFetchingLyrics = false
                self.currentSong = loadedSong
                self.lyricsSourceNote = "\(result.providerName) • \(result.lines.count) lines"

                self.syncEngine.load(lyrics: loadedSong.lyrics, at: self.adjustedPlaybackTime)
                if self.externalTrack?.isPlaying == true {
                    self.startExternalSyncTimer(for: track.source)
                }

                self.liveActivityManager.ensureRunning(with: self.buildContentState(for: loadedSong))
                // Single widget timeline reload per song: the widget pre-schedules all upcoming lines.
                self.persistSnapshot(reloadWidget: true)
            } catch {
                guard !Task.isCancelled, self.lastFetchedTrackKey == track.trackKey else { return }
                self.isFetchingLyrics = false
                self.lyricsSourceNote = error.localizedDescription
                if let song = self.currentSong {
                    self.liveActivityManager.updateIfNeeded(
                        state: self.buildContentState(for: song),
                        forceImmediate: true
                    )
                }
                self.persistSnapshot(reloadWidget: true)
            }
        }
    }

    private func startExternalSyncTimer(for source: PlaybackSource) {
        syncEngine.startSyncing { [weak self] in
            guard let self else { return 0 }
            let baseTime: TimeInterval
            switch source {
            case .appleMusic:
                baseTime = self.appleMusicMonitor.currentPlaybackTime
            case .spotify:
                baseTime = self.spotifyClient.currentPlaybackTime
            }
            return max(0, baseTime + self.settings.syncOffsetSeconds)
        }
    }

    // MARK: - Wiring & Persistence

    private func wireCallbacks() {
        syncEngine.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        liveActivityManager.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        appleMusicMonitor.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        spotifyClient.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        appleMusicMonitor.onTrackUpdate = { [weak self] track in
            guard let self, self.activeSource == .appleMusic else { return }
            self.handleExternalTrackUpdate(track)
        }

        spotifyClient.onTrackUpdate = { [weak self] track in
            guard let self, self.activeSource == .spotify else { return }
            self.handleExternalTrackUpdate(track)
        }

        // Fires ONLY when the active lyric line changes.
        // Never reload WidgetKit here—the widget advances from its pre-scheduled timeline
        // anchored to `playbackStartDate`, preserving WidgetKit's daily budget.
        syncEngine.onWindowChange = { [weak self] _ in
            guard let self, let song = self.currentSong else { return }
            self.persistSnapshot(reloadWidget: false)
            self.liveActivityManager.updateIfNeeded(state: self.buildContentState(for: song))
        }
    }

    private func buildStandbyContentState(source: PlaybackSource) -> KaraokeAttributes.ContentState {
        KaraokeAttributes.ContentState(
            previousLine: "",
            currentLine: "Play any song in \(source.displayName)",
            nextLine: "Lyrics will sync automatically",
            songTitle: "CarKaraoke",
            artist: source.displayName,
            isPlaying: false,
            fontScale: settings.fontScale,
            maxVisibleLines: settings.lineCount,
            playbackStartDate: nil,
            trackDuration: 0
        )
    }

    private func buildContentState(for song: Song) -> KaraokeAttributes.ContentState {
        let activeLine: String
        if isFetchingLyrics {
            activeLine = "Loading synced lyrics…"
        } else if syncEngine.currentLine.isEmpty {
            activeLine = syncEngine.nextLine.isEmpty ? song.title : "♪  \(syncEngine.nextLine)"
        } else {
            activeLine = syncEngine.currentLine
        }

        return KaraokeAttributes.ContentState(
            previousLine: syncEngine.previousLine,
            currentLine: activeLine,
            nextLine: syncEngine.currentLine.isEmpty ? "" : syncEngine.nextLine,
            songTitle: song.title,
            artist: song.artist,
            isPlaying: isCurrentlyPlaying,
            fontScale: settings.fontScale,
            maxVisibleLines: settings.lineCount,
            playbackStartDate: effectivePlaybackStartDate,
            trackDuration: currentDuration
        )
    }

    private func persistSnapshot(reloadWidget: Bool) {
        let snapshot = KaraokePlaybackSnapshot(
            song: currentSong,
            currentLineIndex: syncEngine.currentLineIndex,
            previousLine: syncEngine.previousLine,
            currentLine: syncEngine.currentLine,
            nextLine: syncEngine.nextLine,
            isPlaying: isCurrentlyPlaying,
            playbackStartDate: effectivePlaybackStartDate,
            playbackTime: adjustedPlaybackTime,
            updatedAt: Date()
        )
        store.savePlaybackSnapshot(snapshot)

        if reloadWidget {
            reloadWidgetTimeline()
        }
    }
}
