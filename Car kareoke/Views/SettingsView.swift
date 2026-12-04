//
//  SettingsView.swift
//  Car kareoke
//
//  Configures millisecond lyrics sync buffer, CarPlay pacing, typography,
//  visible line count (1/2/3), and Light/Dark CarPlay Dashboard preview.
//

import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var model: KaraokeAppModel
    let syncEngine: LyricSyncEngine

    @State private var syncOffsetDraft: Double = 0
    @State private var fontScaleDraft: Double = 1.0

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
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .onAppear {
                syncOffsetDraft = Double(model.settings.syncOffsetMs)
                fontScaleDraft = model.settings.fontScale
            }
            .onChange(of: model.settings.syncOffsetMs) { _, newValue in
                let target = Double(newValue)
                if syncOffsetDraft != target {
                    syncOffsetDraft = target
                }
            }
            .onChange(of: model.settings.fontScale) { _, newValue in
                if abs(fontScaleDraft - newValue) > 0.001 {
                    fontScaleDraft = newValue
                }
            }
            .onChange(of: syncOffsetDraft) { _, newValue in
                let rounded = Int(newValue.rounded())
                guard rounded != model.settings.syncOffsetMs else { return }
                var updated = model.settings
                updated.syncOffsetMs = rounded
                model.updateSettings(updated, immediate: false)
            }
            .onChange(of: fontScaleDraft) { _, newValue in
                guard abs(newValue - model.settings.fontScale) > 0.001 else { return }
                var updated = model.settings
                updated.fontScale = newValue
                model.updateSettings(updated, immediate: false)
            }
            .onChange(of: model.settings.pacingMode) { oldValue, _ in
                var previous = model.settings
                previous.pacingMode = oldValue
                model.applySettingsSideEffects(from: previous, to: model.settings, immediate: true)
            }
            .onChange(of: model.settings.spotifyPollMode) { oldValue, _ in
                var previous = model.settings
                previous.spotifyPollMode = oldValue
                model.applySettingsSideEffects(from: previous, to: model.settings, immediate: true)
            }
            .onChange(of: model.settings.lineCount) { oldValue, _ in
                var previous = model.settings
                previous.lineCount = oldValue
                model.applySettingsSideEffects(from: previous, to: model.settings, immediate: true)
            }
            .onChange(of: model.settings.previewAppearance) { oldValue, _ in
                var previous = model.settings
                previous.previewAppearance = oldValue
                model.applySettingsSideEffects(from: previous, to: model.settings, immediate: true)
            }
        }
    }

    // MARK: - Lyrics Sync Buffer (ms) & Resync

    private var syncBufferSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Sync buffer")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(KaraokeTheme.textPrimary)
                    Spacer()
                    Text(formattedOffset(model.settings.syncOffsetMs))
                        .font(.subheadline.monospacedDigit().weight(.medium))
                        .foregroundStyle(
                            model.settings.syncOffsetMs == 0
                                ? KaraokeTheme.textSecondary
                                : KaraokeTheme.amber
                        )
                }

                Slider(
                    value: $syncOffsetDraft,
                    in: -3000...3000,
                    step: 50
                )
                .tint(KaraokeTheme.amber)

                HStack {
                    Text("-3000 ms (later)")
                    Spacer()
                    Text("0 ms")
                    Spacer()
                    Text("+3000 ms (earlier)")
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(KaraokeTheme.textMuted)

                HStack(spacing: 8) {
                    nudgeButton(deltaMs: -250, label: "-250")
                    nudgeButton(deltaMs: -50, label: "-50")

                    Button("Reset") {
                        var updated = model.settings
                        updated.syncOffsetMs = 0
                        model.updateSettings(updated)
                    }
                    .font(.caption.weight(.medium))
                    .frame(maxWidth: .infinity)
                    .frame(height: 32)
                    .background(
                        KaraokeTheme.raised,
                        in: RoundedRectangle(cornerRadius: KaraokeTheme.innerRadius, style: .continuous)
                    )
                    .foregroundStyle(model.settings.syncOffsetMs == 0 ? KaraokeTheme.textMuted : KaraokeTheme.textPrimary)
                    .disabled(model.settings.syncOffsetMs == 0)

                    nudgeButton(deltaMs: 50, label: "+50")
                    nudgeButton(deltaMs: 250, label: "+250")
                }
            }
            .padding(.vertical, 4)
            .listRowBackground(KaraokeTheme.surface)

            Picker("CarPlay pacing", selection: $model.settings.pacingMode) {
                ForEach(LyricPacingMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .listRowBackground(KaraokeTheme.surface)

            Picker("Spotify sync", selection: $model.settings.spotifyPollMode) {
                ForEach(SpotifyPollMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .listRowBackground(KaraokeTheme.surface)

            Picker("Priority source", selection: $model.sourcePriority) {
                ForEach(SourcePriorityPreference.allCases) { option in
                    Text(option.displayName).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .listRowBackground(KaraokeTheme.surface)

            Toggle("Keep screen awake", isOn: $model.keepScreenAwake)
                .tint(KaraokeTheme.amber)
                .listRowBackground(KaraokeTheme.surface)

            Toggle("Auto-dim screen (15s)", isOn: $model.autoDimEnabled)
                .tint(KaraokeTheme.amber)
                .listRowBackground(KaraokeTheme.surface)

            Button {
                Task { await model.resyncNow() }
            } label: {
                HStack {
                    Label(
                        model.isResyncing ? "Resyncing…" : "Resync lyrics now",
                        systemImage: "arrow.triangle.2.circlepath"
                    )
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(KaraokeTheme.textPrimary)
                    Spacer()
                    if model.isResyncing {
                        ProgressView()
                            .tint(KaraokeTheme.amber)
                    } else if let syncedAt = model.lastResyncDate {
                        Text(syncedAt, style: .time)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(KaraokeTheme.textMuted)
                    }
                }
            }
            .disabled(model.isResyncing)
            .listRowBackground(KaraokeTheme.surface)
        } header: {
            Text("Sync timing")
        } footer: {
            Text("Line by Line updates every line cleanly; Verse Chunks highlights paired lines equally (~50% fewer updates) while keeping long verses untruncated. Auto-dim blacks out the phone and lowers brightness after 15s while CarPlay stays live.")
        }
    }

    private func nudgeButton(deltaMs: Int, label: String) -> some View {
        Button(label) {
            var updated = model.settings
            updated.syncOffsetMs = min(max(updated.syncOffsetMs + deltaMs, -3000), 3000)
            model.updateSettings(updated)
        }
        .font(.caption.monospacedDigit().weight(.medium))
        .frame(maxWidth: .infinity)
        .frame(height: 32)
        .background(
            KaraokeTheme.raised,
            in: RoundedRectangle(cornerRadius: KaraokeTheme.innerRadius, style: .continuous)
        )
        .foregroundStyle(KaraokeTheme.textSecondary)
    }

    // MARK: - Typography & Density

    private var typographySection: some View {
        Section("Display") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Font size")
                        .foregroundStyle(KaraokeTheme.textPrimary)
                    Spacer()
                    Text("\(Int((model.settings.fontScale * 100).rounded()))%")
                        .foregroundStyle(KaraokeTheme.textSecondary)
                        .monospacedDigit()
                }
                Slider(
                    value: $fontScaleDraft,
                    in: 0.85...1.45,
                    step: 0.05
                )
                .tint(KaraokeTheme.amber)
            }
            .listRowBackground(KaraokeTheme.surface)

            Picker("Visible lines", selection: $model.settings.lineCount) {
                Text("1 line").tag(1)
                Text("2 lines").tag(2)
                Text("3 lines").tag(3)
            }
            .pickerStyle(.segmented)
            .listRowBackground(KaraokeTheme.surface)

            Picker("Preview theme", selection: $model.settings.previewAppearance) {
                ForEach(PreviewAppearance.allCases) { appearance in
                    Text(appearance.displayName).tag(appearance)
                }
            }
            .pickerStyle(.segmented)
            .listRowBackground(KaraokeTheme.surface)
        }
    }

    // MARK: - CarPlay Dashboard Preview Moment

    private var previewSection: some View {
        Section {
            CarPlayPreviewCard(
                syncEngine: syncEngine,
                song: model.currentSong,
                chunks: model.currentVerseChunks,
                settings: model.settings
            )
            .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
            .listRowBackground(Color.clear)
        } header: {
            Text("CarPlay preview · \(model.settings.previewAppearance.displayName)")
        } footer: {
            Text("Read-only, high-contrast typography capped at 1–3 lines for glanceable passenger reading.")
        }
    }

    // MARK: - Diagnostics

    private var statusSection: some View {
        Section {
            LabeledContent("Playback anchor") {
                if let start = model.effectivePlaybackStartDate {
                    Text(start, style: .time)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(KaraokeTheme.positive)
                } else {
                    Text("Idle")
                        .font(.caption)
                        .foregroundStyle(KaraokeTheme.textMuted)
                }
            }
            .listRowBackground(KaraokeTheme.surface)

            LabeledContent("App Group") {
                Text(AppGroupConfig.suiteName)
                    .font(.caption.monospaced())
                    .foregroundStyle(model.isAppGroupAvailable ? KaraokeTheme.positive : KaraokeTheme.amber)
            }
            .listRowBackground(KaraokeTheme.surface)

            LabeledContent("Live Activities") {
                Text(model.liveActivityManager.areActivitiesEnabled ? "Enabled" : "Disabled")
                    .font(.caption)
                    .foregroundStyle(model.liveActivityManager.areActivitiesEnabled ? KaraokeTheme.positive : KaraokeTheme.negative)
            }
            .listRowBackground(KaraokeTheme.surface)

            LabeledContent("Frequent updates") {
                Text(model.liveActivityManager.areFrequentUpdatesEnabled ? "Enabled" : "Off in iOS Settings")
                    .font(.caption)
                    .foregroundStyle(model.liveActivityManager.areFrequentUpdatesEnabled ? KaraokeTheme.positive : KaraokeTheme.amber)
            }
            .listRowBackground(KaraokeTheme.surface)

            LabeledContent("Activity updates") {
                Text("\(model.liveActivityManager.updateCount) · \(model.liveActivityManager.updatesInLastHour)/hr")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(KaraokeTheme.textSecondary)
            }
            .listRowBackground(KaraokeTheme.surface)

            LabeledContent("Live Activity IPC") {
                Text("\(model.liveActivityManager.lastUpdateLatencyMs) ms · \(model.liveActivityManager.droppedUpdateCount) skipped")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(
                        model.liveActivityManager.lastUpdateLatencyMs >= 500
                            ? KaraokeTheme.amber
                            : KaraokeTheme.textSecondary
                    )
            }
            .listRowBackground(KaraokeTheme.surface)
        } header: {
            Text("Diagnostics")
        } footer: {
            Text("Apple does not expose exact remaining system budgets; counts above are local estimates. If the phone locks, CarPlay Live Activity switches to a paused state until CarKaraoke reopens.")
        }
    }

    private func formattedOffset(_ ms: Int) -> String {
        if ms == 0 { return "0 ms" }
        return ms > 0 ? "+\(ms) ms (earlier)" : "\(ms) ms (later)"
    }
}

