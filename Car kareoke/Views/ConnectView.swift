//
//  ConnectView.swift
//  Car kareoke
//
//  Connection hub for Apple Music, Spotify (OAuth PKCE / bearer token),
//  and synced lyrics providers (LRCLIB free default + optional Musixmatch key).
//

import SwiftUI

struct ConnectView: View {
    @EnvironmentObject private var model: KaraokeAppModel
    @ObservedObject var spotifyClient: SpotifyClient

    @State private var manualTokenInput = ""
    @State private var showManualTokenSection = false

    var body: some View {
        NavigationStack {
            ZStack {
                KaraokeTheme.backgroundView

                ScrollView {
                    VStack(spacing: 16) {
                        statusHeaderCard
                        appleMusicCard
                        spotifyCard
                        lyricsProviderCard
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)
                }
            }
            .navigationTitle("Connect")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .onDisappear {
                model.spotifyClient.saveClientID()
                model.saveMusixmatchAPIKey()
            }
        }
    }

    // MARK: - Active Source Summary

    private var statusHeaderCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image("BrandLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 48, height: 48)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(KaraokeTheme.hairlineStrong, lineWidth: 1)
                    )

                VStack(alignment: .leading, spacing: 4) {
                    Text("Playback source")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(KaraokeTheme.textPrimary)

                    HStack(spacing: 6) {
                        InstrumentStatusDot(isActive: model.activeSource != nil)
                        Text(
                            model.activeSource.map { "Following \($0.displayName)" }
                                ?? "No active source"
                        )
                        .font(.caption.monospaced())
                        .foregroundStyle(KaraokeTheme.textSecondary)
                    }
                }

                Spacer(minLength: 8)

