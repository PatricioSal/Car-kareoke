//
//  SpotifyClient.swift
//  Car kareoke
//
//  Connects to Spotify using OAuth 2.0 PKCE via ASWebAuthenticationSession
//  (no third-party SDK or client secret required), stores tokens in Keychain,
//  auto-refreshes expired tokens, debounces transient 204 handoffs, and anchors
//  playback to `playbackStartDate + elapsed` with configurable (3.5s / 8s) polling.
//

import AuthenticationServices
import Combine
import CryptoKit
import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

public nonisolated enum SpotifyError: LocalizedError, Sendable {
    case missingClientID
    case cancelled
    case invalidCallback
    case tokenExchangeFailed(String)
    case unauthorized
    case apiError(Int, String)

    public var errorDescription: String? {
        switch self {
        case .missingClientID:
            return "Enter your Spotify Client ID from developer.spotify.com first."
        case .cancelled:
            return "Spotify sign-in was cancelled."
        case .invalidCallback:
            return "Did not receive a valid authorization code from Spotify."
        case let .tokenExchangeFailed(reason):
            return "Spotify token exchange failed: \(reason)"
        case .unauthorized:
            return "Spotify session expired. Please reconnect Spotify."
        case let .apiError(code, message):
            return "Spotify API error (\(code)): \(message)"
        }
    }
}

@MainActor
public final class SpotifyClient: NSObject, ObservableObject {
    public static let callbackScheme = "carkaraoke"
    public static let redirectURI = "carkaraoke://spotify-callback"
    private static let scopes = "user-read-currently-playing user-read-playback-state"

    /// Default responsive polling interval; `playbackStartDate + elapsed` drives lyrics locally
    /// while end-of-track clamping catches song transitions immediately.
    public static let activePollInterval: TimeInterval = SpotifyPollMode.responsive.activeInterval
    public static let pausedPollInterval: TimeInterval = SpotifyPollMode.responsive.pausedInterval
    public static let jitterDeadband: TimeInterval = 0.45
    public static let frozenProgressThreshold: TimeInterval = 0.05
    public static let backwardSeekThreshold: TimeInterval = 0.25
    public static let highRTTThreshold: TimeInterval = 3.0

    public var pollMode: SpotifyPollMode = .responsive

    @Published public var clientID: String
    @Published public private(set) var isConnected: Bool = false
    @Published public private(set) var isMonitoring: Bool = false
    @Published public private(set) var isRateLimited: Bool = false
    @Published public private(set) var latestTrack: ExternalTrackInfo?
    @Published public private(set) var statusMessage: String = "Not connected to Spotify"

    public var onTrackUpdate: ((ExternalTrackInfo?) -> Void)?
    public var onSessionExpired: ((String) -> Void)?

