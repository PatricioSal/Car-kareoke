//
//  SpotifyClient.swift
//  Car kareoke
//
//  Connects to Spotify using OAuth 2.0 PKCE via ASWebAuthenticationSession
//  (no third-party SDK or client secret required), stores tokens in Keychain,
//  auto-refreshes expired tokens, and polls /v1/me/player/currently-playing.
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

    @Published public var clientID: String {
        didSet {
            KeychainStore.save(clientID, for: .spotifyClientID)
        }
    }
    @Published public private(set) var isConnected: Bool = false
    @Published public private(set) var isMonitoring: Bool = false
    @Published public private(set) var latestTrack: ExternalTrackInfo?
    @Published public private(set) var statusMessage: String = "Not connected to Spotify"

    public var onTrackUpdate: ((ExternalTrackInfo?) -> Void)?

    private var accessToken: String?
    private var refreshToken: String?
    private var tokenExpiry: Date?
    private var authSession: ASWebAuthenticationSession?
    private var pollTask: Task<Void, Never>?
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
        self.clientID = KeychainStore.load(.spotifyClientID) ?? ""
        super.init()
        restoreTokensFromKeychain()
    }

    deinit {
        pollTask?.cancel()
    }

    // MARK: - Current Playback Time (Computed from Playback Start Timestamp + Elapsed)

    public var playbackStartDate: Date? {
        latestTrack?.playbackStartDate
    }

    public var currentPlaybackTime: TimeInterval {
        latestTrack?.estimatedCurrentTime() ?? 0
    }

    // MARK: - OAuth 2.0 PKCE Connect & Disconnect

    public func connectWithOAuth() async throws {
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
        guard let callbackComponents = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false),
              let returnedState = callbackComponents.queryItems?.first(where: { $0.name == "state" })?.value,
              returnedState == state,
              let code = callbackComponents.queryItems?.first(where: { $0.name == "code" })?.value else {
            throw SpotifyError.invalidCallback
        }

        try await exchangeAuthorizationCode(code, verifier: verifier, clientID: trimmedClientID)
        statusMessage = "Connected to Spotify"
    }

    /// Allows pasting a temporary Spotify Bearer token (e.g., from Spotify Web API Console) for rapid testing.
    public func saveManualAccessToken(_ token: String) {
        let cleaned = token
            .replacingOccurrences(of: "Bearer ", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }

        accessToken = cleaned
        refreshToken = nil
        tokenExpiry = Date().addingTimeInterval(3500)
        KeychainStore.save(cleaned, for: .spotifyAccessToken)
        KeychainStore.delete(.spotifyRefreshToken)
        KeychainStore.save(String(tokenExpiry!.timeIntervalSince1970), for: .spotifyTokenExpiry)
        isConnected = true
        statusMessage = "Connected (Manual Token)"
    }

    public func disconnect() {
        stopMonitoring()
        accessToken = nil
        refreshToken = nil
        tokenExpiry = nil
        latestTrack = nil
        isConnected = false
        KeychainStore.delete(.spotifyAccessToken)
        KeychainStore.delete(.spotifyRefreshToken)
        KeychainStore.delete(.spotifyTokenExpiry)
        statusMessage = "Disconnected from Spotify"
    }

    // MARK: - Polling Currently Playing

    public func startMonitoring() {
        guard isConnected else {
            statusMessage = "Connect Spotify first."
            return
        }
        stopMonitoring()
        isMonitoring = true
        statusMessage = "Checking Spotify playback…"

        pollTask = Task { [weak self] in
            var nextDelaySeconds: Double = 3.5
            while !Task.isCancelled {
                guard let self else { break }
                nextDelaySeconds = await self.pollOnce()
                let nanos = UInt64(max(1.5, nextDelaySeconds) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanos)
            }
        }
    }

    public func stopMonitoring() {
        pollTask?.cancel()
        pollTask = nil
        isMonitoring = false
    }

    @discardableResult
    public func pollOnce() async -> Double {
        do {
            let token = try await validAccessToken()
            var request = URLRequest(url: URL(string: "https://api.spotify.com/v1/me/player/currently-playing")!)
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.timeoutInterval = 10

            let requestStartedAt = Date()
            let (data, response) = try await session.data(for: request)
            let responseReceivedAt = Date()
            // Midpoint compensates for HTTP round-trip latency when anchoring playbackStartDate.
            let halfRTT = max(0, responseReceivedAt.timeIntervalSince(requestStartedAt)) / 2.0
            let referenceDate = requestStartedAt.addingTimeInterval(halfRTT)

            guard let http = response as? HTTPURLResponse else { return 4.0 }

            switch http.statusCode {
            case 204:
                latestTrack = nil
                statusMessage = "Nothing playing on Spotify right now"
                onTrackUpdate?(nil)
                return 4.5

            case 200:
                if let decoded = try Self.decodeCurrentlyPlaying(from: data, capturedAt: referenceDate) {
                    let stabilized = stabilizePlaybackStart(decoded, previous: latestTrack)
                    latestTrack = stabilized
                    statusMessage = stabilized.isPlaying
                        ? "Following Spotify: \(stabilized.title)"
                        : "Spotify paused: \(stabilized.title)"
                    onTrackUpdate?(stabilized)
                    return stabilized.isPlaying ? 3.5 : 5.0
                } else {
                    latestTrack = nil
                    statusMessage = "Unsupported Spotify item (podcast/ad)"
                    onTrackUpdate?(nil)
                    return 5.0
                }

            case 401:
                // Try one automatic refresh before surfacing unauthorized.
                if refreshToken != nil {
                    try await refreshAccessToken()
                    return 1.5
                }
                isConnected = false
                statusMessage = SpotifyError.unauthorized.localizedDescription
                return 8.0

            case 429:
                let retryAfter = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "6") ?? 6.0
                statusMessage = "Spotify rate limit — retrying in \(Int(retryAfter))s"
                return max(retryAfter, 5.0)

            default:
                statusMessage = "Spotify API returned HTTP \(http.statusCode)"
                return 6.0
            }
        } catch {
            statusMessage = error.localizedDescription
            return 6.0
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

    /// Preserves the existing `playbackStartDate` across polls when the track is unchanged
    /// and Spotify's reported `progress_ms` is within normal network jitter (< 1.2s),
    /// preventing micro-stutters while still snapping immediately on real seeks.
    private func stabilizePlaybackStart(
        _ incoming: ExternalTrackInfo,
        previous: ExternalTrackInfo?
    ) -> ExternalTrackInfo {
        guard let previous,
              previous.trackKey == incoming.trackKey,
              previous.isPlaying,
              incoming.isPlaying,
              let previousStart = previous.playbackStartDate,
              let incomingStart = incoming.playbackStartDate else {
            return incoming
        }

        let drift = abs(incomingStart.timeIntervalSince(previousStart))
        guard drift < 1.2 else {
            return incoming
        }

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

    private struct TokenResponseDTO: Decodable {
        let access_token: String
        let expires_in: Int
        let refresh_token: String?
    }

    private func exchangeAuthorizationCode(
        _ code: String,
        verifier: String,
        clientID: String
    ) async throws {
        var request = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        request.httpMethod = "POST"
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
            let body = String(data: data, encoding: .utf8) ?? "Unknown error"
            throw SpotifyError.tokenExchangeFailed(body)
        }

        let decoded = try JSONDecoder().decode(TokenResponseDTO.self, from: data)
        storeTokens(access: decoded.access_token, refresh: decoded.refresh_token, expiresIn: decoded.expires_in)
    }

    private func refreshAccessToken() async throws {
        guard let refreshToken, !refreshToken.isEmpty else {
            throw SpotifyError.unauthorized
        }
        let trimmedClientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedClientID.isEmpty else {
            throw SpotifyError.missingClientID
        }

        var request = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formEncodedBody([
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": trimmedClientID
        ])

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw SpotifyError.unauthorized
        }

        let decoded = try JSONDecoder().decode(TokenResponseDTO.self, from: data)
        storeTokens(
            access: decoded.access_token,
            refresh: decoded.refresh_token ?? refreshToken,
            expiresIn: decoded.expires_in
        )
    }

    private func validAccessToken() async throws -> String {
        if let token = accessToken, let expiry = tokenExpiry, Date().addingTimeInterval(60) < expiry {
            return token
        }
        if refreshToken != nil {
            try await refreshAccessToken()
            if let refreshed = accessToken {
                return refreshed
            }
        }
        if let token = accessToken {
            return token
        }
        throw SpotifyError.unauthorized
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
        isConnected = (accessToken != nil || refreshToken != nil)
        if isConnected {
            statusMessage = "Connected to Spotify"
        }
    }

    private func startWebAuthSession(url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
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

    private static func generateCodeVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 48)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URLEncode(Data(bytes))
    }

    private static func generateCodeChallenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return base64URLEncode(Data(digest))
    }

    private static func base64URLEncode(_ data: Data) -> String {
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
