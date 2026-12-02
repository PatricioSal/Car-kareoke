//
//  LiveActivityManager.swift
//  Car kareoke
//
//  Manages a single long-lived ActivityKit Live Activity session for CarPlay
//  Dashboard and Lock Screen with a 0.65s rate limiter.
//

#if os(iOS)
import ActivityKit
#endif
import Combine
import Foundation

@MainActor
public final class LiveActivityManager: ObservableObject {
    @Published public private(set) var isActive: Bool = false
    @Published public private(set) var updateCount: Int = 0
    @Published public private(set) var updatesInLastHour: Int = 0

    private static let sessionID = "carkaraoke-live-session"
    private let minimumUpdateInterval: TimeInterval = 0.65

    #if os(iOS)
    private var currentActivity: Activity<KaraokeAttributes>?
    private var inFlightUpdateTask: Task<Void, Never>?
    #endif
    private var lastSentState: KaraokeAttributes.ContentState?
    private var lastSentStaleDate: Date?
    private var lastUpdateDate: Date = .distantPast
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

        if let existing = currentActivity ?? Activity<KaraokeAttributes>.activities.first(where: { $0.activityState == .active }),
           existing.activityState == .active {
            currentActivity = existing
            isActive = true
            updateIfNeeded(state: initialState, staleDate: staleDate, forceImmediate: true)
            return
        }

        pendingUpdateTask?.cancel()
        pendingUpdateTask = nil
        pendingState = nil
        pendingStaleDate = nil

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

    /// Pushes a Live Activity update only when `state` differs from the last sent state
    /// (or when `forceImmediate` updates `staleDate`, e.g., on entering background).
    public func updateIfNeeded(
        state: KaraokeAttributes.ContentState,
        staleDate: Date? = nil,
        forceImmediate: Bool = false
    ) {
        #if os(iOS)
        guard let activity = currentActivity ?? Activity<KaraokeAttributes>.activities.first(where: { $0.activityState == .active }),
              activity.activityState == .active else {
            return
        }
        currentActivity = activity
        isActive = true

        let stateChanged = state != lastSentState
        let staleChanged = forceImmediate && staleDate != lastSentStaleDate
        guard stateChanged || staleChanged else { return }

        let elapsed = Date().timeIntervalSince(lastUpdateDate)
        if forceImmediate || elapsed >= minimumUpdateInterval {
            pendingUpdateTask?.cancel()
            pendingUpdateTask = nil
            pendingState = nil
            pendingStaleDate = nil
            dispatchUpdate(state, staleDate: staleDate, on: activity)
        } else {
            pendingState = state
            pendingStaleDate = staleDate
            pendingUpdateTask?.cancel()
            let delayNanoseconds = UInt64((minimumUpdateInterval - elapsed) * 1_000_000_000)
            pendingUpdateTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: delayNanoseconds)
                guard !Task.isCancelled, let self else { return }
                guard let latest = self.pendingState,
                      let active = self.currentActivity,
                      active.activityState == .active,
                      latest != self.lastSentState else {
                    return
                }
                let latestStale = self.pendingStaleDate
                self.pendingState = nil
                self.pendingStaleDate = nil
                self.dispatchUpdate(latest, staleDate: latestStale, on: active)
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
        let activitiesToEnd = Activity<KaraokeAttributes>.activities
        currentActivity = nil
        lastSentState = nil
        lastSentStaleDate = nil
        isActive = false

        guard !activitiesToEnd.isEmpty else { return }
        let previous = inFlightUpdateTask
        inFlightUpdateTask = Task {
            await previous?.value
            for activity in activitiesToEnd {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
        #else
        lastSentState = nil
        lastSentStaleDate = nil
        isActive = false
        #endif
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
    private func dispatchUpdate(
        _ state: KaraokeAttributes.ContentState,
        staleDate: Date?,
        on activity: Activity<KaraokeAttributes>
    ) {
        lastSentState = state
        lastSentStaleDate = staleDate
        recordUpdate(at: Date())

        let content = ActivityContent(state: state, staleDate: staleDate)
        let previous = inFlightUpdateTask
        inFlightUpdateTask = Task {
            await previous?.value
            await activity.update(content)
        }
    }
    #endif
}