/// Observes `syncEngine` in isolation so live lyric ticks only redraw the preview card, not the whole Form.
private struct CarPlayPreviewCard: View {
    @ObservedObject var syncEngine: LyricSyncEngine
    let song: Song?
    let chunks: [LyricChunk]
    let settings: KaraokeDisplaySettings

    var body: some View {
        let isDark = settings.previewAppearance == .dark
        let bgColor = isDark ? KaraokeTheme.stage : Color.white
        let primaryText = isDark ? KaraokeTheme.textPrimary : Color(red: 0.07, green: 0.07, blue: 0.08)
        let secondaryText = isDark ? KaraokeTheme.textSecondary : Color(red: 0.32, green: 0.32, blue: 0.35)
        let mutedText = isDark ? KaraokeTheme.textMuted : Color(red: 0.50, green: 0.50, blue: 0.54)
        let borderColor = isDark ? KaraokeTheme.hairlineStrong : Color.black.opacity(0.12)
        let scale = settings.fontScale
        let lineCount = settings.lineCount
        let isVerseBlock = settings.pacingMode == .verseChunks

        let title = song?.title ?? "Blinding Lights"
        let artist = song?.artist ?? "The Weeknd"

        let prevLine: String
        let currLine: String
        let nextLine: String
        if isVerseBlock, !chunks.isEmpty {
            let lines = LyricChunker.displayLines(in: chunks, at: syncEngine.currentTime, fallbackTitle: title)
            prevLine = lines.previous
            currLine = lines.current
            nextLine = lines.next
        } else {
            prevLine = syncEngine.previousLine.isEmpty
                ? "I said, ooh, I'm blinded by the lights"
                : syncEngine.previousLine
            currLine = syncEngine.currentLine.isEmpty
                ? "No, I can't sleep until I feel your touch"
                : syncEngine.currentLine
            nextLine = syncEngine.nextLine.isEmpty
                ? "I said, ooh, I'm drowning in the night"
                : syncEngine.nextLine
        }

        let showSecondLine = lineCount >= 2 && !nextLine.isEmpty
        let equalVerseBlock = isVerseBlock && showSecondLine

        return VStack(alignment: .leading, spacing: equalVerseBlock ? 6 : 8) {
            HStack(spacing: 6) {
                InstrumentStatusDot(isActive: true)
                Text("\(title) · \(artist)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(secondaryText)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text("CarPlay")
                    .font(.caption2.monospaced())
                    .foregroundStyle(mutedText)
            }

            if lineCount >= 3, !prevLine.isEmpty {
                Text(prevLine)
                    .font(.system(size: 13 * scale, weight: .regular))
                    .foregroundStyle(mutedText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }

            Text(currLine)
                .font(.system(size: (equalVerseBlock ? 17.5 : 20) * scale, weight: .semibold))
                .foregroundStyle(primaryText)
                .lineLimit(showSecondLine ? 2 : 4)
                .minimumScaleFactor(showSecondLine ? 0.60 : 0.55)

            if showSecondLine {
                Text(nextLine)
                    .font(.system(size: (equalVerseBlock ? 17.5 : 14) * scale, weight: equalVerseBlock ? .semibold : .medium))
                    .foregroundStyle(equalVerseBlock ? primaryText : secondaryText)
                    .lineLimit(2)
                    .minimumScaleFactor(equalVerseBlock ? 0.60 : 0.68)
            }

            Capsule()
                .fill(isDark ? KaraokeTheme.raised : Color.black.opacity(0.08))
                .frame(height: 3)
                .overlay(alignment: .leading) {
                    GeometryReader { geo in
                        Capsule()
                            .fill(KaraokeTheme.amber)
                            .frame(width: geo.size.width * 0.42)
                    }
                }
                .padding(.top, 4)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: KaraokeTheme.cardRadius, style: .continuous)
                .fill(bgColor)
                .overlay(
                    RoundedRectangle(cornerRadius: KaraokeTheme.cardRadius, style: .continuous)
                        .strokeBorder(borderColor, lineWidth: 1)
                )
        )
    }
}
