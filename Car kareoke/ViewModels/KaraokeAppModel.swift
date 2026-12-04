//
//  KaraokeAppModel.swift
//  Car kareoke
//
//  Streamlined coordinator connecting Apple Music, Spotify, LRCLIB/Musixmatch
//  synced lyrics lookup, One-Fetch Timeline with clean Pause/Resume,
//  LyricChunker CarPlay pacing, single-session LiveActivityManager,
//  driver-safe Dim Mode, and launch source priority.
//

import Combine
import Foundation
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
    @Published public var selectedTab: AppTab = .player {
        didSet {
            if selectedTab != .player {
                setDimmed(false)
                cancelAutoDim()
            } else {
                scheduleAutoDimIfNeeded()
            }
        }
    }
    @Published public var alertMessage: String? {
        didSet {
            if alertMessage != nil {
                cancelAutoDim()
                setDimmed(false)
            }
        }
    }

    @Published public private(set) var activeSource: PlaybackSource?
    @Published public private(set) var externalTrack: ExternalTrackInfo?
    @Published public private(set) var isFetchingLyrics: Bool = false
    @Published public private(set) var isResyncing: Bool = false
    @Published public private(set) var isManuallyPaused: Bool = false
    @Published public private(set) var isDimmed: Bool = false
    @Published public private(set) var lastResyncDate: Date?
    @Published public private(set) var lyricsSourceNote: String = ""

    /// Keeps the iPhone screen awake while CarKaraoke is visible (default ON)
    /// so Spotify polling & CarPlay Live Activity updates continue without an APNs backend.
    @Published public var keepScreenAwake: Bool {
        didSet {
            UserDefaults.standard.set(keepScreenAwake, forKey: Self.keepAwakePrefKey)
            applyIdleTimerSetting()
        }
    }

    /// Automatically blacks out the iPhone screen and drops hardware brightness after
    /// inactivity while syncing on the Sing tab to avoid distracting the driver.
    @Published public var autoDimEnabled: Bool {
        didSet {
            UserDefaults.standard.set(autoDimEnabled, forKey: Self.autoDimPrefKey)
            if autoDimEnabled {
                scheduleAutoDimIfNeeded()
            } else {
                cancelAutoDim()
            }
        }
    }

    /// Which music source CarKaraoke tries to connect to first on launch.
    @Published public var sourcePriority: SourcePriorityPreference {
        didSet {
            UserDefaults.standard.set(sourcePriority.rawValue, forKey: Self.sourcePriorityPrefKey)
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
    private var autoDimTask: Task<Void, Never>?
    private var hasPerformedLaunchAutoConnect: Bool = false

    // Cached verse chunks for the active song (computed once per song / pacing change)
    private var currentChunks: [LyricChunk] = []
    private var lastPushedLiveActivityChunkID: Int?

    // Manual Pause / Resume state so the user can freeze & resume the lyric timeline anytime
    private var manualPausedProgress: TimeInterval = 0
    private var manualResumeStartDate: Date?

    #if canImport(UIKit)
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var backgroundObserver: NSObjectProtocol?
    private var foregroundObserver: NSObjectProtocol?
    private var resignActiveObserver: NSObjectProtocol?
    private var savedScreenBrightness: CGFloat?
    #endif

    private static let providerPrefKey = "carkaraoke.lyricsProviderPreference.v1"
    private static let keepAwakePrefKey = "carkaraoke.keepScreenAwake.v1"
    private static let autoDimPrefKey = "carkaraoke.autoDimEnabled.v1"
    private static let sourcePriorityPrefKey = "carkaraoke.sourcePriority.v1"
    private static let lastUsedSourcePrefKey = "carkaraoke.lastUsedSource.v1"

    public static let autoDimDelaySeconds: TimeInterval = 15.0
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
        self.autoDimEnabled = (UserDefaults.standard.object(forKey: Self.autoDimPrefKey) as? Bool) ?? false

        if let savedPriority = UserDefaults.standard.string(forKey: Self.sourcePriorityPrefKey),
           let priority = SourcePriorityPreference(rawValue: savedPriority) {
            self.sourcePriority = priority
        } else {
            self.sourcePriority = .lastUsed
        }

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
    }

    deinit {
        settingsPublishTask?.cancel()
        lyricsFetchTask?.cancel()
        autoDimTask?.cancel()
        #if canImport(UIKit)
        if let observer = backgroundObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = foregroundObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = resignActiveObserver {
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
    /// shared with the Live Activity progress bar.
    public var effectivePlaybackStartDate: Date? {
        guard isCurrentlyPlaying else { return nil }
        if let resumeStart = manualResumeStartDate {
            return resumeStart
        }
        if let start = externalTrack?.effectiveStartDate(syncOffsetSeconds: settings.syncOffsetSeconds) {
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
        return nil
    }

    public var currentVerseChunks: [LyricChunk] {
        currentChunks
    }

    // MARK: - Launch Priority & Driver Dim Mode

    public nonisolated static func orderedAutoConnectSources(
        priority: SourcePriorityPreference,
        lastUsed: PlaybackSource?
    ) -> [PlaybackSource] {
        switch priority {
        case .spotify:
            return [.spotify, .appleMusic]
        case .appleMusic:
            return [.appleMusic, .spotify]
        case .lastUsed:
            if lastUsed == .appleMusic {
                return [.appleMusic, .spotify]
            }
            return [.spotify, .appleMusic]
        }
    }

    /// Runs once from `ContentView.task` (outside view-graph init) so launch auto-connect
    /// respects `sourcePriority` without triggering SwiftUI view-update warnings.
    public func autoConnectPreferredSourceIfNeeded() {
        guard !hasPerformedLaunchAutoConnect else { return }
        hasPerformedLaunchAutoConnect = true
        guard activeSource == nil else { return }

        let savedLastUsed = UserDefaults.standard.string(forKey: Self.lastUsedSourcePrefKey)
            .flatMap(PlaybackSource.init(rawValue:))
        let candidates = Self.orderedAutoConnectSources(priority: sourcePriority, lastUsed: savedLastUsed)

        for candidate in candidates {
            switch candidate {
            case .spotify:
                if spotifyClient.isConnected {
                    followSpotify(switchToPlayer: false)
                    return
                }
            case .appleMusic:
                if appleMusicMonitor.isAuthorized {
                    followAppleMusic(switchToPlayer: false)
                    return
                }
            }
        }
    }

    public func toggleDimMode() {
        setDimmed(!isDimmed)
    }

    public func wakeFromDim() {
        setDimmed(false)
        scheduleAutoDimIfNeeded()
    }

    public func recordUserActivity() {
        if isDimmed {
            setDimmed(false)
        }
        scheduleAutoDimIfNeeded()
    }

    public func setDimmed(_ dimmed: Bool) {
        if dimmed {
            cancelAutoDim()
            guard !isDimmed else { return }
            #if canImport(UIKit)
            if let screen = activeWindowScreen {
                if savedScreenBrightness == nil {
                    savedScreenBrightness = screen.brightness
                }
                screen.brightness = 0.01
            }
            #endif
            isDimmed = true
        } else {
            #if canImport(UIKit)
            if let saved = savedScreenBrightness {
                activeWindowScreen?.brightness = saved
                savedScreenBrightness = nil
            }
            #endif
            if isDimmed {
                isDimmed = false
            }
        }
    }

    private func scheduleAutoDimIfNeeded() {
        cancelAutoDim()
        guard autoDimEnabled,
              activeSource != nil,
              selectedTab == .player,
              !isDimmed,
              alertMessage == nil else {
            return
        }
        let delayNs = UInt64(Self.autoDimDelaySeconds * 1_000_000_000)
        autoDimTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delayNs)
            guard !Task.isCancelled, let self else { return }
            guard self.autoDimEnabled,
                  self.activeSource != nil,
                  self.selectedTab == .player,
                  self.alertMessage == nil else {
                return
            }
            self.setDimmed(true)
        }
    }

    private func cancelAutoDim() {
        autoDimTask?.cancel()
        autoDimTask = nil
    }

    #if canImport(UIKit)
    private var activeWindowScreen: UIScreen? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first(where: { $0.activationState == .foregroundActive })?.screen
            ?? scenes.first?.screen
    }
    #endif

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
        UserDefaults.standard.set(PlaybackSource.appleMusic.rawValue, forKey: Self.lastUsedSourcePrefKey)
        lyricsSourceNote = "Listening for Apple Music…"
        applyIdleTimerSetting()
        scheduleAutoDimIfNeeded()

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
        UserDefaults.standard.set(PlaybackSource.spotify.rawValue, forKey: Self.lastUsedSourcePrefKey)
        lyricsSourceNote = "Checking Spotify playback…"
        applyIdleTimerSetting()
        scheduleAutoDimIfNeeded()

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
        cancelAutoDim()
        setDimmed(false)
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
    }

    // MARK: - Clean Pause / Resume & Manual Resync

    /// Lets the user freeze the lyric timeline immediately on Pause and continue
    /// from that exact position on Resume—pushing one clean update to Live Activity.
    public func toggleManualPause() {
        guard let song = currentSong, let source = activeSource else { return }
        recordUserActivity()

        if isManuallyPaused {
            // Resume cleanly from `manualPausedProgress`
            isManuallyPaused = false
            manualResumeStartDate = Date().addingTimeInterval(-manualPausedProgress)
            syncEngine.update(for: manualPausedProgress, forceNotify: false)
            startExternalSyncTimer(for: source)
            pushLiveActivity(for: song, forceImmediate: true)
        } else {
            // Freeze cleanly at the current adjusted playback time
            manualPausedProgress = adjustedPlaybackTime
            manualResumeStartDate = nil
            isManuallyPaused = true
            syncEngine.stopSyncing()
            syncEngine.update(for: manualPausedProgress, forceNotify: false)
            pushLiveActivity(for: song, forceImmediate: true)
        }
    }

    /// Immediately re-queries Apple Music or Spotify, anchors `playbackStartDate`,
    /// clears any manual pause override, applies `syncOffsetMs`, and refreshes Live Activity.
    public func resyncNow() async {
        guard let source = activeSource else { return }
        recordUserActivity()

        isResyncing = true
        defer { isResyncing = false }

        resetManualPauseState()

        switch source {
        case .appleMusic:
            appleMusicMonitor.pollSystemPlayer()
        case .spotify:
            await spotifyClient.pollOnce(forceReanchor: true)
        }

        guard activeSource == source else { return }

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
    }

    /// Updates typography, line count, pacing mode, preview theme, or ms sync buffer.
    /// Pass `immediate: false` from continuous sliders to debounce Live Activity pushes.
    public func updateSettings(_ newSettings: KaraokeDisplaySettings, immediate: Bool = true) {
        let clamped = KaraokeDisplaySettings(
            fontScale: newSettings.fontScale,
            lineCount: newSettings.lineCount,
            previewAppearance: newSettings.previewAppearance,
            syncOffsetMs: newSettings.syncOffsetMs,
            pacingMode: newSettings.pacingMode,
            spotifyPollMode: newSettings.spotifyPollMode
        )
        let previous = settings
        settings = clamped
        applySettingsSideEffects(from: previous, to: clamped, immediate: immediate)
    }

    /// Applies side effects when `settings` is mutated directly via SwiftUI bindings (`.onChange`).
    public func applySettingsSideEffects(
        from oldSettings: KaraokeDisplaySettings,
        to newSettings: KaraokeDisplaySettings,
        immediate: Bool = true
    ) {
        let offsetChanged = newSettings.syncOffsetMs != oldSettings.syncOffsetMs
        let pacingChanged = newSettings.pacingMode != oldSettings.pacingMode
        let pollModeChanged = newSettings.spotifyPollMode != oldSettings.spotifyPollMode

        spotifyClient.pollMode = newSettings.spotifyPollMode

        if pollModeChanged, activeSource == .spotify, spotifyClient.isMonitoring {
            spotifyClient.startMonitoring()
        }

        if pacingChanged, let song = currentSong {
            rebuildChunks(for: song)
        }

        if offsetChanged {
            let deltaSeconds = newSettings.syncOffsetSeconds - oldSettings.syncOffsetSeconds
            if isManuallyPaused {
                manualPausedProgress = min(max(0, manualPausedProgress + deltaSeconds), currentDuration)
            } else if let resumeStart = manualResumeStartDate {
                manualResumeStartDate = resumeStart.addingTimeInterval(-deltaSeconds)
            }
            if activeSource != nil {
                syncEngine.update(for: adjustedPlaybackTime, forceNotify: true)
            }
        }

        settingsPublishTask?.cancel()
        if immediate {
            settingsPublishTask = nil
            publishSettingsChanges(newSettings)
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
    }

    public func clearLyricsCache() {
        lyricsService.clearCache()
        alertMessage = "Cleared cached lyrics."
    }

    // MARK: - Legitimate App Lifecycle & Short Background Grace Window

    private func observeAppLifecycle() {
        #if canImport(UIKit)
        let center = NotificationCenter.default

        resignActiveObserver = center.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            let model = self
            Task { @MainActor in
                model?.handleWillResignActive()
            }
        }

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

    private func handleWillResignActive() {
        // Always restore hardware screen brightness if Control Center, app switcher, or screen lock interrupts Dim Mode.
        cancelAutoDim()
        setDimmed(false)
    }

    private func handleDidEnterBackground() {
        cancelAutoDim()
        setDimmed(false)
        guard activeSource != nil else { return }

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
        scheduleAutoDimIfNeeded()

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
        let anchorShifted: Bool
        switch (previousTrack?.playbackStartDate, track.playbackStartDate) {
        case (nil, nil):
            anchorShifted = false
        case let (lhs?, rhs?):
            anchorShifted = abs(lhs.timeIntervalSince(rhs)) >= 0.75
        default:
            anchorShifted = true
        }
        let shouldForceRefresh = playStateChanged || (manualResumeStartDate == nil && (drift > 2.5 || anchorShifted))

        if track.isPlaying {
            startExternalSyncTimer(for: source)
            if shouldForceRefresh {
                syncEngine.update(for: liveAdjusted, forceNotify: false)
            }
        } else {
            syncEngine.stopSyncing()
            syncEngine.update(for: liveAdjusted, forceNotify: false)
        }

        // Push an immediate Live Activity refresh on play/pause transitions, seeks, or meaningful anchor shifts.
        if shouldForceRefresh, let song = currentSong {
            pushLiveActivity(for: song, forceImmediate: true, ensureActive: true)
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

                let displayLines = LyricChunker.splitLongLines(
                    result.lines,
                    trackDuration: track.duration
                )
                let loadedSong = Song(
                    title: result.title,
                    artist: result.artist,
                    lyrics: displayLines,
                    duration: track.duration
                )

                self.isFetchingLyrics = false
                self.currentSong = loadedSong
                self.rebuildChunks(for: loadedSong)
                self.lyricsSourceNote = "\(result.providerName) • \(displayLines.count) lines (\(self.currentChunks.count) chunks)"

                self.syncEngine.load(lyrics: loadedSong.lyrics, at: self.adjustedPlaybackTime)
                if self.isCurrentlyPlaying {
                    self.startExternalSyncTimer(for: track.source)
                }

                self.pushLiveActivity(for: loadedSong, forceImmediate: true, ensureActive: true)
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
            }
        }
    }

    private func rebuildChunks(for song: Song) {
        // 2-line chunks ensure every line stays visible on compact 2-line CarPlay tiles;
        // 3-line surfaces show the previous chunk's trailing line in `previousLine`.
        currentChunks = LyricChunker.buildChunks(
            from: song.lyrics,
            minSpacing: 8.0,
            maxLinesPerChunk: 2,
            trackDuration: song.duration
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

        // Fires only when the active lyric line changes so Live Activity updates stay minimal.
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
                trackDuration: currentDuration,
                isVerseBlock: true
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
            trackDuration: currentDuration,
            isVerseBlock: false
        )
    }
}