    private var accessToken: String?
    private var refreshToken: String?
    private var tokenExpiry: Date?
    private var authSession: ASWebAuthenticationSession?
    private var pollTask: Task<Void, Never>?
    private var inFlightPollTask: Task<Double, Never>?
    private var inFlightRefreshTask: Task<Void, Error>?
    private var consecutiveEmptyPolls: Int = 0
    private var pendingBackwardAnchor: Date?
    private var pendingForceReanchor: Bool = false
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
        self.clientID = KeychainStore.load(.spotifyClientID) ?? ""
        super.init()
        restoreTokensFromKeychain()
    }

    deinit {
        pollTask?.cancel()
        inFlightPollTask?.cancel()
        inFlightRefreshTask?.cancel()
    }

    /// Persists `clientID` to Keychain on submit / sign-in rather than every keystroke.
    public func saveClientID() {
        KeychainStore.save(clientID, for: .spotifyClientID)
    }

    // MARK: - Current Playback Time (Computed from Playback Start Timestamp + Elapsed)

    public var currentPlaybackTime: TimeInterval {
        latestTrack?.estimatedCurrentTime() ?? 0
    }

    // MARK: - OAuth 2.0 PKCE Connect & Disconnect

    public func connectWithOAuth() async throws {
        saveClientID()
        let trimmedClientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedClientID.isEmpty else {
            throw SpotifyError.missingClientID
        }

        let verifier = Self.generateCodeVerifier()
        let challenge = Self.generateCodeChallenge(for: verifier)
        let state = UUID().uuidString

        var components = URLComponents(string: "https://accounts.spotify.com/authorize")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: trimmedClientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: Self.redirectURI),
            URLQueryItem(name: "scope", value: Self.scopes),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "state", value: state)
        ]

        guard let authURL = components.url else {
            throw SpotifyError.invalidCallback
        }

        let callbackURL = try await startWebAuthSession(url: authURL)
        guard let callbackComponents = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false) else {
            throw SpotifyError.invalidCallback
        }
        if let oauthError = callbackComponents.queryItems?.first(where: { $0.name == "error" })?.value {
            if oauthError == "access_denied" {
                throw SpotifyError.cancelled
            }
            throw SpotifyError.invalidCallback
        }
        guard let returnedState = callbackComponents.queryItems?.first(where: { $0.name == "state" })?.value,
              returnedState == state,
              let code = callbackComponents.queryItems?.first(where: { $0.name == "code" })?.value,
              !code.isEmpty else {
            throw SpotifyError.invalidCallback
        }

        try await exchangeAuthorizationCode(code, verifier: verifier, clientID: trimmedClientID)
        statusMessage = "Connected to Spotify"
    }

    /// Allows pasting a temporary Spotify Bearer token (e.g., from Spotify Web API Console) for rapid testing.
    public func saveManualAccessToken(_ token: String, expiresIn: TimeInterval = 3500) {
        let cleaned = token
            .replacingOccurrences(of: "Bearer ", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }

        accessToken = cleaned
        refreshToken = nil
        tokenExpiry = Date().addingTimeInterval(expiresIn)
        consecutiveEmptyPolls = 0
        KeychainStore.save(cleaned, for: .spotifyAccessToken)
        KeychainStore.delete(.spotifyRefreshToken)
        KeychainStore.save(String(tokenExpiry!.timeIntervalSince1970), for: .spotifyTokenExpiry)
        isConnected = true
        statusMessage = "Connected (Manual Token)"
    }

    public func disconnect() {
        stopMonitoring()
        clearAuthTokens()
        latestTrack = nil
        isRateLimited = false
        consecutiveEmptyPolls = 0
        pendingBackwardAnchor = nil
        pendingForceReanchor = false
        statusMessage = "Disconnected from Spotify"
    }

    /// Computes the next poll delay, waking up ~0.5s after the track's expected end
    /// so song changes load immediately in both Responsive and Battery Saver modes.
    public nonisolated static func nextPollDelay(
        for track: ExternalTrackInfo,
        mode: SpotifyPollMode,
        at now: Date = Date()
    ) -> TimeInterval {
        guard track.isPlaying else {
            return mode.pausedInterval
        }
        let base = mode.activeInterval
        let remaining = track.duration - track.estimatedCurrentTime(at: now)
        if remaining <= 0 {
            return 1.5
        }
        if remaining + 0.5 < base {
            return max(1.2, remaining + 0.5)
        }
        return base
    }

    // MARK: - Low-Frequency State Monitoring

    public func startMonitoring() {
        guard isConnected else {
            statusMessage = "Connect Spotify first."
            return
        }
        stopMonitoring()
        isMonitoring = true
        consecutiveEmptyPolls = 0
        pendingBackwardAnchor = nil
        pendingForceReanchor = false
        statusMessage = "Checking Spotify playback…"

        pollTask = Task { [weak self] in
            var nextDelaySeconds: Double = self?.pollMode.activeInterval ?? Self.activePollInterval
            while !Task.isCancelled {
                guard let self, self.isConnected else { break }
                nextDelaySeconds = await self.pollOnce()
                if !self.isConnected || !self.isMonitoring { break }
                let safeDelay = nextDelaySeconds.isFinite
                    ? min(max(1.2, nextDelaySeconds), 120.0)
                    : Self.activePollInterval
                let nanos = UInt64(safeDelay * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanos)
            }
        }
    }

    public func stopMonitoring() {
        pollTask?.cancel()
        pollTask = nil
        isMonitoring = false
    }

    /// Coalesces overlapping polls (background loop + Resync) so only one HTTP request runs at a time.
    /// Pass `forceReanchor: true` from explicit user Resync to accept Spotify's fresh position immediately.
    @discardableResult
    public func pollOnce(forceReanchor: Bool = false) async -> Double {
        if forceReanchor {
            pendingForceReanchor = true
        }
        if let existing = inFlightPollTask {
            return await existing.value
        }
        let task = Task<Double, Never> { @MainActor [weak self] in
            guard let self else { return Self.activePollInterval }
            return await self.performPollOnce()
        }
        inFlightPollTask = task
        let result = await task.value
        inFlightPollTask = nil
        return result
    }

    private func performPollOnce() async -> Double {
        defer { pendingForceReanchor = false }
        do {
            let token = try await validAccessToken()
            var request = URLRequest(
                url: URL(string: "https://api.spotify.com/v1/me/player/currently-playing")!,
                cachePolicy: .reloadIgnoringLocalCacheData,
                timeoutInterval: 10
            )
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")

            let requestStartedAt = Date()
            let (data, response) = try await session.data(for: request)
            let responseReceivedAt = Date()
            let rtt = max(0, responseReceivedAt.timeIntervalSince(requestStartedAt))
            // Midpoint compensates for HTTP round-trip latency when anchoring playbackStartDate.
            let referenceDate = requestStartedAt.addingTimeInterval(rtt / 2.0)

            guard let http = response as? HTTPURLResponse else { return pollMode.pausedInterval }

            switch http.statusCode {
            case 204:
                isRateLimited = false
                consecutiveEmptyPolls += 1
                // Debounce a single transient 204 (track transition / CarPlay Spotify Connect handoff)
                // so the lyrics don't flash Standby or zero out mid-transition.
                if consecutiveEmptyPolls == 1, latestTrack != nil {
                    return 2.0
                }
                latestTrack = nil
                pendingBackwardAnchor = nil
                statusMessage = "Nothing playing on Spotify right now"
                onTrackUpdate?(nil)
                return pollMode.pausedInterval

            case 200:
                isRateLimited = false
                consecutiveEmptyPolls = 0
                let forceReanchor = pendingForceReanchor
                if let decoded = try Self.decodeCurrentlyPlaying(from: data, capturedAt: referenceDate) {
                    let stabilized = stabilizePlaybackStart(
                        decoded,
                        previous: latestTrack,
                        rtt: rtt,
                        forceReanchor: forceReanchor
                    )
                    latestTrack = stabilized
                    statusMessage = stabilized.isPlaying
                        ? "Following Spotify: \(stabilized.title)"
                        : "Spotify paused: \(stabilized.title)"
                    onTrackUpdate?(stabilized)
                    return Self.nextPollDelay(for: stabilized, mode: pollMode, at: responseReceivedAt)
                } else {
                    latestTrack = nil
                    pendingBackwardAnchor = nil
                    statusMessage = "Unsupported Spotify item (podcast/ad)"
                    onTrackUpdate?(nil)
                    return pollMode.pausedInterval
                }

            case 401:
                isRateLimited = false
                if refreshToken != nil {
                    do {
                        try await refreshAccessToken()
                        return 1.5
                    } catch SpotifyError.unauthorized, SpotifyError.missingClientID {
                        handlePermanentAuthFailure()
                        return 0
                    }
                }
                handlePermanentAuthFailure()
                return 0

            case 429:
                isRateLimited = true
                let rawRetry = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "8") ?? 8.0
                let retryAfter = rawRetry.isFinite ? min(max(rawRetry, 6.0), 120.0) : 8.0
                statusMessage = "Spotify rate limit — retrying in \(Int(retryAfter))s"
                return retryAfter

            default:
                statusMessage = "Spotify API returned HTTP \(http.statusCode)"
                return pollMode.activeInterval
            }
        } catch SpotifyError.unauthorized {
            handlePermanentAuthFailure()
            return 0
        } catch {
            // Transient network error (e.g. cellular drop while driving): preserve tokens & retry cleanly.
            statusMessage = "Waiting for connection: \(error.localizedDescription)"
            return pollMode.activeInterval
        }
    }

    // MARK: - JSON Decoding (Unit-Testable)

    private nonisolated struct SpotifyCurrentlyPlayingDTO: Decodable {
        nonisolated struct ArtistDTO: Decodable {
            let name: String
        }
        nonisolated struct AlbumDTO: Decodable {
            let name: String
        }
        nonisolated struct TrackItemDTO: Decodable {
            let name: String
            let duration_ms: Int
            let artists: [ArtistDTO]
            let album: AlbumDTO?
        }

        let is_playing: Bool
        let progress_ms: Int?
        let currently_playing_type: String?
        let item: TrackItemDTO?
    }

    public nonisolated static func decodeCurrentlyPlaying(
        from data: Data,
        capturedAt: Date = Date()
    ) throws -> ExternalTrackInfo? {
        let dto = try JSONDecoder().decode(SpotifyCurrentlyPlayingDTO.self, from: data)
        if let type = dto.currently_playing_type, type != "track" {
            return nil
        }
        guard let item = dto.item else { return nil }

        let artistNames = item.artists.map(\.name).joined(separator: ", ")
        let progressSeconds = Double(dto.progress_ms ?? 0) / 1000.0
        let playbackStart = dto.is_playing ? capturedAt.addingTimeInterval(-progressSeconds) : nil
        return ExternalTrackInfo(
            source: .spotify,
            title: item.name,
            artist: artistNames.isEmpty ? "Unknown Artist" : artistNames,
            album: item.album?.name,
            duration: Double(item.duration_ms) / 1000.0,
            progress: progressSeconds,
            isPlaying: dto.is_playing,
            capturedAt: capturedAt,
            playbackStartDate: playbackStart
        )
    }

    /// Guards `playbackStartDate` against stale/frozen/lagging Spotify Connect responses
    /// while snapping immediately on forward corrections, genuine backward seeks/restarts,
    /// confirmed audio stalls, or explicit user Resync.
    internal func stabilizePlaybackStart(
        _ incoming: ExternalTrackInfo,
        previous: ExternalTrackInfo?,
        rtt: TimeInterval = 0,
        forceReanchor: Bool = false
    ) -> ExternalTrackInfo {
        guard let previous,
              previous.trackKey == incoming.trackKey,
              previous.isPlaying,
              incoming.isPlaying,
              let previousStart = previous.playbackStartDate,
              let incomingStart = incoming.playbackStartDate else {
            pendingBackwardAnchor = nil
            return incoming
        }

        if forceReanchor {
            pendingBackwardAnchor = nil
            return incoming
        }

        let elapsedBetweenPolls = incoming.capturedAt.timeIntervalSince(previous.capturedAt)
        let progressDelta = incoming.progress - previous.progress
        // Positive shift = incoming claims playback is BEHIND local clock (stale/lag/stall/rewind).
        // Negative shift = incoming claims playback is AHEAD of local clock (forward seek / catch-up).
        let signedStartShift = incomingStart.timeIntervalSince(previousStart)

        // 1. Frozen/stale Spotify Connect snapshot: `progress_ms` did not advance while playing
        //    over >= 0.5s of wall-clock time. Keep local anchor & previous capture timestamp so
        //    consecutive frozen polls remain recognized as stale.
        if elapsedBetweenPolls >= 0.5, abs(progressDelta) < Self.frozenProgressThreshold {
            return ExternalTrackInfo(
                source: incoming.source,
                title: incoming.title,
                artist: incoming.artist,
                album: incoming.album,
                duration: incoming.duration,
                progress: previous.progress,
                isPlaying: incoming.isPlaying,
                capturedAt: previous.capturedAt,
                playbackStartDate: previousStart
            )
        }

        // 2. Genuine backward seek or track restart: reported `progress_ms` actually decreased.
        if progressDelta < -Self.backwardSeekThreshold {
            pendingBackwardAnchor = nil
            return incoming
        }

        // 3. Tiny network jitter (< 0.45s): keep existing anchor for smooth playback.
        if abs(signedStartShift) < Self.jitterDeadband {
            pendingBackwardAnchor = nil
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

        // 4. High-RTT cellular spike (> 3s): don't corrupt a good anchor unless it's an unmistakable seek.
        if rtt > Self.highRTTThreshold, abs(signedStartShift) <= rtt + 1.0 {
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

        // 5. Forward correction (Spotify is ahead of local clock): stale responses cannot come
        //    from the future, so accept immediately to catch forward seeks & initial lag.
        if signedStartShift < 0 {
            pendingBackwardAnchor = nil
            return incoming
        }

        // 6. Backward drift while `progress_ms` still advanced (Spotify Connect background lag vs.
        //    genuine cellular audio stall). Require two agreeing consecutive polls before pulling the
        //    anchor backward so creeping cloud lag can never drag lyrics verses behind.
        if let pending = pendingBackwardAnchor,
           abs(incomingStart.timeIntervalSince(pending)) < Self.jitterDeadband {
            pendingBackwardAnchor = nil
            return incoming
        }

        pendingBackwardAnchor = incomingStart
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

    // MARK: - Token Management & PKCE Helpers

    private nonisolated struct TokenResponseDTO: Decodable {
        let access_token: String
        let expires_in: Int
        let refresh_token: String?
    }

    private nonisolated struct OAuthErrorDTO: Decodable {
        let error: String?
        let error_description: String?
    }

    private func exchangeAuthorizationCode(
        _ code: String,
        verifier: String,
        clientID: String
    ) async throws {
        var request = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 12
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formEncodedBody([
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": Self.redirectURI,
            "client_id": clientID,
            "code_verifier": verifier
        ])

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            let parsed = try? JSONDecoder().decode(OAuthErrorDTO.self, from: data)
            let reason = parsed?.error_description ?? parsed?.error ?? "HTTP \(statusCode)"
            throw SpotifyError.tokenExchangeFailed(reason)
        }

        let decoded = try JSONDecoder().decode(TokenResponseDTO.self, from: data)
        storeTokens(access: decoded.access_token, refresh: decoded.refresh_token, expiresIn: decoded.expires_in)
    }

    /// Coalesces concurrent token refreshes so rotated Spotify refresh tokens are never sent twice.
    private func refreshAccessToken() async throws {
        if let existing = inFlightRefreshTask {
            try await existing.value
            return
        }
        let task = Task<Void, Error> { @MainActor [weak self] in
            guard let self else { throw SpotifyError.unauthorized }
            try await self.performTokenRefresh()
        }
        inFlightRefreshTask = task
        defer { inFlightRefreshTask = nil }
        try await task.value
    }

    private func performTokenRefresh() async throws {
        guard let refreshToken, !refreshToken.isEmpty else {
            throw SpotifyError.unauthorized
        }
        let trimmedClientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedClientID.isEmpty else {
            throw SpotifyError.missingClientID
        }

        var request = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 12
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formEncodedBody([
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": trimmedClientID
        ])

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }

        if http.statusCode == 400 || http.statusCode == 401 {
            // Permanent refresh failure (revoked or invalid_grant).
            throw SpotifyError.unauthorized
        }

        guard (200...299).contains(http.statusCode) else {
            throw SpotifyError.apiError(http.statusCode, "Temporary token refresh error")
        }

        let decoded = try JSONDecoder().decode(TokenResponseDTO.self, from: data)
        storeTokens(
            access: decoded.access_token,
            refresh: decoded.refresh_token ?? refreshToken,
            expiresIn: decoded.expires_in
        )
    }

    private func validAccessToken() async throws -> String {
        if let token = accessToken {
            if let expiry = tokenExpiry {
                if Date().addingTimeInterval(60) < expiry {
                    return token
                }
            } else {
                return token
            }
        }

        if refreshToken != nil {
            try await refreshAccessToken()
            if let refreshed = accessToken {
                return refreshed
            }
        }

        // Never return an expired access token when no refresh token is available.
        throw SpotifyError.unauthorized
    }

    private func handlePermanentAuthFailure() {
        stopMonitoring()
        clearAuthTokens()
        let message = SpotifyError.unauthorized.localizedDescription
        statusMessage = message
        onSessionExpired?(message)
    }

    private func clearAuthTokens() {
        accessToken = nil
        refreshToken = nil
        tokenExpiry = nil
        isConnected = false
        KeychainStore.delete(.spotifyAccessToken)
        KeychainStore.delete(.spotifyRefreshToken)
        KeychainStore.delete(.spotifyTokenExpiry)
    }

    private func storeTokens(access: String, refresh: String?, expiresIn: Int) {
        let expiry = Date().addingTimeInterval(TimeInterval(max(expiresIn - 60, 60)))
        accessToken = access
        tokenExpiry = expiry
        KeychainStore.save(access, for: .spotifyAccessToken)
        KeychainStore.save(String(expiry.timeIntervalSince1970), for: .spotifyTokenExpiry)

        if let refresh, !refresh.isEmpty {
            refreshToken = refresh
            KeychainStore.save(refresh, for: .spotifyRefreshToken)
        }
        isConnected = true
    }

    private func restoreTokensFromKeychain() {
        accessToken = KeychainStore.load(.spotifyAccessToken)
        refreshToken = KeychainStore.load(.spotifyRefreshToken)
        if let rawExpiry = KeychainStore.load(.spotifyTokenExpiry),
           let seconds = Double(rawExpiry) {
            tokenExpiry = Date(timeIntervalSince1970: seconds)
        }

        // Don't mark connected if only an already-expired manual token exists without a refresh token.
        if refreshToken != nil {
            isConnected = true
        } else if accessToken != nil, let expiry = tokenExpiry, Date() < expiry {
            isConnected = true
        } else if accessToken != nil, tokenExpiry == nil {
            isConnected = true
        } else {
            clearAuthTokens()
        }

        if isConnected {
            statusMessage = "Connected to Spotify"
        }
    }

    private func startWebAuthSession(url: URL) async throws -> URL {
        #if canImport(UIKit)
        let hasWindowScene = UIApplication.shared.connectedScenes.contains { $0 is UIWindowScene }
        guard hasWindowScene else {
            throw SpotifyError.invalidCallback
        }
        #endif
        return try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(
                url: url,
                callbackURLScheme: Self.callbackScheme
            ) { [weak self] callbackURL, error in
                self?.authSession = nil
                if let callbackURL {
                    continuation.resume(returning: callbackURL)
                } else if let authError = error as? ASWebAuthenticationSessionError,
                          authError.code == .canceledLogin {
                    continuation.resume(throwing: SpotifyError.cancelled)
                } else {
                    continuation.resume(throwing: error ?? SpotifyError.invalidCallback)
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.authSession = session
            session.start()
        }
    }

    internal nonisolated static func generateCodeVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 48)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            var rng = SystemRandomNumberGenerator()
            for index in bytes.indices {
                bytes[index] = UInt8.random(in: 0...255, using: &rng)
            }
        }
        return base64URLEncode(Data(bytes))
    }

    internal nonisolated static func generateCodeChallenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return base64URLEncode(Data(digest))
    }

    private nonisolated static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func formEncodedBody(_ pairs: [String: String]) -> Data? {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?")
        let string = pairs
            .map { key, value in
                let encodedKey = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
                let encodedVal = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
                return "\(encodedKey)=\(encodedVal)"
            }
            .joined(separator: "&")
        return string.data(using: .utf8)
    }
}

extension SpotifyClient: ASWebAuthenticationPresentationContextProviding {
    public func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        #if canImport(UIKit)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let keyWindow = scenes.flatMap(\.windows).first(where: \.isKeyWindow) {
            return keyWindow
        }
        if let existingWindow = scenes.first?.windows.first {
            return existingWindow
        }
        if let firstScene = scenes.first {
            return UIWindow(windowScene: firstScene)
        }
        fatalError("No active UIWindowScene available for ASWebAuthenticationSession.")
        #elseif canImport(AppKit)
        return NSApplication.shared.keyWindow ?? NSApplication.shared.windows.first ?? ASPresentationAnchor()
        #else
        return ASPresentationAnchor()
        #endif
    }
}
