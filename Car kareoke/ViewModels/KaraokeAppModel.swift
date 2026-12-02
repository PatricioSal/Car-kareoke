//
//  KaraokeAppModel.swift
//  Car kareoke
//
//  Streamlined coordinator connecting Apple Music, Spotify, LRCLIB/Musixmatch
//  synced lyrics lookup, One-Fetch Timeline with clean Pause/Resume,
//  LyricChunker budget-friendly CarPlay pacing, single-session LiveActivityManager,
//  App Group persistence, and single-reload-per-song WidgetKit timelines.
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
    @Published public private(set) var isManuallyPaused: Bool = false
    @Published public private(set) var lastResyncDate: Date?
    @Published public private(set) var lyricsSourceNote: String = ""
    @Published public private(set) var widgetReloadCount: Int = 0
    @Published public private(set) var widgetReloadsLast24Hours: Int = 0

    /// Keeps the iPhone screen awake while CarKaraoke is visible (default ON)
    /// so Spotify polling & CarPlay Live Activity updates continue without an APNs backend.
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
    @Published public var musixmatchAPIKey: String

    public let syncEngine = LyricSyncEngine()
    public let liveActivityManager = LiveActivityManager()
    public let appleMusicMonitor = AppleMusicMonitor()
    public let spotifyClient: SpotifyClient
    public let lyricsService = LyricsLookupService()

    private let store: SharedKaraokeStore
    private var cancellables: Set<AnyCancellable> = []
    private var lastFetchedTrackKey: String?
    private var lyricsFetchTask: Task<Void, Never>?
    private var settingsPublishTask: Task<Void, Never>?

    // Cached verse chunks for the active song (computed once per song / lineCount change)
    private var currentChunks: [LyricChunk] = []
    private var lastPushedLiveActivityChunkID: Int?

    // Manual Pause / Resume state so the user can freeze & resume the lyric timeline anytime
    private var manualPausedProgress: TimeInterval = 0
    private var manualResumeStartDate: Date?

    #if canImport(UIKit)
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var backgroundObserver: NSObjectProtocol?
    private var foregroundObserver: NSObjectProtocol?
    #endif

    private static let providerPrefKey = "carkaraoke.lyricsProviderPreference.v1"
    private static let keepAwakePrefKey = "carkaraoke.keepScreenAwake.v1"
    private static let widgetReloadHistoryKey = "carkaraoke.widgetReloadHistory.v1"

    public static let estimatedDailyWidgetReloadCap = 40
    public static let highHourlyLiveActivityThreshold = 120

    public init(
        store: SharedKaraokeStore = .shared,
        spotifyClient: SpotifyClient? = nil
    ) {
        self.store = store
        self.spotifyClient = spotifyClient ?? SpotifyClient()
        let loadedSettings = store.loadDisplaySettings()
        self.settings = loadedSettings
        self.spotifyClient.pollMode = loadedSettings.spotifyPollMode
        self.keepScreenAwake = (UserDefaults.standard.object(forKey: Self.keepAwakePrefKey) as? Bool) ?? true
        self.widgetReloadsLast24Hours = Self.prunedWidgetReloadTimestamps().count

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
        } else if self.spotifyClient.isConnected {
            followSpotify(switchToPlayer: false)
        }
    }

    deinit {
        settingsPublishTask?.cancel()
        lyricsFetchTask?.cancel()
        #if canImport(UIKit)
        if let observer = backgroundObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = foregroundObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        #endif
    }

    public func saveMusixmatchAPIKey() {
        KeychainStore.save(musixmatchAPIKey, for: .musixmatchAPIKey)
    }

    // MARK: - Playback Time (Computed from Playback Start Timestamp + Elapsed)

    public var isCurrentlyPlaying: Bool {
        guard !isManuallyPaused else { return false }
        return externalTrack?.isPlaying ?? false
    }

    public var currentDuration: TimeInterval {
        max(externalTrack?.duration ?? currentSong?.duration ?? 180.0, 1.0)
    }

    /// Raw playback position computed from `playbackStartDate + elapsed` (Spotify),
    /// manual resume anchor, or `MPMusicPlayerController` (Apple Music).
    public var rawPlaybackTime: TimeInterval {
        if isManuallyPaused {
            return min(max(0, manualPausedProgress - settings.syncOffsetSeconds), currentDuration)
        }
        if let resumeStart = manualResumeStartDate {
            let elapsed = max(0, Date().timeIntervalSince(resumeStart))
            return min(max(0, elapsed - settings.syncOffsetSeconds), currentDuration)
        }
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
        if isManuallyPaused {
            return min(max(0, manualPausedProgress), currentDuration)
        }
        if let resumeStart = manualResumeStartDate {
            return min(max(0, Date().timeIntervalSince(resumeStart)), currentDuration)
        }
        return max(0, rawPlaybackTime + settings.syncOffsetSeconds)
    }

    /// Effective wall-clock date corresponding to track `0:00` (already shifted by `syncOffsetMs`),
    /// shared with both the CarPlay Widget timeline and the Live Activity progress bar.
    public var effectivePlaybackStartDate: Date? {
        guard isCurrentlyPlaying else { return nil }
        if let resumeStart = manualResumeStartDate {
            return resumeStart
        }
        if activeSource == .spotify,
           let start = externalTrack?.effectiveStartDate(syncOffsetSeconds: settings.syncOffsetSeconds) {
            return start
        }
        return Date().addingTimeInterval(-adjustedPlaybackTime)
    }

    public var isAppGroupAvailable: Bool {
        store.isAppGroupAvailable
    }

    public var shouldSuggestVerseChunks: Bool {
        settings.pacingMode == .lineByLine
            && liveActivityManager.updatesInLastHour >= Self.highHourlyLiveActivityThreshold
    }

    /// Quiet, in-app health advisory for estimated iOS/Spotify update limits (no noisy CarPlay banners).
    public var syncHealthWarning: String? {
        guard activeSource != nil else { return nil }
        if activeSource == .spotify, spotifyClient.isRateLimited {
            return "Spotify rate limit hit — slowing polls briefly"
        }
        if liveActivityManager.isActive, !liveActivityManager.areFrequentUpdatesEnabled {
            return "Turn on More Frequent Updates in iOS Settings → CarKaraoke → Live Activities"
        }
        if shouldSuggestVerseChunks {
            return "High CarPlay update rate (\(liveActivityManager.updatesInLastHour)/hr) — Verse Chunks cuts updates in half"
        }
        if widgetReloadsLast24Hours >= Self.estimatedDailyWidgetReloadCap - 5 {
            return "Approaching daily CarPlay Widget reload budget (\(widgetReloadsLast24Hours)/~\(Self.estimatedDailyWidgetReloadCap) today)"
        }
        return nil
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
        resetManualPauseState()
        lastFetchedTrackKey = nil
        lastPushedLiveActivityChunkID = nil
        currentChunks = []
        activeSource = .appleMusic
        lyricsSourceNote = "Listening for Apple Music…"
        applyIdleTimerSetting()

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
        resetManualPauseState()
        lastFetchedTrackKey = nil
        lastPushedLiveActivityChunkID = nil
        currentChunks = []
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
        resetManualPauseState()
        syncEngine.reset()
        liveActivityManager.stop()
        activeSource = nil
        externalTrack = nil
        currentSong = nil
        currentChunks = []
        lastFetchedTrackKey = nil
        lastPushedLiveActivityChunkID = nil
        isFetchingLyrics = false
        lyricsSourceNote = ""
        applyIdleTimerSetting()
        persistSnapshot(reloadWidget: true)
    }

    // MARK: - Clean Pause / Resume & Manual Resync

    /// Lets the user freeze the lyric timeline immediately on Pause and continue
    /// from that exact position on Resume—pushing one clean update to Live Activity & Widget.
    public func toggleManualPause() {
        guard let song = currentSong, let source = activeSource else { return }

        if isManuallyPaused {
            // Resume cleanly from `manualPausedProgress`
            isManuallyPaused = false
            manualResumeStartDate = Date().addingTimeInterval(-manualPausedProgress)
            syncEngine.update(for: manualPausedProgress, forceNotify: false)
            startExternalSyncTimer(for: source)
            pushLiveActivity(for: song, forceImmediate: true)
            persistSnapshot(reloadWidget: true)
        } else {
            // Freeze cleanly at the current adjusted playback time
            manualPausedProgress = adjustedPlaybackTime
            manualResumeStartDate = nil
            isManuallyPaused = true
            syncEngine.stopSyncing()
            syncEngine.update(for: manualPausedProgress, forceNotify: false)
            pushLiveActivity(for: song, forceImmediate: true)
            persistSnapshot(reloadWidget: true)
        }
    }

    /// Immediately re-queries Apple Music or Spotify, anchors `playbackStartDate`,
    /// clears any manual pause override, applies `syncOffsetMs`, and refreshes Live Activity + Widget.
    public func resyncNow() async {
        guard let source = activeSource else {
            reloadWidgetTimeline()
            return
        }

        isResyncing = true
        defer { isResyncing = false }

        resetManualPauseState()

        switch source {
        case .appleMusic:
            appleMusicMonitor.pollSystemPlayer()
        case .spotify:
            await spotifyClient.pollOnce()
        }

        let snappedTime = adjustedPlaybackTime
        syncEngine.update(for: snappedTime, forceNotify: true)

        if let song = currentSong {
            if isCurrentlyPlaying {
                startExternalSyncTimer(for: source)
            }
            pushLiveActivity(for: song, forceImmediate: true, ensureActive: true)
        } else {
            liveActivityManager.ensureRunning(with: buildStandbyContentState(source: source))
        }

        lastResyncDate = Date()
        persistSnapshot(reloadWidget: true)
    }

    /// Updates typography, line count, pacing mode, preview theme, or ms sync buffer.
    /// Pass `immediate: false` from continuous sliders to debounce widget reloads and Live Activity pushes.
    public func updateSettings(_ newSettings: KaraokeDisplaySettings, immediate: Bool = true) {
        let clamped = KaraokeDisplaySettings(
            fontScale: newSettings.fontScale,
            lineCount: newSettings.lineCount,
            previewAppearance: newSettings.previewAppearance,
            syncOffsetMs: newSettings.syncOffsetMs,
            pacingMode: newSettings.pacingMode,
            spotifyPollMode: newSettings.spotifyPollMode
        )
        let offsetChanged = clamped.syncOffsetMs != settings.syncOffsetMs
        let pacingChanged = clamped.pacingMode != settings.pacingMode
        let pollModeChanged = clamped.spotifyPollMode != settings.spotifyPollMode

        settings = clamped
        spotifyClient.pollMode = clamped.spotifyPollMode

        if pollModeChanged, activeSource == .spotify, spotifyClient.isMonitoring {
            spotifyClient.startMonitoring()
        }

        if pacingChanged, let song = currentSong {
            rebuildChunks(for: song)
        }

        if offsetChanged, activeSource != nil {
            syncEngine.update(for: adjustedPlaybackTime, forceNotify: true)
        }

        settingsPublishTask?.cancel()
        if immediate {
            settingsPublishTask = nil
            publishSettingsChanges(clamped)
        } else {
            settingsPublishTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard !Task.isCancelled, let self else { return }
                self.publishSettingsChanges(self.settings)
            }
        }
    }

    private func publishSettingsChanges(_ clamped: KaraokeDisplaySettings) {
        store.saveDisplaySettings(clamped)
        if let song = currentSong, liveActivityManager.isActive {
            pushLiveActivity(for: song, forceImmediate: true)
        }
        persistSnapshot(reloadWidget: true)
    }

    public func reloadWidgetTimeline() {
        widgetReloadCount += 1
        var timestamps = Self.prunedWidgetReloadTimestamps()
        timestamps.append(Date().timeIntervalSince1970)
        UserDefaults.standard.set(timestamps, forKey: Self.widgetReloadHistoryKey)
        widgetReloadsLast24Hours = timestamps.count
        WidgetCenter.shared.reloadTimelines(ofKind: AppGroupConfig.widgetKind)
    }

    private static func prunedWidgetReloadTimestamps(now: Date = Date()) -> [TimeInterval] {
        let cutoff = now.addingTimeInterval(-86_400).timeIntervalSince1970
        let saved = (UserDefaults.standard.array(forKey: widgetReloadHistoryKey) as? [TimeInterval]) ?? []
        return saved.filter { $0 >= cutoff }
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
        // Push one fresh snapshot anchored to `playbackStartDate` right as we background
        // so the CarPlay Widget's pre-scheduled timeline advances accurately.
        persistSnapshot(reloadWidget: true)

        // Tighten Live Activity staleDate to match iOS's ~25s background grace window so
        // CarPlay/Lock Screen never sit silently frozen if iOS suspends the process.
        if let song = currentSong, isCurrentlyPlaying {
            pushLiveActivity(
                for: song,
                forceImmediate: true,
                staleDateOverride: Date().addingTimeInterval(22.0)
            )
        }

        #if canImport(UIKit)
        endBackgroundGraceTask()
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "CarKaraokeLiveSync") { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if self.activeSource != nil, self.liveActivityManager.isActive {
                    self.liveActivityManager.updateIfNeeded(
                        state: self.buildBackgroundPausedContentState(for: self.currentSong),
                        staleDate: nil,
                        forceImmediate: true
                    )
                }
                self.endBackgroundGraceTask()
            }
        }
        #endif
    }

    private func handleWillEnterForeground() {
        endBackgroundGraceTask()
        applyIdleTimerSetting()

        guard activeSource != nil else { return }
        if !isManuallyPaused {
            syncEngine.update(for: adjustedPlaybackTime, forceNotify: true)
            Task {
                await resyncNow()
            }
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

    private func resetManualPauseState() {
        isManuallyPaused = false
        manualPausedProgress = 0
        manualResumeStartDate = nil
    }

    // MARK: - External Track Sync Handling

    internal func handleExternalTrackUpdate(_ track: ExternalTrackInfo?) {
        guard let source = activeSource else { return }

        let previousTrack = externalTrack
        externalTrack = track

        guard let track else {
            resetManualPauseState()
            lastFetchedTrackKey = nil
            lastPushedLiveActivityChunkID = nil
            currentChunks = []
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

        // Track changed -> pull ALL lyrics once for the new song and build chunks.
        if track.trackKey != lastFetchedTrackKey {
            resetManualPauseState()
            lastFetchedTrackKey = track.trackKey
            fetchLyricsForExternalTrack(track)
            return
        }

        // If the streaming app itself paused or resumed, honor it automatically.
        let playStateChanged = previousTrack?.isPlaying != track.isPlaying
        if playStateChanged {
            resetManualPauseState()
        }

        if isManuallyPaused {
            return
        }

        let liveAdjusted = adjustedPlaybackTime
        let drift = abs(liveAdjusted - syncEngine.currentTime)

        if track.isPlaying {
            startExternalSyncTimer(for: source)
        } else {
            syncEngine.stopSyncing()
            syncEngine.update(for: liveAdjusted, forceNotify: false)
        }

        // Only reload WidgetKit on actual play/pause transitions or significant seeks (> 2.5s)
        // so we preserve WidgetKit's 40–70/day budget.
        if playStateChanged || (manualResumeStartDate == nil && drift > 2.5) {
            if let song = currentSong {
                pushLiveActivity(for: song, forceImmediate: true, ensureActive: true)
            }
            persistSnapshot(reloadWidget: true)
        }
    }

    private func fetchLyricsForExternalTrack(_ track: ExternalTrackInfo) {
        lyricsFetchTask?.cancel()
        isFetchingLyrics = true
        lyricsSourceNote = "Fetching lyrics…"
        currentChunks = []
        lastPushedLiveActivityChunkID = nil

        let placeholderSong = Song(
            title: track.title,
            artist: track.artist,
            lyrics: [],
            duration: track.duration
        )
        currentSong = placeholderSong
        syncEngine.load(lyrics: [], at: adjustedPlaybackTime)
        liveActivityManager.ensureRunning(with: buildContentState(for: placeholderSong))

        saveMusixmatchAPIKey()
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
                self.rebuildChunks(for: loadedSong)
                self.lyricsSourceNote = "\(result.providerName) • \(result.lines.count) lines (\(self.currentChunks.count) chunks)"

                self.syncEngine.load(lyrics: loadedSong.lyrics, at: self.adjustedPlaybackTime)
                if self.isCurrentlyPlaying {
                    self.startExternalSyncTimer(for: track.source)
                }

                self.pushLiveActivity(for: loadedSong, forceImmediate: true, ensureActive: true)
                // Single widget timeline reload per song: the widget schedules all upcoming chunks.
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

    private func rebuildChunks(for song: Song) {
        // 2-line chunks ensure every line stays visible on compact 2-line CarPlay tiles;
        // 3-line surfaces show the previous chunk's trailing line in `previousLine`.
        currentChunks = LyricChunker.buildChunks(
            from: song.lyrics,
            minSpacing: 8.0,
            maxLinesPerChunk: 2
        )
        lastPushedLiveActivityChunkID = nil
    }

    private func startExternalSyncTimer(for source: PlaybackSource) {
        // Uses `ensureSyncing` to avoid recreating DispatchSourceTimer on every poll!
        syncEngine.ensureSyncing { [weak self] in
            guard let self else { return 0 }
            if self.isManuallyPaused {
                return self.manualPausedProgress
            }
            if let resumeStart = self.manualResumeStartDate {
                return min(max(0, Date().timeIntervalSince(resumeStart)), self.currentDuration)
            }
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

    // MARK: - Wiring & Budget-Aware Live Activity Updates

    private func wireCallbacks() {
        // Do not forward `syncEngine.objectWillChange`: PlayerView observes `syncEngine` directly
        // so Settings and Connect tabs never redraw while playback ticks.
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

        spotifyClient.onSessionExpired = { [weak self] message in
            guard let self, self.activeSource == .spotify else { return }
            self.syncEngine.stopSyncing()
            self.lyricsSourceNote = message
            self.alertMessage = message
        }

        // Fires only when the active lyric line changes; never rewrites App Group UserDefaults here
        // since the widget already computes lines from `playbackStartDate` saved once per song/seek/pause.
        syncEngine.onWindowChange = { [weak self] _ in
            guard let self, let song = self.currentSong else { return }
            self.pushLiveActivity(for: song, forceImmediate: false)
        }
    }

    private func pushLiveActivity(
        for song: Song,
        forceImmediate: Bool,
        ensureActive: Bool = false,
        staleDateOverride: Date? = nil
    ) {
        if settings.pacingMode == .verseChunks, !currentChunks.isEmpty, !forceImmediate {
            let resolved = LyricChunker.resolveChunk(in: currentChunks, at: adjustedPlaybackTime)
            let chunkID = resolved.chunk?.id
            // In Verse Chunks mode, only push to ActivityKit when entering a NEW chunk,
            // cutting Live Activity updates by ~50% for long drives.
            guard chunkID != lastPushedLiveActivityChunkID else { return }
            lastPushedLiveActivityChunkID = chunkID
        } else if settings.pacingMode == .verseChunks, !currentChunks.isEmpty {
            let resolved = LyricChunker.resolveChunk(in: currentChunks, at: adjustedPlaybackTime)
            lastPushedLiveActivityChunkID = resolved.chunk?.id
        }

        let state = buildContentState(for: song)
        let staleDate = staleDateOverride ?? nextLiveActivityStaleDate(for: song)
        if ensureActive {
            liveActivityManager.ensureRunning(with: state, staleDate: staleDate)
        } else {
            liveActivityManager.updateIfNeeded(
                state: state,
                staleDate: staleDate,
                forceImmediate: forceImmediate
            )
        }
    }

    /// Computes a rolling `staleDate` past the next expected lyric/chunk transition so long
    /// instrumental solos never go stale in the foreground, while a locked/suspended phone
    /// flips `context.isStale` cleanly instead of staying frozen on an old lyric.
    private func nextLiveActivityStaleDate(for song: Song, now: Date = Date()) -> Date? {
        guard isCurrentlyPlaying, !isFetchingLyrics, !song.lyrics.isEmpty else {
            return nil
        }
        let playback = adjustedPlaybackTime
        let nextTime: TimeInterval?
        if settings.pacingMode == .verseChunks, !currentChunks.isEmpty {
            nextTime = currentChunks.first(where: { $0.startTime > playback + 0.05 })?.startTime
        } else {
            nextTime = song.lyrics.first(where: { $0.time > playback + 0.05 })?.time
        }
        let remaining = max(0, (nextTime ?? currentDuration) - playback)
        return now.addingTimeInterval(max(remaining + 12.0, 20.0))
    }

    private func buildBackgroundPausedContentState(for song: Song?) -> KaraokeAttributes.ContentState {
        KaraokeAttributes.ContentState(
            previousLine: "",
            currentLine: "Sync paused",
            nextLine: "Open CarKaraoke on iPhone to resume",
            songTitle: song?.title ?? "CarKaraoke",
            artist: song?.artist ?? (activeSource?.displayName ?? ""),
            isPlaying: false,
            fontScale: settings.fontScale,
            maxVisibleLines: settings.lineCount,
            playbackStartDate: nil,
            trackDuration: 0
        )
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
        if isFetchingLyrics {
            return KaraokeAttributes.ContentState(
                previousLine: "",
                currentLine: "Loading synced lyrics…",
                nextLine: "",
                songTitle: song.title,
                artist: song.artist,
                isPlaying: isCurrentlyPlaying,
                fontScale: settings.fontScale,
                maxVisibleLines: settings.lineCount,
                playbackStartDate: effectivePlaybackStartDate,
                trackDuration: currentDuration
            )
        }

        if settings.pacingMode == .verseChunks, !currentChunks.isEmpty {
            let lines = LyricChunker.displayLines(
                in: currentChunks,
                at: adjustedPlaybackTime,
                fallbackTitle: song.title
            )
            return KaraokeAttributes.ContentState(
                previousLine: lines.previous,
                currentLine: lines.current,
                nextLine: lines.next,
                songTitle: song.title,
                artist: song.artist,
                isPlaying: isCurrentlyPlaying,
                fontScale: settings.fontScale,
                maxVisibleLines: settings.lineCount,
                playbackStartDate: effectivePlaybackStartDate,
                trackDuration: currentDuration
            )
        }

        let activeLine = syncEngine.currentLine.isEmpty
            ? (syncEngine.nextLine.isEmpty ? song.title : "♪  \(syncEngine.nextLine)")
            : syncEngine.currentLine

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
