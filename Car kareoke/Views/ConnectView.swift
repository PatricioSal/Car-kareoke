//
//  ConnectView.swift
//  Car kareoke
//
//  Focused connection hub for Apple Music, Spotify (OAuth PKCE / token),
//  and synced lyrics providers (LRCLIB free default + optional Musixmatch key).
//

import SwiftUI

struct ConnectView: View {
    @EnvironmentObject private var model: KaraokeAppModel

    @State private var manualTokenInput = ""
    @State private var showManualTokenSection = false

    var body: some View {
        NavigationStack {
            ZStack {
                KaraokeTheme.backgroundView

                ScrollView {
                    VStack(spacing: 18) {
                        headerCard
                        appleMusicCard
                        spotifyCard
                        lyricsProviderCard
                    }
                    .padding()
                }
            }
            .navigationTitle("Connect")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
        }
    }

    // MARK: - Branded Header

    private var headerCard: some View {
        HStack(spacing: 14) {
            Image("BrandLogo")
                .resizable()
                .scaledToFit()
                .frame(width: 56, height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(KaraokeTheme.accentGradient, lineWidth: 1.2)
                )

            VStack(alignment: .leading, spacing: 4) {
                Text("Streaming Sources")
                    .font(.headline)
                    .foregroundStyle(.white)

                if let active = model.activeSource {
                    Label("Following \(active.displayName)", systemImage: "checkmark.circle.fill")
                        .font(.caption.bold())
                        .foregroundStyle(KaraokeTheme.sunsetGold)
                } else {
                    Text("Pick Apple Music or Spotify below to sync lyrics live.")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.68))
                }
            }

            Spacer()

