//
//  LiveActivityManager.swift
//  Car kareoke
//
//  Manages a single long-lived ActivityKit Live Activity session for CarPlay
//  Dashboard and Lock Screen with an adaptive rate limiter and a single-slot
//  latest-wins coalescer so throttled ActivityKit updates never back up.
//

#if os(iOS)
import ActivityKit
#endif
import Combine
import Foundation

/// Single-slot latest-wins serial executor: while one async update is in flight,
/// any newer payloads overwrite the single pending slot so superseded lyric lines
/// are dropped instead of queuing behind throttled ActivityKit IPC calls.
@MainActor
internal final class LatestWinsSerialExecutor<Payload: Sendable> {
    private let execute: @MainActor (Payload) async -> Void
    private var queued: Payload?
    private var drainTask: Task<Void, Never>?
    internal private(set) var droppedCount: Int = 0

    internal var pendingPayload: Payload? {
        queued
    }

    init(execute: @escaping @MainActor (Payload) async -> Void) {
        self.execute = execute
    }

    func enqueue(_ payload: Payload) {
        if queued != nil {
            droppedCount += 1
        }
        queued = payload
        guard drainTask == nil else { return }
        drainTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.drainTask = nil }
            while !Task.isCancelled, let next = self.queued {
                self.queued = nil
                await self.execute(next)
            }
        }
    }

    func clearQueued() {
        queued = nil
    }

    func waitForInFlight() async {
        await drainTask?.value
    }
}

@MainActor
public final class LiveActivityManager: ObservableObject {
    @Published public private(set) var isActive: Bool = false
    @Published public private(set) var updateCount: Int = 0
    @Published public private(set) var updatesInLastHour: Int = 0
    @Published public private(set) var droppedUpdateCount: Int = 0
    @Published public private(set) var lastUpdateLatencyMs: Int = 0

    private static let sessionID = "carkaraoke-live-session"

    #if os(iOS)
    private nonisolated struct PendingDispatch: Sendable {
        let state: KaraokeAttributes.ContentState
        let staleDate: Date?
        let forceStaleCheck: Bool
    }

    private var currentActivity: Activity<KaraokeAttributes>?
    private var updateExecutor: LatestWinsSerialExecutor<PendingDispatch>?
    private var endTask: Task<Void, Never>?
    private var endingActivityIDs: Set<String> = []
    #endif
    private var lastSentState: KaraokeAttributes.ContentState?
    private var lastSentStaleDate: Date?
    private var lastUpdateDate: Date = .distantPast
    private var lastIPCDuration: TimeInterval = 0
    private var recentUpdateTimestamps: [Date] = []
    private var pendingState: KaraokeAttributes.ContentState?
    private var pendingStaleDate: Date?
    private var pendingUpdateTask: Task<Void, Never>?

    public init() {
        #if os(iOS)
        if let existing = Activity<KaraokeAttributes>.activities.first(where: { $0.activityState == .active }) {
            currentActivity = existing
            isActive = true
        }
        #endif
    }

    deinit {
        pendingUpdateTask?.cancel()
    }

    /// Ignores sub-second `playbackStartDate` jitter when all visible lyric text and
    /// playback metadata are unchanged so ActivityKit budget is never wasted on no-ops.
    internal nonisolated static func hasMeaningfulChange(
        from previous: KaraokeAttributes.ContentState?,
        to next: KaraokeAttributes.ContentState
    ) -> Bool {
        guard let previous else { return true }
        if previous.previousLine != next.previousLine ||
            previous.currentLine != next.currentLine ||
            previous.nextLine != next.nextLine ||
            previous.songTitle != next.songTitle ||
            previous.artist != next.artist ||
            previous.isPlaying != next.isPlaying ||
            previous.fontScale != next.fontScale ||
            previous.maxVisibleLines != next.maxVisibleLines ||
            previous.isVerseBlock != next.isVerseBlock ||
            abs(previous.trackDuration - next.trackDuration) > 0.5 {
            return true
        }
        switch (previous.playbackStartDate, next.playbackStartDate) {
        case (nil, nil):
            return false
        case let (lhs?, rhs?):
            return abs(lhs.timeIntervalSince(rhs)) >= 0.75
        default:
            return true
        }
    }

    internal nonisolated static func hasMeaningfulStaleChange(
        from previous: Date?,
        to next: Date?
    ) -> Bool {
        switch (previous, next) {
        case (nil, nil):
            return false
        case let (lhs?, rhs?):
            return abs(lhs.timeIntervalSince(rhs)) >= 5.0
        default:
            return true
        }
    }