                if model.activeSource != nil {
                    Button("Stop") {
                        model.stopFollowing()
                    }
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .background(
                        KaraokeTheme.raised,
                        in: RoundedRectangle(cornerRadius: KaraokeTheme.innerRadius, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: KaraokeTheme.innerRadius, style: .continuous)
                            .strokeBorder(KaraokeTheme.hairline, lineWidth: 1)
                    )
                    .foregroundStyle(KaraokeTheme.negative)
                }
            }

            Divider()
                .overlay(KaraokeTheme.hairline)

            VStack(alignment: .leading, spacing: 8) {
                Text("Priority on launch")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(KaraokeTheme.textSecondary)

                Picker("Priority on launch", selection: $model.sourcePriority) {
                    ForEach(SourcePriorityPreference.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                .pickerStyle(.segmented)
            }
        }
        .padding(16)
        .background(cardBackground)
    }

    // MARK: - Apple Music Card

    private var appleMusicCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                HStack(spacing: 8) {
                    Image(systemName: "applelogo")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(KaraokeTheme.textSecondary)
                        .frame(width: 20)
                    Text("Apple Music")
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(KaraokeTheme.textPrimary)
                }
                Spacer()
                quietStatusLabel(
                    text: model.appleMusicMonitor.authorizationLabel,
                    isPositive: model.appleMusicMonitor.isAuthorized
                )
            }

            Text("Reads the active song and exact timestamp directly from the Music app with no API key")
                .font(.caption)
                .foregroundStyle(KaraokeTheme.textSecondary)

            if let track = model.appleMusicMonitor.latestTrack {
                HStack(spacing: 8) {
                    InstrumentStatusDot(isActive: track.isPlaying)
                    Text("\(track.title) — \(track.artist)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(KaraokeTheme.textPrimary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    KaraokeTheme.stage,
                    in: RoundedRectangle(cornerRadius: KaraokeTheme.innerRadius, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: KaraokeTheme.innerRadius, style: .continuous)
                        .strokeBorder(KaraokeTheme.hairline, lineWidth: 1)
                )
            }

            let isFollowingApple = model.activeSource == .appleMusic && model.appleMusicMonitor.isMonitoring
            Button {
                Task { await model.connectAndFollowAppleMusic() }
            } label: {
                Text(
                    isFollowingApple
                        ? "Following Apple Music"
                        : (model.appleMusicMonitor.isAuthorized ? "Follow Apple Music" : "Connect Apple Music")
                )
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(
                    isFollowingApple ? KaraokeTheme.raised : KaraokeTheme.primaryActionFill,
                    in: RoundedRectangle(cornerRadius: KaraokeTheme.controlRadius, style: .continuous)
                )
                .foregroundStyle(isFollowingApple ? KaraokeTheme.textMuted : KaraokeTheme.primaryActionText)
            }
            .disabled(isFollowingApple)
        }
        .padding(20)
        .background(cardBackground)
    }

    // MARK: - Spotify Card

    private var spotifyCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                HStack(spacing: 8) {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(KaraokeTheme.textSecondary)
                        .frame(width: 20)
                    Text("Spotify")
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(KaraokeTheme.textPrimary)
                }
                Spacer()
                quietStatusLabel(
                    text: model.spotifyClient.isConnected ? "Connected" : "Not connected",
                    isPositive: model.spotifyClient.isConnected
                )
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Spotify client ID")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(KaraokeTheme.textSecondary)

                TextField(
                    "Paste client ID from developer.spotify.com",
                    text: $spotifyClient.clientID
                )
                .autocorrectionDisabled()
                .font(.footnote.monospaced())
                .padding(.horizontal, 12)
                .frame(height: 40)
                .background(
                    KaraokeTheme.raised,
                    in: RoundedRectangle(cornerRadius: KaraokeTheme.controlRadius, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: KaraokeTheme.controlRadius, style: .continuous)
                        .strokeBorder(KaraokeTheme.hairline, lineWidth: 1)
                )
                .foregroundStyle(KaraokeTheme.textPrimary)
                .onSubmit {
                    model.spotifyClient.saveClientID()
                }
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
            }

            HStack {
                Text("Redirect URI")
                    .font(.caption)
                    .foregroundStyle(KaraokeTheme.textMuted)
                Spacer()
                Text(SpotifyClient.redirectURI)
                    .font(.caption.monospaced())
                    .foregroundStyle(KaraokeTheme.textSecondary)
                    .textSelection(.enabled)
            }

            if model.spotifyClient.isConnected {
                let isFollowingSpotify = model.activeSource == .spotify && model.spotifyClient.isMonitoring
                HStack(spacing: 8) {
                    Button {
                        model.followSpotify()
                    } label: {
                        Text(isFollowingSpotify ? "Following Spotify" : "Follow Spotify")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .background(
                                isFollowingSpotify ? KaraokeTheme.raised : KaraokeTheme.primaryActionFill,
                                in: RoundedRectangle(cornerRadius: KaraokeTheme.controlRadius, style: .continuous)
                            )
                            .foregroundStyle(isFollowingSpotify ? KaraokeTheme.textMuted : KaraokeTheme.primaryActionText)
                    }
                    .disabled(isFollowingSpotify)

                    Button(role: .destructive) {
                        if model.activeSource == .spotify {
                            model.stopFollowing()
                        }
                        model.spotifyClient.disconnect()
                    } label: {
                        Text("Disconnect")
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 16)
                            .frame(height: 44)
                            .background(
                                KaraokeTheme.raised,
                                in: RoundedRectangle(cornerRadius: KaraokeTheme.controlRadius, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: KaraokeTheme.controlRadius, style: .continuous)
                                    .strokeBorder(KaraokeTheme.hairline, lineWidth: 1)
                            )
                            .foregroundStyle(KaraokeTheme.negative)
                    }
                }
            } else {
                Button {
                    Task { await model.connectSpotifyWithOAuth() }
                } label: {
                    Text("Sign in with Spotify")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                        .background(
                            KaraokeTheme.primaryActionFill,
                            in: RoundedRectangle(cornerRadius: KaraokeTheme.controlRadius, style: .continuous)
                        )
                        .foregroundStyle(KaraokeTheme.primaryActionText)
                }
            }

            DisclosureGroup("Paste bearer token", isExpanded: $showManualTokenSection) {
                VStack(alignment: .leading, spacing: 8) {
                    SecureField("Spotify OAuth access token", text: $manualTokenInput)
                        .autocorrectionDisabled()
                        .font(.footnote.monospaced())
                        .padding(.horizontal, 12)
                        .frame(height: 40)
                        .background(
                            KaraokeTheme.raised,
                            in: RoundedRectangle(cornerRadius: KaraokeTheme.controlRadius, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: KaraokeTheme.controlRadius, style: .continuous)
                                .strokeBorder(KaraokeTheme.hairline, lineWidth: 1)
                        )
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif

                    Button("Save token") {
                        model.spotifyClient.saveManualAccessToken(manualTokenInput)
                        manualTokenInput = ""
                        showManualTokenSection = false
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(KaraokeTheme.amber)
                    .disabled(manualTokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(.top, 8)
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(KaraokeTheme.textSecondary)
            .tint(KaraokeTheme.textMuted)

            if !model.spotifyClient.statusMessage.isEmpty {
                Text(model.spotifyClient.statusMessage)
                    .font(.caption)
                    .foregroundStyle(KaraokeTheme.textMuted)
            }
        }
        .padding(20)
        .background(cardBackground)
    }

    // MARK: - Lyrics Provider Card

    private var lyricsProviderCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "text.quote")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(KaraokeTheme.textSecondary)
                    .frame(width: 20)
                Text("Lyrics provider")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(KaraokeTheme.textPrimary)
            }

            Picker("Lyrics source", selection: $model.lyricsProviderPreference) {
                ForEach(LyricsProviderPreference.allCases) { option in
                    Text(option.displayName).tag(option)
                }
            }
            .pickerStyle(.menu)
            .tint(KaraokeTheme.amber)

            if model.lyricsProviderPreference == .musixmatchThenLRCLIB {
                SecureField("Musixmatch API key (Keychain)", text: $model.musixmatchAPIKey)
                    .autocorrectionDisabled()
                    .font(.footnote.monospaced())
                    .padding(.horizontal, 12)
                    .frame(height: 40)
                    .background(
                        KaraokeTheme.raised,
                        in: RoundedRectangle(cornerRadius: KaraokeTheme.controlRadius, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: KaraokeTheme.controlRadius, style: .continuous)
                            .strokeBorder(KaraokeTheme.hairline, lineWidth: 1)
                    )
                    .onSubmit {
                        model.saveMusixmatchAPIKey()
                    }
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
            }

            Text("Fetches time-synced lyrics via LRCLIB (free, no key) or your Musixmatch key and caches tracks offline")
                .font(.caption)
                .foregroundStyle(KaraokeTheme.textSecondary)

            Button("Clear cached lyrics") {
                model.clearLyricsCache()
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(KaraokeTheme.textSecondary)
        }
        .padding(20)
        .background(cardBackground)
    }

    // MARK: - Helpers

    private var cardBackground: some View {
        RoundedRectangle(cornerRadius: KaraokeTheme.cardRadius, style: .continuous)
            .fill(KaraokeTheme.surface)
            .overlay(
                RoundedRectangle(cornerRadius: KaraokeTheme.cardRadius, style: .continuous)
                    .strokeBorder(KaraokeTheme.hairline, lineWidth: 1)
            )
    }

    private func quietStatusLabel(text: String, isPositive: Bool) -> some View {
        HStack(spacing: 6) {
            InstrumentStatusDot(isActive: isPositive, activeColor: KaraokeTheme.positive)
            Text(text)
                .font(.caption)
                .foregroundStyle(isPositive ? KaraokeTheme.textPrimary : KaraokeTheme.textMuted)
        }
    }
}
