//
//  LiveActivityManager.swift
//  Car kareoke
//
//  Manages a SINGLE long-lived ActivityKit Live Activity session for CarPlay
//  Dashboard and Lock Screen, with optional APNs remote push-token observation
//  so a lightweight server can push lyric line updates while the app is suspended.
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
    @Published public private(set) var lastStatusMessage: String = "Inactive"
    /// Hex-encoded ActivityKit APNs push token when `requestPushToken` is enabled
    /// (send this to a backend server to push lyric updates while the app is suspended).
    @Published public private(set) var pushTokenHex: String?

    private static let sessionID = "carkaraoke-live-session"

    /// Minimum spacing between consecutive ActivityKit updates to avoid exhausting
    /// the system update budget during rapid scrubbing.
    private let minimumUpdateInterval: TimeInterval = 0.65

    #if os(iOS)
    private var currentActivity: Activity<KaraokeAttributes>?
    private var pushTokenTask: Task<Void, Never>?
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
            lastStatusMessage = "Reconnected to active session"
            observePushTokens(for: existing)
        }
        #endif
    }

    deinit {
        pendingUpdateTask?.cancel()
        #if os(iOS)
        pushTokenTask?.cancel()
        #endif
    }

    public var areActivitiesEnabled: Bool {
        #if os(iOS)
        return ActivityAuthorizationInfo().areActivitiesEnabled
        #else
        return false
        #endif
    }

    /// Ensures a single Live Activity is running and updates it with `initialState`.
    /// Set `requestPushToken: true` once you add the Push Notifications capability + APNs backend.
    public func ensureRunning(
        with initialState: KaraokeAttributes.ContentState,
        requestPushToken: Bool = false
    ) {
        #if os(iOS)
        guard areActivitiesEnabled else {
            isActive = false
            lastStatusMessage = "Live Activities disabled in iOS Settings"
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
                pushType: requestPushToken ? .token : nil
            )
            currentActivity = activity
            lastSentState = initialState
            lastUpdateDate = Date()
            updateCount += 1
            isActive = true
            lastStatusMessage = "Live (\(initialState.songTitle))"
            if requestPushToken {
                observePushTokens(for: activity)
            }
        } catch {
            currentActivity = nil
            isActive = false
            lastStatusMessage = "Open app once to start Live Activity: \(error.localizedDescription)"
        }
        #else
        isActive = false
        lastStatusMessage = "Live Activities require an iOS device or iOS Simulator"
        #endif
    }

    /// Pushes a Live Activity update ONLY when `state` differs from the last sent state.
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
        pushTokenTask?.cancel()
        pushTokenTask = nil
        pushTokenHex = nil

        let activitiesToEnd = Activity<KaraokeAttributes>.activities
        currentActivity = nil
        lastSentState = nil
        isActive = false
        lastStatusMessage = "Stopped"

        guard !activitiesToEnd.isEmpty else { return }
        Task {
            for activity in activitiesToEnd {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
        #else
        lastSentState = nil
        isActive = false
        lastStatusMessage = "Stopped"
        #endif
    }

    #if os(iOS)
    private func observePushTokens(for activity: Activity<KaraokeAttributes>) {
        pushTokenTask?.cancel()
        pushTokenTask = Task { [weak self] in
            for await tokenData in activity.pushTokenUpdates {
                guard !Task.isCancelled else { break }
                let hex = tokenData.map { String(format: "%02x", $0) }.joined()
                await MainActor.run {
                    self?.pushTokenHex = hex
                }
            }
        }
    }

    private func dispatchUpdate(
        _ state: KaraokeAttributes.ContentState,
        on activity: Activity<KaraokeAttributes>
    ) {
        lastSentState = state
        lastUpdateDate = Date()
        updateCount += 1
        lastStatusMessage = "Updated #\(updateCount)"

        let content = ActivityContent(state: state, staleDate: nil)
        Task {
            await activity.update(content)
        }
    }
    #endif
}
