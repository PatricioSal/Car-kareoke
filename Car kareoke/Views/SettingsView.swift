//
//  SettingsView.swift
//  Car kareoke
//
//  Configures millisecond lyrics sync buffer, instant Resync, CarPlay typography,
//  visible line count (1/2/3), and Light/Dark CarPlay Dashboard preview.
//

import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: KaraokeAppModel

    var body: some View {
        NavigationStack {
            Form {
                syncBufferSection
                typographySection
                previewSection
                statusSection
            }
            .scrollContentBackground(.hidden)
            .background(KaraokeTheme.backgroundView)
            .navigationTitle("Settings")
        }
    }

    // MARK: - Lyrics Sync Buffer (ms) & Resync

    private var syncBufferSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Sync Buffer")
                        .font(.headline)
                    Spacer()
                    Text(formattedOffset(model.settings.syncOffsetMs))
                        .font(.subheadline.monospacedDigit().bold())
                        .foregroundStyle(
                            model.settings.syncOffsetMs == 0
                                ? Color.secondary
                                : KaraokeTheme.sunsetGold
                        )
                }

                Slider(
                    value: Binding(
                        get: { Double(model.settings.syncOffsetMs) },
                        set: { newValue in
                            var updated = model.settings
                            updated.syncOffsetMs = Int(newValue.rounded())
                            model.updateSettings(updated)
                        }
                    ),
                    in: -3000...3000,
                    step: 50
                )
                .tint(KaraokeTheme.sunsetGold)

                HStack {
                    Text("-3000 ms (Later)")
                    Spacer()
                    Text("0 ms")
                    Spacer()
                    Text("+3000 ms (Earlier)")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    nudgeButton(deltaMs: -250, label: "-250 ms")
                    nudgeButton(deltaMs: -50, label: "-50 ms")

                    Button("Reset") {
                        var updated = model.settings
                        updated.syncOffsetMs = 0
                        model.updateSettings(updated)
                    }
                    .font(.caption.bold())
                    .buttonStyle(.bordered)
                    .disabled(model.settings.syncOffsetMs == 0)

                    nudgeButton(deltaMs: 50, label: "+50 ms")
                    nudgeButton(deltaMs: 250, label: "+250 ms")
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.vertical, 4)

            Button {
                Task { await model.resyncNow() }
            } label: {
                HStack {
                    Label(
                        model.isResyncing ? "Resyncing…" : "Resync Lyrics Now",
                        systemImage: "arrow.triangle.2.circlepath"
                    )
                    .font(.headline)
                    Spacer()
                    if model.isResyncing {
                        ProgressView()
                    } else if let syncedAt = model.lastResyncDate {
                        Text(syncedAt, style: .time)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(model.isResyncing)
        } header: {
            Text("Lyrics Sync Timing")
        } footer: {
            Text("If lyrics appear behind the audio, slide right (+ms) to advance them earlier. If they appear too early, slide left (-ms). Tap Resync Now to re-lock immediately with Apple Music or Spotify.")
        }
    }

    private func nudgeButton(deltaMs: Int, label: String) -> some View {
        Button(label) {
            var updated = model.settings
            updated.syncOffsetMs = min(max(updated.syncOffsetMs + deltaMs, -3000), 3000)
            model.updateSettings(updated)
        }
        .font(.caption2.bold())
        .buttonStyle(.bordered)
    }

    // MARK: - Typography & Density

    private var typographySection: some View {
        Section("Typography & Density") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Font Size")
                    Spacer()
                    Text("\(Int((model.settings.fontScale * 100).rounded()))%")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Slider(
                    value: Binding(
                        get: { model.settings.fontScale },
                        set: { newValue in
                            var updated = model.settings
                            updated.fontScale = newValue
                            model.updateSettings(updated)
                        }
                    ),
                    in: 0.85...1.45,
                    step: 0.05
                )
                .tint(KaraokeTheme.sunsetGold)
            }

            Picker(
                "Visible Lines",
                selection: Binding(
                    get: { model.settings.lineCount },
                    set: { newValue in
                        var updated = model.settings
                        updated.lineCount = newValue
                        model.updateSettings(updated)
                    }
                )
            ) {
                Text("1 Line").tag(1)
                Text("2 Lines").tag(2)
                Text("3 Lines").tag(3)
            }
            .pickerStyle(.segmented)

            Picker(
                "Preview Theme",
                selection: Binding(
                    get: { model.settings.previewAppearance },
                    set: { newValue in
                        var updated = model.settings
                        updated.previewAppearance = newValue
                        model.updateSettings(updated)
                    }
                )
            ) {
                ForEach(PreviewAppearance.allCases) { appearance in
                    Text(appearance.displayName).tag(appearance)
                }
            }
            .pickerStyle(.segmented)
        }
    }

    // MARK: - CarPlay Preview

    private var previewSection: some View {
        Section {
            carPlayPreviewCard
                .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
                .listRowBackground(Color.clear)
        } header: {
            Text("CarPlay Dashboard Preview (\(model.settings.previewAppearance.displayName))")
        } footer: {
            Text("Read-only, high-contrast typography capped at 1–3 lines for glanceable passenger reading.")
        }
    }

    private var carPlayPreviewCard: some View {
        let isDark = model.settings.previewAppearance == .dark
        let bgColor = isDark ? KaraokeTheme.stageBackground : Color.white
        let primaryText = isDark ? Color.white : Color.black
        let secondaryText = isDark ? Color.white.opacity(0.68) : Color.black.opacity(0.65)
        let tertiaryText = isDark ? Color.white.opacity(0.45) : Color.black.opacity(0.42)
        let scale = model.settings.fontScale
        let lineCount = model.settings.lineCount

        let title = model.currentSong?.title ?? "Now Playing"
        let prevLine = model.syncEngine.previousLine.isEmpty
            ? "Previous lyric line"
            : model.syncEngine.previousLine
        let currLine = model.syncEngine.currentLine.isEmpty
            ? "Current lyric appears large & crisp"
            : model.syncEngine.currentLine
        let nextLine = model.syncEngine.nextLine.isEmpty
            ? "Next line cues up right below"
            : model.syncEngine.nextLine

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "music.mic")
                    .font(.caption.bold())
                    .foregroundStyle(KaraokeTheme.sunsetGold)
                Text(title)
                    .font(.caption.bold())
                    .foregroundStyle(secondaryText)
                    .lineLimit(1)
                Spacer()
                Text("CARPLAY")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(tertiaryText)
            }

            if lineCount >= 3 {
                Text(prevLine)
                    .font(.system(size: 13 * scale, weight: .medium, design: .rounded))
                    .foregroundStyle(tertiaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }

            Text(currLine)
                .font(.system(size: 21 * scale, weight: .heavy, design: .rounded))
                .foregroundStyle(primaryText)
                .lineLimit(2)
                .minimumScaleFactor(0.72)

            if lineCount >= 2 {
                Text(nextLine)
                    .font(.system(size: 15 * scale, weight: .semibold, design: .rounded))
                    .foregroundStyle(secondaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(bgColor)
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(
                            isDark
                                ? AnyShapeStyle(KaraokeTheme.accentGradient.opacity(0.55))
                                : AnyShapeStyle(Color.black.opacity(0.15)),
                            lineWidth: 1.5
                        )
                )
        )
    }

    // MARK: - Diagnostics

    private var statusSection: some View {
        Section {
            Toggle("Keep Screen Awake (Passenger Mode)", isOn: $model.keepScreenAwake)
                .tint(KaraokeTheme.sunsetGold)

            LabeledContent("Playback Anchor") {
                if let start = model.effectivePlaybackStartDate {
                    Text(start, style: .time)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.green)
                } else {
                    Text("Not Playing")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            LabeledContent("App Group") {
                Text(AppGroupConfig.suiteName)
                    .font(.caption.monospaced())
                    .foregroundStyle(model.isAppGroupAvailable ? .green : .orange)
            }
            LabeledContent("Live Activities") {
                Text(model.liveActivityManager.areActivitiesEnabled ? "Enabled" : "Disabled")
                    .foregroundStyle(model.liveActivityManager.areActivitiesEnabled ? .green : .red)
            }
            LabeledContent("Activity Updates Sent") {
                Text("\(model.liveActivityManager.updateCount)")
                    .monospacedDigit()
            }
            LabeledContent("Widget Reloads (Session)") {
                Text("\(model.widgetReloadCount)")
                    .monospacedDigit()
            }
            Button("Reload CarPlay Widget") {
                model.reloadWidgetTimeline()
            }
        } header: {
            Text("CarPlay & Sync Diagnostics")
        } footer: {
            Text("Enable Keep Screen Awake if a passenger keeps CarKaraoke open on a mount so Spotify & CarPlay Live Activity update continuously without an APNs push server. CarPlay Widgets use one pre-scheduled timeline per song to stay within iOS's 40–70/day budget.")
        }
    }

    private func formattedOffset(_ ms: Int) -> String {
        if ms == 0 { return "0 ms (Exact)" }
        return ms > 0 ? "+\(ms) ms (Earlier)" : "\(ms) ms (Later)"
    }
}
