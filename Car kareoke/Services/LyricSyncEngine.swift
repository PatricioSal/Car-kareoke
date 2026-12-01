//
//  LyricSyncEngine.swift
//  Car kareoke
//
//  Synchronizes playback time to parsed [LyricLine] entries using a background-safe
//  DispatchSourceTimer (so lyrics continue advancing when the iPhone screen is locked
//  in the car, unlike CADisplayLink which halts when the display turns off).
//

import Combine
import Foundation

public nonisolated struct LyricSyncWindow: Equatable, Hashable, Sendable {
    public let currentIndex: Int?
    public let previousLine: String
    public let currentLine: String
    public let nextLine: String

    public init(
        currentIndex: Int?,
        previousLine: String,
        currentLine: String,
        nextLine: String
    ) {
        self.currentIndex = currentIndex
        self.previousLine = previousLine
        self.currentLine = currentLine
        self.nextLine = nextLine
    }

    public static let empty = LyricSyncWindow(
        currentIndex: nil,
        previousLine: "",
        currentLine: "",
        nextLine: ""
    )
}

@MainActor
public final class LyricSyncEngine: ObservableObject {
    @Published public private(set) var currentLineIndex: Int?
    @Published public private(set) var previousLine: String = ""
    @Published public private(set) var currentLine: String = ""
    @Published public private(set) var nextLine: String = ""
    @Published public private(set) var currentTime: TimeInterval = 0

    /// Called only when the active lyric window changes (e.g., line transition or song load).
    public var onWindowChange: ((LyricSyncWindow) -> Void)?

    private var lyrics: [LyricLine] = []
    private var timeProvider: (() -> TimeInterval)?
    private var lastEmittedWindow: LyricSyncWindow?
    private var syncTimer: DispatchSourceTimer?

    public var isSyncing: Bool {
        syncTimer != nil
    }

    public init() {}

    deinit {
        syncTimer?.cancel()
    }

    // MARK: - Pure Lookup (O(log n) Binary Search)

    public nonisolated static func resolveWindow(
        in lyrics: [LyricLine],
        at time: TimeInterval
    ) -> LyricSyncWindow {
        let resolved = LyricChunker.resolveLineWindow(in: lyrics, at: time)
        return LyricSyncWindow(
            currentIndex: resolved.index,
            previousLine: resolved.previous,
            currentLine: resolved.current,
            nextLine: resolved.next
        )
    }

    // MARK: - Engine Lifecycle

    public func load(lyrics: [LyricLine], at initialTime: TimeInterval = 0) {
        self.lyrics = lyrics.sorted { $0.time < $1.time }
        self.lastEmittedWindow = nil
        update(for: initialTime, forceNotify: true)
    }

    /// Starts syncing if not already running; otherwise updates `timeProvider` in place
    /// without tearing down and recreating the `DispatchSourceTimer`.
    public func ensureSyncing(timeProvider: @escaping () -> TimeInterval) {
        self.timeProvider = timeProvider
        if syncTimer != nil {
            return
        }
        startSyncing(timeProvider: timeProvider)
    }

    public func startSyncing(timeProvider: @escaping () -> TimeInterval) {
        stopSyncing()
        self.timeProvider = timeProvider
        update(for: timeProvider(), forceNotify: false)

        // DispatchSourceTimer runs reliably in BOTH foreground and screen-locked background
        // (whereas CADisplayLink stops firing as soon as the iPhone display locks).
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(100), leeway: .milliseconds(25))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.tick()
            }
        }
        timer.resume()
        self.syncTimer = timer
    }

    public func stopSyncing() {
        syncTimer?.cancel()
        syncTimer = nil
        timeProvider = nil
    }

    /// Evaluates the active lyric line for `time`. Notifies `onWindowChange` only when
    /// the line window changes (or `forceNotify` is true).
    @discardableResult
    public func update(for time: TimeInterval, forceNotify: Bool = false) -> LyricSyncWindow {
        let clamped = max(0, time)
        let window = Self.resolveWindow(in: lyrics, at: clamped)

        let changed = window != lastEmittedWindow
        // Publish time at 2 Hz (or immediately on line change/force) instead of 10 Hz to avoid redraw churn.
        if changed || forceNotify || Int((clamped * 2).rounded(.down)) != Int((currentTime * 2).rounded(.down)) {
            currentTime = clamped
        }

        if changed || forceNotify {
            currentLineIndex = window.currentIndex
            previousLine = window.previousLine
            currentLine = window.currentLine
            nextLine = window.nextLine
            lastEmittedWindow = window
            onWindowChange?(window)
        }

        return window
    }

    public func reset() {
        stopSyncing()
        lyrics = []
        currentTime = 0
        currentLineIndex = nil
        previousLine = ""
        currentLine = ""
        nextLine = ""
        lastEmittedWindow = nil
    }

    private func tick() {
        guard let timeProvider else { return }
        update(for: timeProvider(), forceNotify: false)
    }
}
