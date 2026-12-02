//
//  PlayerView.swift
//  Car kareoke
//
//  High-contrast automotive lyric stage synced to Apple Music or Spotify,
//  with one-tap Resync, manual pause/resume, and monospaced telemetry.
//

import SwiftUI

struct PlayerView: View {
    @EnvironmentObject private var model: KaraokeAppModel
    @ObservedObject var syncEngine: LyricSyncEngine

    private var displayedTime: TimeInterval {
        min(syncEngine.currentTime, model.currentDuration)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                KaraokeTheme.backgroundView

                if let song = model.currentSong {
                    activeStageView(song: song)
                } else {
                    emptyStageView
                }
            }
            .navigationTitle("CarKaraoke")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                if model.activeSource != nil {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            model.toggleDimMode()
                        } label: {
                            Image(systemName: "moon.fill")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(KaraokeTheme.textSecondary)
                        }
                        .accessibilityLabel("Dim screen for driving")
                    }

                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            Task { await model.resyncNow() }
                        } label: {
                            if model.isResyncing {
                                ProgressView()
                                    .tint(KaraokeTheme.textSecondary)
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(KaraokeTheme.textPrimary)
                            }
                        }
                        .accessibilityLabel("Resync lyrics")
                        .disabled(model.isResyncing)
                    }
                }
            }
        }
    }

    // MARK: - Active Lyrics Stage

    private func activeStageView(song: Song) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            telemetryLine

            if let warning = model.syncHealthWarning {
                syncAdvisoryBanner(warning)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(song.title)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(KaraokeTheme.textPrimary)
                    .lineLimit(2)

                Text(song.artist)
                    .font(.subheadline)
                    .foregroundStyle(KaraokeTheme.textSecondary)
                    .lineLimit(1)
            }

            lyricStageCard(song: song)

            progressSection

            quickActionBar

            Spacer(minLength: 0)

            if !model.lyricsSourceNote.isEmpty {
                Text(model.lyricsSourceNote)
                    .font(.caption)
                    .foregroundStyle(KaraokeTheme.textMuted)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
    }

    /// Quiet signature telemetry strip: amber status dot + monospaced source, live state, and buffer.
    private var telemetryLine: some View {
        let isLive = model.liveActivityManager.isActive && !model.isManuallyPaused
        return HStack(spacing: 8) {
            InstrumentStatusDot(isActive: isLive)

            Text(telemetrySummary)
                .font(.caption.monospaced())
                .foregroundStyle(KaraokeTheme.textSecondary)
                .lineLimit(1)

            Spacer(minLength: 0)
        }
    }

    private var telemetrySummary: String {
        var parts: [String] = []
        if let source = model.activeSource {
            parts.append(source.displayName)
        }
        if model.isManuallyPaused {
            parts.append("Paused")
        } else if model.liveActivityManager.isActive {
            parts.append("CarPlay live")
        } else {
            parts.append("Standby")
        }
        if model.settings.syncOffsetMs != 0 {
            let sign = model.settings.syncOffsetMs > 0 ? "+" : ""
            parts.append("\(sign)\(model.settings.syncOffsetMs) ms")
        }
        return parts.joined(separator: " · ")
    }

    private func syncAdvisoryBanner(_ message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .font(.caption.weight(.semibold))
                .foregroundStyle(KaraokeTheme.amber)
                .accessibilityHidden(true)

            Text(message)
                .font(.caption)
                .foregroundStyle(KaraokeTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 4)

            if model.shouldSuggestVerseChunks {
                Button("Use Chunks") {
                    var updated = model.settings
                    updated.pacingMode = .verseChunks
                    model.updateSettings(updated)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(KaraokeTheme.amber)
                .accessibilityLabel("Switch CarPlay pacing to Verse Chunks")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            KaraokeTheme.surface,
            in: RoundedRectangle(cornerRadius: KaraokeTheme.innerRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: KaraokeTheme.innerRadius, style: .continuous)
                .strokeBorder(KaraokeTheme.amber.opacity(0.35), lineWidth: 1)
        )
    }

    private func lyricStageCard(song: Song) -> some View {
        let scale = model.settings.fontScale
        let lineCount = model.settings.lineCount
        let currentDisplay: String
        if model.isFetchingLyrics {
            currentDisplay = "Loading synced lyrics…"
        } else if syncEngine.currentLine.isEmpty {
            currentDisplay = syncEngine.nextLine.isEmpty
                ? (song.lyrics.isEmpty ? "No synced lyrics for this track" : song.title)
                : "Intro…"
        } else {
            currentDisplay = syncEngine.currentLine
        }

        return VStack(alignment: .leading, spacing: 16) {
            if lineCount >= 3 {
                Text(syncEngine.previousLine.isEmpty ? " " : syncEngine.previousLine)
                    .font(.system(size: 15 * scale, weight: .regular))
                    .foregroundStyle(KaraokeTheme.textMuted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 12) {
                if model.isFetchingLyrics {
                    ProgressView()
                        .tint(KaraokeTheme.amber)
                }
                Text(currentDisplay)
                    .font(.system(size: 28 * scale, weight: .semibold))
                    .foregroundStyle(KaraokeTheme.textPrimary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if lineCount >= 2 {
                Text(syncEngine.nextLine.isEmpty ? " " : syncEngine.nextLine)
                    .font(.system(size: 18 * scale, weight: .medium))
                    .foregroundStyle(KaraokeTheme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, minHeight: 240, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: KaraokeTheme.stageRadius, style: .continuous)
                .fill(KaraokeTheme.stage)
                .overlay(
                    RoundedRectangle(cornerRadius: KaraokeTheme.stageRadius, style: .continuous)
                        .strokeBorder(KaraokeTheme.hairline, lineWidth: 1)
                )
        )
        .animation(.easeOut(duration: 0.18), value: syncEngine.currentLineIndex)
    }

    private var progressSection: some View {
        let fraction = max(0, min(1, displayedTime / model.currentDuration))
        return VStack(spacing: 8) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(KaraokeTheme.raised)
                    Capsule()
                        .fill(model.isManuallyPaused ? KaraokeTheme.textMuted : KaraokeTheme.amber)
                        .frame(width: max(4, geo.size.width * fraction))
                }
            }
            .frame(height: 4)

            HStack {
                Text(formatTime(displayedTime))
                Spacer()
                Text(formatTime(model.currentDuration))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(KaraokeTheme.textMuted)
        }
    }

    private var quickActionBar: some View {
        HStack(spacing: 8) {
            Button {
                model.toggleManualPause()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: model.isManuallyPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: 13, weight: .medium))
                    Text(model.isManuallyPaused ? "Resume" : "Pause")
                        .font(.subheadline.weight(.medium))
                }
                .padding(.horizontal, 16)
                .frame(height: 44)
                .background(
                    KaraokeTheme.raised,
                    in: RoundedRectangle(cornerRadius: KaraokeTheme.controlRadius, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: KaraokeTheme.controlRadius, style: .continuous)
                        .strokeBorder(
                            model.isManuallyPaused ? KaraokeTheme.amber.opacity(0.45) : KaraokeTheme.hairline,
                            lineWidth: 1
                        )
                )
                .foregroundStyle(model.isManuallyPaused ? KaraokeTheme.amber : KaraokeTheme.textPrimary)
            }

            Button {
                Task { await model.resyncNow() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 13, weight: .semibold))
                    Text(model.isResyncing ? "Syncing…" : "Resync")
                        .font(.subheadline.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(
                    KaraokeTheme.primaryActionFill,
                    in: RoundedRectangle(cornerRadius: KaraokeTheme.controlRadius, style: .continuous)
                )
                .foregroundStyle(KaraokeTheme.primaryActionText)
            }
            .disabled(model.isResyncing)

            Button {
                model.selectedTab = .settings
            } label: {
                Image(systemName: "timer")
                    .font(.system(size: 15, weight: .medium))
                    .frame(width: 44, height: 44)
                    .background(
                        KaraokeTheme.raised,
                        in: RoundedRectangle(cornerRadius: KaraokeTheme.controlRadius, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: KaraokeTheme.controlRadius, style: .continuous)
                            .strokeBorder(KaraokeTheme.hairline, lineWidth: 1)
                    )
                    .foregroundStyle(KaraokeTheme.textSecondary)
            }
            .accessibilityLabel("Adjust sync buffer")

            Button(role: .destructive) {
                model.stopFollowing()
            } label: {
                Image(systemName: "stop.fill")
                    .font(.system(size: 14, weight: .medium))
                    .frame(width: 44, height: 44)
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
            .accessibilityLabel("Stop following playback")
        }
    }

    // MARK: - Idle / Waiting State

    private var emptyStageView: some View {
        VStack(alignment: .leading, spacing: 24) {
            Spacer(minLength: 24)

            HStack(spacing: 16) {
                Image("BrandLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 72, height: 72)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(KaraokeTheme.hairlineStrong, lineWidth: 1)
                    )

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        InstrumentStatusDot(isActive: model.activeSource != nil)
                        Text(model.activeSource == nil ? "Idle" : "Listening · \(model.activeSource!.displayName)")
                            .font(.caption.monospaced())
                            .foregroundStyle(KaraokeTheme.textSecondary)
                    }

                    Text(model.activeSource == nil ? "CarPlay lyrics for passengers" : "Waiting for playback")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(KaraokeTheme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Text(
                model.activeSource == nil
                    ? "Connect Apple Music or Spotify to sync time-coded lyrics onto your CarPlay dashboard"
                    : "Start any track in \(model.activeSource!.displayName) and lyrics will sync automatically"
            )
            .font(.subheadline)
            .foregroundStyle(KaraokeTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)

            if model.activeSource == nil {
                VStack(spacing: 12) {
                    Button {
                        Task { await model.connectAndFollowAppleMusic() }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "applelogo")
                                .font(.system(size: 15, weight: .semibold))
                            Text("Connect Apple Music")
                                .font(.subheadline.weight(.semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background(
                            KaraokeTheme.primaryActionFill,
                            in: RoundedRectangle(cornerRadius: KaraokeTheme.controlRadius, style: .continuous)
                        )
                        .foregroundStyle(KaraokeTheme.primaryActionText)
                    }

                    Button {
                        if model.spotifyClient.isConnected {
                            model.followSpotify()
                        } else {
                            model.selectedTab = .connect
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "dot.radiowaves.left.and.right")
                                .font(.system(size: 15, weight: .medium))
                            Text(model.spotifyClient.isConnected ? "Follow Spotify" : "Connect Spotify")
                                .font(.subheadline.weight(.medium))
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background(
                            KaraokeTheme.surface,
                            in: RoundedRectangle(cornerRadius: KaraokeTheme.controlRadius, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: KaraokeTheme.controlRadius, style: .continuous)
                                .strokeBorder(KaraokeTheme.hairlineStrong, lineWidth: 1)
                        )
                        .foregroundStyle(KaraokeTheme.textPrimary)
                    }
                }
            } else {
                Button {
                    Task { await model.resyncNow() }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 14, weight: .semibold))
                        Text(model.isResyncing ? "Checking…" : "Check now")
                            .font(.subheadline.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .background(
                        KaraokeTheme.primaryActionFill,
                        in: RoundedRectangle(cornerRadius: KaraokeTheme.controlRadius, style: .continuous)
                    )
                    .foregroundStyle(KaraokeTheme.primaryActionText)
                }
                .disabled(model.isResyncing)
            }

            Spacer()

            HStack(spacing: 8) {
                Image(systemName: "car")
                    .font(.system(size: 13))
                    .foregroundStyle(KaraokeTheme.textMuted)
                Text("CarPlay Live Activities are read-only for passengers")
                    .font(.caption)
                    .foregroundStyle(KaraokeTheme.textMuted)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 20)
    }

    private func formatTime(_ seconds: TimeInterval) -> String {
        let clamped = max(0, Int(seconds.rounded(.down)))
        return String(format: "%d:%02d", clamped / 60, clamped % 60)
    }
}