    /// Adapts minimum spacing between ActivityKit IPC writes to keep CarPlay responsive
    /// across multi-song drives without triggering sustained `chronod` throttling.
    internal nonisolated static func adaptiveMinimumInterval(
        updatesInLast3Minutes: Int,
        lastIPCDuration: TimeInterval
    ) -> TimeInterval {
        var interval: TimeInterval = 0.85
        if updatesInLast3Minutes >= 45 {
            interval = 1.6
        } else if updatesInLast3Minutes >= 30 {
            interval = 1.15
        }
        if lastIPCDuration >= 0.5 {
            interval = max(interval, min(lastIPCDuration * 1.25, 3.0))
        }
        return interval
    }

    public var areActivitiesEnabled: Bool {
        #if os(iOS)
        return ActivityAuthorizationInfo().areActivitiesEnabled
        #else
        return false
        #endif
    }

    public var areFrequentUpdatesEnabled: Bool {
        #if os(iOS)
        return ActivityAuthorizationInfo().frequentPushesEnabled
        #else
        return false
        #endif
    }

    /// Ensures a single Live Activity is running and updates it with `initialState`.
    public func ensureRunning(
        with initialState: KaraokeAttributes.ContentState,
        staleDate: Date? = nil
    ) {
        #if os(iOS)
        guard areActivitiesEnabled else {
            isActive = false
            return
        }

        if let existing = activeSystemActivity() {
            currentActivity = existing
            if !isActive { isActive = true }
            updateIfNeeded(state: initialState, staleDate: staleDate, forceImmediate: true)
            return
        }

        pendingUpdateTask?.cancel()
        pendingUpdateTask = nil
        pendingState = nil
        pendingStaleDate = nil
        updateExecutor?.clearQueued()

        let attributes = KaraokeAttributes(songID: Self.sessionID)
        let content = ActivityContent(state: initialState, staleDate: staleDate)

        do {
            let activity = try Activity.request(
                attributes: attributes,
                content: content,
                pushType: nil
            )
            currentActivity = activity
            lastSentState = initialState
            lastSentStaleDate = staleDate
            recordUpdate(at: Date())
            isActive = true
        } catch {
            currentActivity = nil
            isActive = false
        }
        #else
        isActive = false
        #endif
    }

