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

    public init() {}

    deinit {
        syncTimer?.cancel()
    }

    // MARK: - Pure Lookup (O(log n) Binary Search)

    public nonisolated static func resolveWindow(
        in lyrics: [LyricLine],
        at time: TimeInterval
    ) -> LyricSyncWindow {
        guard !lyrics.isEmpty else { return .empty }

        let safeTime = max(0, time)

        if safeTime < lyrics[0].time {
            return LyricSyncWindow(
                currentIndex: nil,
                previousLine: "",
                currentLine: "",
                nextLine: lyrics[0].text
            )
        }

        var low = 0
        var high = lyrics.count - 1
        var activeIndex = 0

        while low <= high {
            let mid = low + (high - low) / 2
            if lyrics[mid].time <= safeTime {
                activeIndex = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }

        let prev = activeIndex > 0 ? lyrics[activeIndex - 1].text : ""
        let curr = lyrics[activeIndex].text
        let next = activeIndex + 1 < lyrics.count ? lyrics[activeIndex + 1].text : ""

        return LyricSyncWindow(
            currentIndex: activeIndex,
            previousLine: prev,
            currentLine: curr,
            nextLine: next
        )
    }

    // MARK: - Engine Lifecycle

    public func load(lyrics: [LyricLine], at initialTime: TimeInterval = 0) {
        self.lyrics = lyrics.sorted { $0.time < $1.time }
        self.lastEmittedWindow = nil
        update(for: initialTime, forceNotify: true)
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
        currentTime = max(0, time)
        let window = Self.resolveWindow(in: lyrics, at: currentTime)

        let changed = window != lastEmittedWindow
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