            if model.activeSource != nil {
                Button("Stop") {
                    model.stopFollowing()
                }
                .font(.caption.bold())
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.red.opacity(0.22), in: Capsule())
                .foregroundStyle(.red)
            }
        }
        .padding(16)
        .background(cardBackground)
    }

    // MARK: - Apple Music Card

    private var appleMusicCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Apple Music", systemImage: "applelogo")
                    .font(.title3.bold())
                    .foregroundStyle(.white)
                Spacer()
                statusBadge(
                    text: model.appleMusicMonitor.authorizationLabel,
                    isPositive: model.appleMusicMonitor.isAuthorized
                )
            }

            Text("Reads the active song and exact timestamp from the Music app—no API key required.")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.68))

            if let track = model.appleMusicMonitor.latestTrack {
                HStack(spacing: 6) {
                    Image(systemName: track.isPlaying ? "waveform" : "pause.fill")
                        .foregroundStyle(KaraokeTheme.appleMusicPink)
                    Text("\(track.title) — \(track.artist)")
                        .font(.caption.bold())
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
            }

            let isFollowingApple = model.activeSource == .appleMusic && model.appleMusicMonitor.isMonitoring
            Button {
                Task { await model.connectAndFollowAppleMusic() }
            } label: {
                Label(
                    isFollowingApple
                        ? "Following Apple Music"
                        : (model.appleMusicMonitor.isAuthorized ? "Follow Apple Music" : "Connect Apple Music"),
                    systemImage: isFollowingApple ? "checkmark.circle.fill" : "applelogo"
                )
                .font(.subheadline.bold())
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(
                    isFollowingApple ? Color.white.opacity(0.14) : KaraokeTheme.appleMusicPink,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
                .foregroundStyle(.white)
            }
            .disabled(isFollowingApple)
        }
        .padding(16)
        .background(cardBackground)
    }

    // MARK: - Spotify Card

    private var spotifyCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Spotify", systemImage: "dot.radiowaves.left.and.right")
                    .font(.title3.bold())
                    .foregroundStyle(.white)
                Spacer()
                statusBadge(
                    text: model.spotifyClient.isConnected ? "Connected" : "Not Connected",
                    isPositive: model.spotifyClient.isConnected
                )
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Spotify Client ID")
                    .font(.caption.bold())
                    .foregroundStyle(.white.opacity(0.7))

                TextField(
                    "Paste Client ID from developer.spotify.com",
                    text: Binding(
                        get: { model.spotifyClient.clientID },
                        set: { model.spotifyClient.clientID = $0 }
                    )
                )
                .autocorrectionDisabled()
                .font(.footnote.monospaced())
                .padding(10)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                .foregroundStyle(.white)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
            }

            HStack {
                Text("Redirect URI")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.6))
                Spacer()
                Text(SpotifyClient.redirectURI)
                    .font(.caption.monospaced())
                    .foregroundStyle(KaraokeTheme.sunsetGold)
                    .textSelection(.enabled)
            }

            if model.spotifyClient.isConnected {
                let isFollowingSpotify = model.activeSource == .spotify && model.spotifyClient.isMonitoring
                HStack(spacing: 10) {
                    Button {
                        model.followSpotify()
                    } label: {
                        Label(
                            isFollowingSpotify ? "Following Spotify" : "Follow Spotify",
                            systemImage: isFollowingSpotify ? "checkmark.circle.fill" : "play.fill"
                        )
                        .font(.subheadline.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(
                            isFollowingSpotify ? Color.white.opacity(0.14) : KaraokeTheme.spotifyGreen,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .foregroundStyle(isFollowingSpotify ? .white : .black)
                    }
                    .disabled(isFollowingSpotify)

                    Button(role: .destructive) {
                        if model.activeSource == .spotify {
                            model.stopFollowing()
                        }
                        model.spotifyClient.disconnect()
                    } label: {
                        Text("Disconnect")
                            .font(.subheadline.bold())
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .background(Color.red.opacity(0.18), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .foregroundStyle(.red)
                    }
                }
            } else {
                Button {
                    Task { await model.connectSpotifyWithOAuth() }
                } label: {
                    Label("Sign In with Spotify (OAuth PKCE)", systemImage: "person.badge.key.fill")
                        .font(.subheadline.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(KaraokeTheme.spotifyGreen, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .foregroundStyle(.black)
                }
            }

            DisclosureGroup("Quick Test: Paste Bearer Token", isExpanded: $showManualTokenSection) {
                VStack(spacing: 8) {
                    SecureField("Paste Spotify OAuth access token", text: $manualTokenInput)
                        .autocorrectionDisabled()
                        .font(.footnote.monospaced())
                        .padding(10)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif

                    Button("Save Token & Connect") {
                        model.spotifyClient.saveManualAccessToken(manualTokenInput)
                        manualTokenInput = ""
                        showManualTokenSection = false
                    }
                    .font(.caption.bold())
                    .disabled(manualTokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(.top, 8)
            }
            .font(.caption.bold())
            .foregroundStyle(.white.opacity(0.8))

            Text(model.spotifyClient.statusMessage)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.58))
        }
        .padding(16)
        .background(cardBackground)
    }

    // MARK: - Lyrics Provider Card

    private var lyricsProviderCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Lyrics API", systemImage: "text.quote")
                .font(.title3.bold())
                .foregroundStyle(.white)

            Picker("Lyrics Source", selection: $model.lyricsProviderPreference) {
                ForEach(LyricsProviderPreference.allCases) { option in
                    Text(option.displayName).tag(option)
                }
            }
            .pickerStyle(.menu)
            .tint(KaraokeTheme.sunsetGold)

            if model.lyricsProviderPreference == .musixmatchThenLRCLIB {
                SecureField("Musixmatch API Key (stored in Keychain)", text: $model.musixmatchAPIKey)
                    .autocorrectionDisabled()
                    .font(.footnote.monospaced())
                    .padding(10)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
            }

            Text("Automatically fetches synced lyrics via LRCLIB (free, no key needed) or your optional Musixmatch API key, and caches tracks offline.")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.62))

            Button("Clear Cached Lyrics") {
                model.clearLyricsCache()
            }
            .font(.caption.bold())
            .foregroundStyle(KaraokeTheme.sunsetGold)
        }
        .padding(16)
        .background(cardBackground)
    }

    // MARK: - Helpers

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: 20, style: .continuous)
            .fill(KaraokeTheme.cardSurface)
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.1), lineWidth: 1)
            )
    }

    private func statusBadge(text: String, isPositive: Bool) -> some View {
        Text(text)
            .font(.caption2.bold())
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(isPositive ? Color.green.opacity(0.2) : Color.white.opacity(0.1))
            )
            .foregroundStyle(isPositive ? .green : .white.opacity(0.7))
    }
}