    /// Pushes a Live Activity update only when `state` meaningfully differs from the latest
    /// queued/sent state (or when `forceImmediate` materially shifts `staleDate`).
    public func updateIfNeeded(
        state: KaraokeAttributes.ContentState,
        staleDate: Date? = nil,
        forceImmediate: Bool = false
    ) {
        #if os(iOS)
        guard let activity = activeSystemActivity() else {
            pendingUpdateTask?.cancel()
            pendingUpdateTask = nil
            pendingState = nil
            pendingStaleDate = nil
            currentActivity = nil
            if isActive { isActive = false }
            return
        }
        currentActivity = activity
        if !isActive { isActive = true }

        let committedState = updateExecutor?.pendingPayload?.state ?? lastSentState
        let committedStale = updateExecutor?.pendingPayload != nil ? updateExecutor?.pendingPayload?.staleDate : lastSentStaleDate
        let scheduledState = pendingState ?? committedState
        let scheduledStale = pendingState != nil ? pendingStaleDate : committedStale

        let changedFromScheduled = Self.hasMeaningfulChange(from: scheduledState, to: state)
            || (forceImmediate && (pendingState != nil || Self.hasMeaningfulStaleChange(from: scheduledStale, to: staleDate)))
        guard changedFromScheduled else { return }

        let changedFromCommitted = Self.hasMeaningfulChange(from: committedState, to: state)
            || (forceImmediate && Self.hasMeaningfulStaleChange(from: committedStale, to: staleDate))
        guard changedFromCommitted else {
            // Reverted back to the currently displayed/queued state — drop the superseded deferred update.
            pendingUpdateTask?.cancel()
            pendingUpdateTask = nil
            pendingState = nil
            pendingStaleDate = nil
            return
        }

        let now = Date()
        let minInterval = effectiveMinimumUpdateInterval(at: now)
        let elapsed = now.timeIntervalSince(lastUpdateDate)
        if forceImmediate || elapsed < 0 || elapsed >= minInterval {
            pendingUpdateTask?.cancel()
            pendingUpdateTask = nil
            pendingState = nil
            pendingStaleDate = nil
            dispatchUpdate(state, staleDate: staleDate, forceStaleCheck: forceImmediate)
        } else {
            pendingState = state
            pendingStaleDate = staleDate
            guard pendingUpdateTask == nil else { return }
            let remainingDelay = min(max(0.05, minInterval - elapsed), minInterval)
            let delayNanoseconds = UInt64(remainingDelay * 1_000_000_000)
            pendingUpdateTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: delayNanoseconds)
                guard !Task.isCancelled, let self else { return }
                self.pendingUpdateTask = nil
                guard let latest = self.pendingState else { return }
                let latestStale = self.pendingStaleDate
                self.pendingState = nil
                self.pendingStaleDate = nil
                guard let active = self.activeSystemActivity() else {
                    self.currentActivity = nil
                    if self.isActive { self.isActive = false }
                    return
                }
                self.currentActivity = active
                self.dispatchUpdate(latest, staleDate: latestStale, forceStaleCheck: false)
            }
        }
        #endif
    }

    public func stop() {
        pendingUpdateTask?.cancel()
        pendingUpdateTask = nil
        pendingState = nil
        pendingStaleDate = nil

        #if os(iOS)
        updateExecutor?.clearQueued()
        let activeExecutor = updateExecutor
        updateExecutor = nil
        let activitiesToEnd = Activity<KaraokeAttributes>.activities
        currentActivity = nil
        lastSentState = nil
        lastSentStaleDate = nil
        lastIPCDuration = 0
        lastUpdateLatencyMs = 0
        isActive = false

        guard !activitiesToEnd.isEmpty else { return }
        let endingIDs = activitiesToEnd.map(\.id)
        endingActivityIDs.formUnion(endingIDs)
        let previousEnd = endTask
        endTask = Task { [weak self] in
            await previousEnd?.value
            await activeExecutor?.waitForInFlight()
            for activity in activitiesToEnd {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
            self?.endingActivityIDs.subtract(endingIDs)
        }
        #else
        lastSentState = nil
        lastSentStaleDate = nil
        lastIPCDuration = 0
        lastUpdateLatencyMs = 0
        isActive = false
        #endif
    }

    private func effectiveMinimumUpdateInterval(at now: Date = Date()) -> TimeInterval {
        let cutoff = now.addingTimeInterval(-180)
        let recent3MinCount = recentUpdateTimestamps.reduce(into: 0) { count, timestamp in
            if timestamp >= cutoff { count += 1 }
        }
        return Self.adaptiveMinimumInterval(
            updatesInLast3Minutes: recent3MinCount,
            lastIPCDuration: lastIPCDuration
        )
    }

    private func recordUpdate(at now: Date) {
        lastUpdateDate = now
        updateCount += 1
        let cutoff = now.addingTimeInterval(-3600)
        recentUpdateTimestamps.removeAll { $0 < cutoff }
        recentUpdateTimestamps.append(now)
        updatesInLastHour = recentUpdateTimestamps.count
    }

    #if os(iOS)
    private func activeSystemActivity() -> Activity<KaraokeAttributes>? {
        if let current = currentActivity,
           current.activityState == .active,
           !endingActivityIDs.contains(current.id) {
            return current
        }
        return Activity<KaraokeAttributes>.activities.first {
            $0.activityState == .active && !endingActivityIDs.contains($0.id)
        }
    }

    private func dispatchUpdate(
        _ state: KaraokeAttributes.ContentState,
        staleDate: Date?,
        forceStaleCheck: Bool
    ) {
        let executor = ensureUpdateExecutor()
        let droppedBefore = executor.droppedCount
        executor.enqueue(
            PendingDispatch(
                state: state,
                staleDate: staleDate,
                forceStaleCheck: forceStaleCheck
            )
        )
        droppedUpdateCount += executor.droppedCount - droppedBefore
    }

    private func ensureUpdateExecutor() -> LatestWinsSerialExecutor<PendingDispatch> {
        if let existing = updateExecutor {
            return existing
        }
        let executor = LatestWinsSerialExecutor<PendingDispatch> { [weak self] payload in
            guard let self,
                  let active = self.currentActivity,
                  active.activityState == .active else {
                return
            }
            let stateChanged = Self.hasMeaningfulChange(from: self.lastSentState, to: payload.state)
            let staleChanged = payload.forceStaleCheck
                && Self.hasMeaningfulStaleChange(from: self.lastSentStaleDate, to: payload.staleDate)
            guard stateChanged || staleChanged else { return }

            self.lastSentState = payload.state
            self.lastSentStaleDate = payload.staleDate
            self.recordUpdate(at: Date())

            let content = ActivityContent(state: payload.state, staleDate: payload.staleDate)
            let ipcStart = Date()
            await active.update(content)
            guard self.currentActivity?.id == active.id else { return }
            let duration = max(0, Date().timeIntervalSince(ipcStart))
            self.lastIPCDuration = duration
            self.lastUpdateLatencyMs = Int((duration * 1000.0).rounded())
        }
        updateExecutor = executor
        return executor
    }
    #endif
}
