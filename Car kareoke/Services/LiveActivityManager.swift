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

    private static let sessionID = "carkaraoke-live-session"
    private let minimumUpdateInterval: TimeInterval = 0.65

    #if os(iOS)
    private var currentActivity: Activity<KaraokeAttributes>?
    #endif
    private var lastSentState: KaraokeAttributes.ContentState?
    private var lastUpdateDate: Date = .distantPast
    private var pendingState: KaraokeAttributes.ContentState?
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

    /// Ensures a single Live Activity is running and updates it with `initialState`.
    public func ensureRunning(with initialState: KaraokeAttributes.ContentState) {
        #if os(iOS)
        guard areActivitiesEnabled else {
            isActive = false
            return
        }

        if let existing = currentActivity ?? Activity<KaraokeAttributes>.activities.first(where: { $0.activityState == .active }),
           existing.activityState == .active {
            currentActivity = existing
            isActive = true
            updateIfNeeded(state: initialState, forceImmediate: true)
            return
        }

        pendingUpdateTask?.cancel()
        pendingUpdateTask = nil
        pendingState = nil

        let attributes = KaraokeAttributes(songID: Self.sessionID)
        let content = ActivityContent(state: initialState, staleDate: nil)

        do {
            let activity = try Activity.request(
                attributes: attributes,
                content: content,
                pushType: nil
            )
            currentActivity = activity
            lastSentState = initialState
            lastUpdateDate = Date()
            updateCount += 1
            isActive = true
        } catch {
            currentActivity = nil
            isActive = false
        }
        #else
        isActive = false
        #endif
    }

    /// Pushes a Live Activity update only when `state` differs from the last sent state.
    public func updateIfNeeded(
        state: KaraokeAttributes.ContentState,
        forceImmediate: Bool = false
    ) {
        #if os(iOS)
        guard let activity = currentActivity ?? Activity<KaraokeAttributes>.activities.first(where: { $0.activityState == .active }),
              activity.activityState == .active else {
            return
        }
        currentActivity = activity
        isActive = true

        guard state != lastSentState else { return }

        let elapsed = Date().timeIntervalSince(lastUpdateDate)
        if forceImmediate || elapsed >= minimumUpdateInterval {
            pendingUpdateTask?.cancel()
            pendingUpdateTask = nil
            pendingState = nil
            dispatchUpdate(state, on: activity)
        } else {
            pendingState = state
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
                self.pendingState = nil
                self.dispatchUpdate(latest, on: active)
            }
        }
        #endif
    }

    public func stop() {
        pendingUpdateTask?.cancel()
        pendingUpdateTask = nil
        pendingState = nil

        #if os(iOS)
        let activitiesToEnd = Activity<KaraokeAttributes>.activities
        currentActivity = nil
        lastSentState = nil
        isActive = false

        guard !activitiesToEnd.isEmpty else { return }
        Task {
            for activity in activitiesToEnd {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
        #else
        lastSentState = nil
        isActive = false
        #endif
    }

    #if os(iOS)
    private func dispatchUpdate(
        _ state: KaraokeAttributes.ContentState,
        on activity: Activity<KaraokeAttributes>
    ) {
        lastSentState = state
        lastUpdateDate = Date()
        updateCount += 1

        let content = ActivityContent(state: state, staleDate: nil)
        Task {
            await activity.update(content)
        }
    }
    #endif
}
