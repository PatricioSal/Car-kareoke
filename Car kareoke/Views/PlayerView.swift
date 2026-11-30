//
//  PlayerView.swift
//  Car kareoke
//
//  High-contrast live karaoke stage synced to Apple Music or Spotify,
//  with one-tap Resync and quick buffer readout.
//

import SwiftUI

struct PlayerView: View {
    @EnvironmentObject private var model: KaraokeAppModel

    private var displayedTime: TimeInterval {
        min(model.syncEngine.currentTime, model.currentDuration)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                KaraokeTheme.backgroundView

                if let song = model.currentSong {
                    activeStageView(song: song)
                } else {
                    emptyHeroView
                }
            }
            .navigationTitle("CarKaraoke")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                if model.activeSource != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            Task { await model.resyncNow() }
                        } label: {
                            if model.isResyncing {
                                ProgressView()
                            } else {
                                Label("Resync", systemImage: "arrow.triangle.2.circlepath")
                            }
                        }
                        .disabled(model.isResyncing)
                    }
                }
            }
        }
    }

    // MARK: - Active Lyrics Stage

    private func activeStageView(song: Song) -> some View {
        VStack(spacing: 18) {
            statusPills

            VStack(spacing: 4) {
                Text(song.title)
                    .font(.title2.bold())
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)

                Text(song.artist)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
            }

            lyricStageCard(song: song)

            progressBarSection

            quickActionBar

            if !model.lyricsSourceNote.isEmpty {
                Text(model.lyricsSourceNote)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private var statusPills: some View {
        HStack(spacing: 8) {
            if let source = model.activeSource {
                Label(source.displayName, systemImage: source.systemImage)
                    .font(.caption.bold())
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        Capsule()
                            .fill(source == .spotify
                                  ? KaraokeTheme.spotifyGreen.opacity(0.22)
                                  : KaraokeTheme.appleMusicPink.opacity(0.22))
                    )
                    .foregroundStyle(source == .spotify ? KaraokeTheme.spotifyGreen : KaraokeTheme.appleMusicPink)
            }

            Label(
                model.liveActivityManager.isActive ? "CarPlay Live" : "Standby",
                systemImage: model.liveActivityManager.isActive ? "waveform" : "pause.fill"
            )
            .font(.caption.bold())
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                Capsule()
                    .fill(model.liveActivityManager.isActive
                          ? KaraokeTheme.sunsetGold.opacity(0.2)
                          : Color.white.opacity(0.1))
            )
            .foregroundStyle(model.liveActivityManager.isActive ? KaraokeTheme.sunsetGold : .white.opacity(0.65))

            if model.settings.syncOffsetMs != 0 {
                let sign = model.settings.syncOffsetMs > 0 ? "+" : ""
                Text("\(sign)\(model.settings.syncOffsetMs) ms")
                    .font(.caption.monospacedDigit().bold())
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(KaraokeTheme.sunsetMagenta.opacity(0.22)))
                    .foregroundStyle(.white)
            }
        }
    }

    private func lyricStageCard(song: Song) -> some View {
        let scale = model.settings.fontScale
        let lineCount = model.settings.lineCount
        let currentDisplay: String
        if model.isFetchingLyrics {
            currentDisplay = "Fetching synced lyrics…"
        } else if model.syncEngine.currentLine.isEmpty {
            currentDisplay = model.syncEngine.nextLine.isEmpty
                ? (song.lyrics.isEmpty ? "No synced lyrics found for this track" : song.title)
                : "♪  Get ready…"
        } else {
            currentDisplay = model.syncEngine.currentLine
        }

        return VStack(alignment: .leading, spacing: 16) {
            if lineCount >= 3 {
                Text(model.syncEngine.previousLine.isEmpty ? " " : model.syncEngine.previousLine)
                    .font(.system(size: 16 * scale, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.42))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 12) {
                if model.isFetchingLyrics {
                    ProgressView()
                        .tint(KaraokeTheme.sunsetGold)
                }
                Text(currentDisplay)
                    .font(.system(size: 30 * scale, weight: .heavy, design: .rounded))
                    .foregroundStyle(.white)
                    .shadow(color: KaraokeTheme.sunsetMagenta.opacity(0.35), radius: 10, x: 0, y: 2)
                    .lineLimit(2)
                    .minimumScaleFactor(0.68)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if lineCount >= 2 {
                Text(model.syncEngine.nextLine.isEmpty ? " " : model.syncEngine.nextLine)
                    .font(.system(size: 19 * scale, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.68))
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, minHeight: 240, alignment: .center)
        .background(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(KaraokeTheme.stageBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 26, style: .continuous)
                        .strokeBorder(KaraokeTheme.accentGradient.opacity(0.55), lineWidth: 1.5)
                )
                .shadow(color: KaraokeTheme.sunsetPurple.opacity(0.28), radius: 24, x: 0, y: 12)
        )
        .animation(.easeInOut(duration: 0.2), value: model.syncEngine.currentLineIndex)
    }

    private var progressBarSection: some View {
        let fraction = max(0, min(1, displayedTime / model.currentDuration))
        return VStack(spacing: 6) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.14))
                    Capsule()
                        .fill(KaraokeTheme.accentGradient)
                        .frame(width: max(8, geo.size.width * fraction))
                }
            }
            .frame(height: 6)

            HStack {
                Text(formatTime(displayedTime))
                Spacer()
                Text(formatTime(model.currentDuration))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.white.opacity(0.6))
        }
    }

    private var quickActionBar: some View {
        HStack(spacing: 12) {
            Button {
                Task { await model.resyncNow() }
            } label: {
                Label(model.isResyncing ? "Syncing…" : "Resync Now", systemImage: "arrow.triangle.2.circlepath")
                    .font(.subheadline.bold())
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(KaraokeTheme.accentGradient, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .foregroundStyle(.white)
            }
            .disabled(model.isResyncing)

            Button {
                model.selectedTab = .settings
            } label: {
                Label("Buffer", systemImage: "timer")
                    .font(.subheadline.bold())
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .foregroundStyle(.white)
            }

            Button(role: .destructive) {
                model.stopFollowing()
            } label: {
                Image(systemName: "stop.fill")
                    .font(.subheadline.bold())
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(Color.red.opacity(0.2), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .foregroundStyle(.red)
            }
            .accessibilityLabel("Stop following playback")
        }
    }

    // MARK: - Branded Empty / Waiting Hero

    private var emptyHeroView: some View {
        VStack(spacing: 22) {
            Spacer(minLength: 12)

            Image("BrandLogo")
                .resizable()
                .scaledToFit()
                .frame(width: 132, height: 132)
                .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 30, style: .continuous)
                        .strokeBorder(KaraokeTheme.accentGradient, lineWidth: 2)
                )
                .shadow(color: KaraokeTheme.sunsetMagenta.opacity(0.45), radius: 24, x: 0, y: 10)

            VStack(spacing: 8) {
                Text(model.activeSource == nil ? "Ready to Sing" : "Waiting for \(model.activeSource!.displayName)")
                    .font(.title.bold())
                    .foregroundStyle(.white)

                Text(
                    model.activeSource == nil
                        ? "Connect Apple Music or Spotify and start playing any song to see live synced lyrics on your CarPlay Dashboard."
                        : "Play any song in \(model.activeSource!.displayName) and CarKaraoke will automatically pull and sync its lyrics."
                )
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.72))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
            }

            if model.activeSource == nil {
                VStack(spacing: 12) {
                    Button {
                        Task { await model.connectAndFollowAppleMusic() }
                    } label: {
                        Label("Connect Apple Music", systemImage: "applelogo")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(KaraokeTheme.appleMusicPink, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .foregroundStyle(.white)
                    }

                    Button {
                        if model.spotifyClient.isConnected {
                            model.followSpotify()
                        } else {
                            model.selectedTab = .connect
                        }
                    } label: {
                        Label(
                            model.spotifyClient.isConnected ? "Follow Spotify" : "Connect Spotify",
                            systemImage: "dot.radiowaves.left.and.right"
                        )
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(KaraokeTheme.spotifyGreen, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .foregroundStyle(.black)
                    }
                }
                .padding(.horizontal, 28)
            } else {
                Button {
                    Task { await model.resyncNow() }
                } label: {
                    Label("Check Now", systemImage: "arrow.triangle.2.circlepath")
                        .font(.headline)
                        .padding(.horizontal, 28)
                        .padding(.vertical, 12)
                        .background(KaraokeTheme.accentGradient, in: Capsule())
                        .foregroundStyle(.white)
                }
            }

            Spacer()

            HStack(spacing: 8) {
                Image(systemName: "car.fill")
                    .foregroundStyle(KaraokeTheme.sunsetGold)
                Text("CarPlay widgets & Live Activities are display-only for passengers.")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.6))
            }
            .padding(.bottom, 8)
        }
        .padding()
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        let clamped = max(0, Int(seconds.rounded(.down)))
        return String(format: "%d:%02d", clamped / 60, clamped % 60)
    }
}
