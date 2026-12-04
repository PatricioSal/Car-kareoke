//
//  LyricsLookupService.swift
//  Car kareoke
//
//  Fetches synced .lrc lyrics for Apple Music & Spotify tracks using:
//    1. LRCLIB (https://lrclib.net) — free, open, no API key required
//    2. Musixmatch API (optional user-supplied API key in Keychain)
//  Includes on-disk JSON caching and a plain-lyrics timing fallback when only
//  unsynced lyrics are available.
//

import CryptoKit
import Foundation

public nonisolated enum LyricsLookupError: LocalizedError, Sendable {
    case invalidQuery
    case notFound(title: String, artist: String)
    case networkError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidQuery:
            return "Track title is empty."
        case let .notFound(title, artist):
            return "No lyrics found for \"\(title)\" by \(artist)."
        case let .networkError(message):
            return "Lyrics lookup failed: \(message)"
        }
    }
}

public nonisolated final class LyricsLookupService: Sendable {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    /// Fetches synced lyrics (or estimated plain lyrics fallback) for a track.
    public func fetchLyrics(
        title: String,
        artist: String,
        album: String? = nil,
        duration: TimeInterval? = nil,
        preference: LyricsProviderPreference = .lrclibOnly,
        musixmatchAPIKey: String? = nil
    ) async throws -> LyricsFetchResult {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTitle.isEmpty else {
            throw LyricsLookupError.invalidQuery
        }

        let cacheKey = Self.makeCacheKey(
            title: cleanTitle,
            artist: cleanArtist,
            duration: duration,
            preference: preference
        )
        if let cached = loadCachedResult(forKey: cacheKey) {
            return cached
        }

        // 1. Optional Musixmatch provider if user enabled it and provided an API key.
        if preference == .musixmatchThenLRCLIB,
           let apiKey = musixmatchAPIKey?.trimmingCharacters(in: .whitespacesAndNewlines),
           !apiKey.isEmpty {
            if let mxm = try? await fetchFromMusixmatch(
                title: cleanTitle,
                artist: cleanArtist,
                duration: duration,
                apiKey: apiKey
            ) {
                saveCachedResult(mxm, forKey: cacheKey)
                return mxm
            }
        }

        // 2. LRCLIB exact match (/api/get), then fuzzy search (/api/search).
        if let exact = try await fetchFromLRCLIBGet(
            title: cleanTitle,
            artist: cleanArtist,
            album: album,
            duration: duration
        ) {
            saveCachedResult(exact, forKey: cacheKey)
            return exact
        }

        if let searched = try await fetchFromLRCLIBSearch(
            title: cleanTitle,
            artist: cleanArtist,
            duration: duration
        ) {
            saveCachedResult(searched, forKey: cacheKey)
            return searched
        }

        throw LyricsLookupError.notFound(title: cleanTitle, artist: cleanArtist)
    }

    // MARK: - Plain Lyrics Timing Fallback

    /// Evenly distributes unsynced plain lyrics across the track duration when no `.lrc` timestamps exist.
    public static func distributePlainLyrics(
        _ plainLyrics: String,
        duration: TimeInterval
    ) -> [LyricLine] {
        let nonEmpty = plainLyrics
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !nonEmpty.isEmpty else { return [] }

        let safeDuration = max(duration, Double(nonEmpty.count) * 3.0)
        let startOffset = min(4.0, safeDuration * 0.05)
        let endTime = max(startOffset + 1.0, safeDuration * 0.92)
        let span = endTime - startOffset
        let step = nonEmpty.count > 1 ? span / Double(nonEmpty.count - 1) : 0

        return nonEmpty.enumerated().map { index, line in
            LyricLine(time: startOffset + Double(index) * step, text: line)
        }
    }

    // MARK: - LRCLIB API

    private struct LRCLIBTrackDTO: Decodable {
        let trackName: String?
        let artistName: String?
        let duration: Double?
        let syncedLyrics: String?
        let plainLyrics: String?
    }

    private func fetchFromLRCLIBGet(
        title: String,
        artist: String,
        album: String?,
        duration: TimeInterval?
    ) async throws -> LyricsFetchResult? {
        var components = URLComponents(string: "https://lrclib.net/api/get")!
        var items: [URLQueryItem] = [
            URLQueryItem(name: "track_name", value: title),
            URLQueryItem(name: "artist_name", value: artist)
        ]
        if let album, !album.isEmpty {
            items.append(URLQueryItem(name: "album_name", value: album))
        }
        if let duration, duration > 0 {
            items.append(URLQueryItem(name: "duration", value: String(Int(duration.rounded()))))
        }
        components.queryItems = items

        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue("CarKaraoke/1.0 (iOS CarPlay Lyrics)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 12

        let (data, response) = try await performRequest(request)
        guard let http = response as? HTTPURLResponse else { return nil }
        if http.statusCode == 404 { return nil }
        guard (200...299).contains(http.statusCode) else { return nil }

        let dto = try JSONDecoder().decode(LRCLIBTrackDTO.self, from: data)
        return Self.result(from: dto, fallbackTitle: title, fallbackArtist: artist, fallbackDuration: duration)
    }

    private func fetchFromLRCLIBSearch(
        title: String,
        artist: String,
        duration: TimeInterval?
    ) async throws -> LyricsFetchResult? {
        var components = URLComponents(string: "https://lrclib.net/api/search")!
        var items = [URLQueryItem(name: "track_name", value: title)]
        if !artist.isEmpty {
            items.append(URLQueryItem(name: "artist_name", value: artist))
        }
        components.queryItems = items

        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue("CarKaraoke/1.0 (iOS CarPlay Lyrics)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 12

        let (data, response) = try await performRequest(request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            return nil
        }

        let candidates = try JSONDecoder().decode([LRCLIBTrackDTO].self, from: data)
        guard !candidates.isEmpty else { return nil }

        // Prefer synced lyrics, then closest duration match.
        let sorted = candidates.sorted { lhs, rhs in
            let lhsSynced = !(lhs.syncedLyrics ?? "").isEmpty
            let rhsSynced = !(rhs.syncedLyrics ?? "").isEmpty
            if lhsSynced != rhsSynced { return lhsSynced }
            if let targetDuration = duration, targetDuration.isFinite,
               let lDur = lhs.duration, lDur.isFinite,
               let rDur = rhs.duration, rDur.isFinite {
                return abs(lDur - targetDuration) < abs(rDur - targetDuration)
            }
            return false
        }

        for candidate in sorted {
            if let match = Self.result(
                from: candidate,
                fallbackTitle: title,
                fallbackArtist: artist,
                fallbackDuration: duration
            ) {
                return match
            }
        }
        return nil
    }

    private static func result(
        from dto: LRCLIBTrackDTO,
        fallbackTitle: String,
        fallbackArtist: String,
        fallbackDuration: TimeInterval?
    ) -> LyricsFetchResult? {
        let resolvedTitle = (dto.trackName?.isEmpty == false ? dto.trackName! : fallbackTitle)
        let resolvedArtist = (dto.artistName?.isEmpty == false ? dto.artistName! : fallbackArtist)

        if let synced = dto.syncedLyrics, !synced.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let lines = LRCParser.parseLines(synced)
            if !lines.isEmpty {
                return LyricsFetchResult(
                    title: resolvedTitle,
                    artist: resolvedArtist,
                    lines: lines,
                    providerName: "LRCLIB (Synced)",
                    isTimeSynced: true
                )
            }
        }

        if let plain = dto.plainLyrics, !plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let duration = dto.duration ?? fallbackDuration ?? 180
            let lines = distributePlainLyrics(plain, duration: duration)
            if !lines.isEmpty {
                return LyricsFetchResult(
                    title: resolvedTitle,
                    artist: resolvedArtist,
                    lines: lines,
                    providerName: "LRCLIB (Estimated Timing)",
                    isTimeSynced: false
                )
            }
        }

        return nil
    }

    // MARK: - Musixmatch API (Optional API Key)

    private struct MusixmatchSubtitleResponse: Decodable {
        struct Message: Decodable {
            struct Body: Decodable {
                struct Subtitle: Decodable {
                    let subtitle_body: String?
                }
                let subtitle: Subtitle?
            }
            let body: Body?
        }
        let message: Message?
    }

    private struct MusixmatchLyricsResponse: Decodable {
        struct Message: Decodable {
            struct Body: Decodable {
                struct Lyrics: Decodable {
                    let lyrics_body: String?
                }
                let lyrics: Lyrics?
            }
            let body: Body?
        }
        let message: Message?
    }

    private func fetchFromMusixmatch(
        title: String,
        artist: String,
        duration: TimeInterval?,
        apiKey: String
    ) async throws -> LyricsFetchResult? {
        // First try synced LRC subtitle endpoint (requires Musixmatch paid plan).
        if let syncedURL = musixmatchURL(
            endpoint: "matcher.subtitle.get",
            title: title,
            artist: artist,
            apiKey: apiKey,
            extra: [URLQueryItem(name: "subtitle_format", value: "lrc")]
        ) {
            var syncedRequest = URLRequest(url: syncedURL)
            syncedRequest.timeoutInterval = 10
            let (data, response) = try await performRequest(syncedRequest)
            if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
               let decoded = try? JSONDecoder().decode(MusixmatchSubtitleResponse.self, from: data),
               let lrcBody = decoded.message?.body?.subtitle?.subtitle_body {
                let lines = LRCParser.parseLines(lrcBody)
                if !lines.isEmpty {
                    return LyricsFetchResult(
                        title: title,
                        artist: artist,
                        lines: lines,
                        providerName: "Musixmatch (Synced)",
                        isTimeSynced: true
                    )
                }
            }
        }

        // Fall back to plain lyrics endpoint on Musixmatch free tier.
        if let plainURL = musixmatchURL(
            endpoint: "matcher.lyrics.get",
            title: title,
            artist: artist,
            apiKey: apiKey,
            extra: []
        ) {
            var plainRequest = URLRequest(url: plainURL)
            plainRequest.timeoutInterval = 10
            let (data, response) = try await performRequest(plainRequest)
            if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
               let decoded = try? JSONDecoder().decode(MusixmatchLyricsResponse.self, from: data),
               let rawBody = decoded.message?.body?.lyrics?.lyrics_body {
                // Strip Musixmatch free-tier disclaimer footer if present.
                let cleaned = rawBody
                    .components(separatedBy: "*******")[0]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let lines = Self.distributePlainLyrics(cleaned, duration: duration ?? 180)
                if !lines.isEmpty {
                    return LyricsFetchResult(
                        title: title,
                        artist: artist,
                        lines: lines,
                        providerName: "Musixmatch (Plain)",
                        isTimeSynced: false
                    )
                }
            }
        }

        return nil
    }

    private func musixmatchURL(
        endpoint: String,
        title: String,
        artist: String,
        apiKey: String,
        extra: [URLQueryItem]
    ) -> URL? {
        var components = URLComponents(string: "https://api.musixmatch.com/ws/1.1/\(endpoint)")
        var items = [
            URLQueryItem(name: "q_track", value: title),
            URLQueryItem(name: "q_artist", value: artist),
            URLQueryItem(name: "apikey", value: apiKey)
        ]
        items.append(contentsOf: extra)
        components?.queryItems = items
        return components?.url
    }

    private static let maxResponseBytes = 2_000_000

    private func performRequest(_ request: URLRequest) async throws -> (Data, URLResponse) {
        do {
            let (data, response) = try await session.data(for: request)
            guard data.count <= Self.maxResponseBytes else {
                throw LyricsLookupError.networkError("Response exceeded maximum allowed size.")
            }
            return (data, response)
        } catch let error as LyricsLookupError {
            throw error
        } catch {
            // Strip any query parameters (such as a Musixmatch apikey) before surfacing network errors.
            let sanitized = Self.redactQueryStrings(in: error.localizedDescription)
            throw LyricsLookupError.networkError(sanitized)
        }
    }

    internal static func redactQueryStrings(in message: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: #"(https?://[^\s?]+)\?[^\s\"']+"#) else {
            return message
        }
        let range = NSRange(message.startIndex..<message.endIndex, in: message)
        return regex.stringByReplacingMatches(in: message, range: range, withTemplate: "$1?[redacted]")
    }

    // MARK: - On-Disk Cache

    private struct CachedLyricsPayload: Codable {
        let title: String
        let artist: String
        let lines: [LyricLine]
        let providerName: String
        let isTimeSynced: Bool
    }

    public static func makeCacheKey(
        title: String,
        artist: String,
        duration: TimeInterval? = nil,
        preference: LyricsProviderPreference = .lrclibOnly
    ) -> String {
        let durationBucket = duration.map { Int(($0 / 10.0).rounded()) } ?? 0
        let raw = "\(preference.rawValue)|\(durationBucket)|\(title.lowercased())|\(artist.lowercased())"
        let digest = SHA256.hash(data: Data(raw.utf8))
        let hashSuffix = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        let slug = "\(title.lowercased())_\(artist.lowercased())".unicodeScalars
            .map { allowed.contains($0) ? Character($0) : "_" }
            .reduce(into: "") { $0.append($1) }
            .prefix(48)
        return "\(slug)_\(hashSuffix)"
    }

    private func cacheFileURL(forKey key: String) -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let folder = caches.appendingPathComponent("CarKaraokeLyricsCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("\(key).json")
    }

    private func loadCachedResult(forKey key: String) -> LyricsFetchResult? {
        let url = cacheFileURL(forKey: key)
        guard let data = try? Data(contentsOf: url),
              let payload = try? JSONDecoder().decode(CachedLyricsPayload.self, from: data) else {
            return nil
        }
        return LyricsFetchResult(
            title: payload.title,
            artist: payload.artist,
            lines: payload.lines,
            providerName: "\(payload.providerName) • Cached",
            isTimeSynced: payload.isTimeSynced
        )
    }

    private func saveCachedResult(_ result: LyricsFetchResult, forKey key: String) {
        let payload = CachedLyricsPayload(
            title: result.title,
            artist: result.artist,
            lines: result.lines,
            providerName: result.providerName,
            isTimeSynced: result.isTimeSynced
        )
        let url = cacheFileURL(forKey: key)
        if let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: url, options: .atomic)
        }
    }

    public func clearCache() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let folder = caches.appendingPathComponent("CarKaraokeLyricsCache", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
    }
}
