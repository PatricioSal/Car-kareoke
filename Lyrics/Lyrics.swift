//
//  Lyrics.swift
//  LyricsExtension
//
//  CarPlay Widget Screen & Home Screen WidgetKit widget (systemSmall / systemMedium).
//  Pulls the full song once from the shared App Group and schedules a budget-friendly
//  full-song timeline anchored to `playbackStartDate`:
//   - Verse Chunks mode (default): ~15–22 cleanly spaced (~8–12s) 2–3-line blocks per song
//     so CarPlay's `chronod` scheduler advances reliably even while the phone is locked.
//   - Line-by-Line mode: spaced >= 2.5s between entries.
//   - Policy `.never` so WidgetKit's 40–70/day reload budget is never wasted.
//

import SwiftUI
import WidgetKit

// MARK: - Timeline Entry

struct CarKaraokeWidgetEntry: TimelineEntry {
    let date: Date
    let songTitle: String
    let artist: String
    let previousLine: String
    let currentLine: String
    let nextLine: String
    let isPlaying: Bool
    let playbackStartDate: Date?
    let trackDuration: TimeInterval
    let settings: KaraokeDisplaySettings
}

// MARK: - Timeline Provider

struct CarKaraokeTimelineProvider: TimelineProvider {
    private let store = SharedKaraokeStore.shared

    private static let lineByLineMinSpacing: TimeInterval = 2.0
    private static let maxScheduledEntries = 100

    func placeholder(in context: Context) -> CarKaraokeWidgetEntry {
        CarKaraokeWidgetEntry(
            date: Date(),
            songTitle: "Blinding Lights",
            artist: "The Weeknd",
            previousLine: "I said, ooh, I'm blinded by the lights",
            currentLine: "No, I can't sleep until I feel your touch",
            nextLine: "I said, ooh, I'm drowning in the night",
            isPlaying: true,
            playbackStartDate: nil,
            trackDuration: 0,
            settings: .default
        )
    }

    func getSnapshot(in context: Context, completion: @escaping (CarKaraokeWidgetEntry) -> Void) {
        if context.isPreview {
            completion(placeholder(in: context))
            return
        }
        let snapshot = store.loadPlaybackSnapshot()
        let settings = store.loadDisplaySettings()
        completion(makeEntry(from: snapshot, settings: settings, at: Date()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<CarKaraokeWidgetEntry>) -> Void) {
        let now = Date()
        let snapshot = store.loadPlaybackSnapshot()
        let settings = store.loadDisplaySettings()

        guard let song = snapshot.song else {
            let emptyEntry = CarKaraokeWidgetEntry(
                date: now,
                songTitle: "CarKaraoke",
                artist: "",
                previousLine: "",
                currentLine: "Play Apple Music or Spotify",
                nextLine: "Lyrics will sync automatically",
                isPlaying: false,
                playbackStartDate: nil,
                trackDuration: 0,
                settings: settings
            )
            completion(Timeline(entries: [emptyEntry], policy: .never))
            return
        }

        // Paused or no lyrics: emit a single frozen static entry so lyrics stop immediately.
        guard snapshot.isPlaying,
              !song.lyrics.isEmpty,
              let startDate = snapshot.resolvedPlaybackStartDate else {
            let staticEntry = makeEntry(from: snapshot, settings: settings, at: now)
            completion(Timeline(entries: [staticEntry], policy: .never))
            return
        }

        let currentPlaybackTime = max(0, now.timeIntervalSince(startDate))
        let entries: [CarKaraokeWidgetEntry]

        if settings.pacingMode == .verseChunks {
            entries = buildChunkedTimelineEntries(
                song: song,
                now: now,
                startDate: startDate,
                currentPlaybackTime: currentPlaybackTime,
                family: context.family,
                settings: settings
            )
        } else {
            entries = buildLineByLineTimelineEntries(
                song: song,
                now: now,
                startDate: startDate,
                currentPlaybackTime: currentPlaybackTime,
                settings: settings
            )
        }

        completion(Timeline(entries: entries, policy: .never))
    }

    // MARK: - Verse Chunks Timeline (Recommended: ~15–22 entries/song)

    private func buildChunkedTimelineEntries(
        song: Song,
        now: Date,
        startDate: Date,
        currentPlaybackTime: TimeInterval,
        family: WidgetFamily,
        settings: KaraokeDisplaySettings
    ) -> [CarKaraokeWidgetEntry] {
        let chunks = LyricChunker.buildChunks(
            from: song.lyrics,
            minSpacing: 8.0,
            maxLinesPerChunk: 2
        )

        var entries: [CarKaraokeWidgetEntry] = []
        entries.append(
            makeChunkEntry(
                song: song,
                chunks: chunks,
                playbackTime: currentPlaybackTime,
                entryDate: now,
                startDate: startDate,
                settings: settings
            )
        )

        var lastScheduledDate = now
        for chunk in chunks where chunk.startTime > currentPlaybackTime + 0.15 {
            guard entries.count < Self.maxScheduledEntries else { break }
            let entryDate = startDate.addingTimeInterval(chunk.startTime)
            guard entryDate >= lastScheduledDate.addingTimeInterval(3.0) else { continue }
            entries.append(
                makeChunkEntry(
                    song: song,
                    chunks: chunks,
                    playbackTime: chunk.startTime + 0.01,
                    entryDate: entryDate,
                    startDate: startDate,
                    settings: settings
                )
            )
            lastScheduledDate = entryDate
        }

        let endDate = startDate.addingTimeInterval(song.duration)
        if endDate > lastScheduledDate.addingTimeInterval(1.0) {
            entries.append(
                CarKaraokeWidgetEntry(
                    date: endDate,
                    songTitle: song.title,
                    artist: song.artist,
                    previousLine: chunks.last?.primaryLine ?? "",
                    currentLine: "Up next…",
                    nextLine: "",
                    isPlaying: false,
                    playbackStartDate: nil,
                    trackDuration: song.duration,
                    settings: settings
                )
            )
        }

        return entries
    }

    private func makeChunkEntry(
        song: Song,
        chunks: [LyricChunk],
        playbackTime: TimeInterval,
        entryDate: Date,
        startDate: Date,
        settings: KaraokeDisplaySettings
    ) -> CarKaraokeWidgetEntry {
        let lines = LyricChunker.displayLines(
            in: chunks,
            at: playbackTime,
            fallbackTitle: song.title
        )
        return CarKaraokeWidgetEntry(
            date: entryDate,
            songTitle: song.title,
            artist: song.artist,
            previousLine: lines.previous,
            currentLine: lines.current,
            nextLine: lines.next,
            isPlaying: true,
            playbackStartDate: startDate,
            trackDuration: song.duration,
            settings: settings
        )
    }

    // MARK: - Line-by-Line Timeline

    private func buildLineByLineTimelineEntries(
        song: Song,
        now: Date,
        startDate: Date,
        currentPlaybackTime: TimeInterval,
        settings: KaraokeDisplaySettings
    ) -> [CarKaraokeWidgetEntry] {
        let sortedLyrics = song.lyrics.sorted { $0.time < $1.time }
        var entries: [CarKaraokeWidgetEntry] = []

        entries.append(
            makeScheduledLineEntry(
                song: song,
                sortedLyrics: sortedLyrics,
                playbackTime: currentPlaybackTime,
                entryDate: now,
                startDate: startDate,
                settings: settings
            )
        )

        var lastScheduledDate = now
        for line in sortedLyrics where line.time > currentPlaybackTime + 0.15 {
            guard entries.count < Self.maxScheduledEntries else { break }
            let entryDate = startDate.addingTimeInterval(line.time)
            guard entryDate.timeIntervalSince(lastScheduledDate) >= Self.lineByLineMinSpacing else {
                continue
            }
            entries.append(
                makeScheduledLineEntry(
                    song: song,
                    sortedLyrics: sortedLyrics,
                    playbackTime: line.time + 0.01,
                    entryDate: entryDate,
                    startDate: startDate,
                    settings: settings
                )
            )
            lastScheduledDate = entryDate
        }

        let endDate = startDate.addingTimeInterval(song.duration)
        if endDate > lastScheduledDate.addingTimeInterval(1.0) {
            entries.append(
                CarKaraokeWidgetEntry(
                    date: endDate,
                    songTitle: song.title,
                    artist: song.artist,
                    previousLine: sortedLyrics.last?.text ?? "",
                    currentLine: "Up next…",
                    nextLine: "",
                    isPlaying: false,
                    playbackStartDate: nil,
                    trackDuration: song.duration,
                    settings: settings
                )
            )
        }

        return entries
    }

    // MARK: - Shared Helpers

    private func makeEntry(
        from snapshot: KaraokePlaybackSnapshot,
        settings: KaraokeDisplaySettings,
        at date: Date
    ) -> CarKaraokeWidgetEntry {
        guard let song = snapshot.song else {
            return CarKaraokeWidgetEntry(
                date: date,
                songTitle: "CarKaraoke",
                artist: "",
                previousLine: "",
                currentLine: "Play Apple Music or Spotify",
                nextLine: "",
                isPlaying: false,
                playbackStartDate: nil,
                trackDuration: 0,
                settings: settings
            )
        }

        let currentDisplay = snapshot.currentLine.isEmpty
            ? (snapshot.nextLine.isEmpty ? song.title : "♪  \(snapshot.nextLine)")
            : snapshot.currentLine

        return CarKaraokeWidgetEntry(
            date: date,
            songTitle: song.title,
            artist: song.artist,
            previousLine: snapshot.previousLine,
            currentLine: currentDisplay,
            nextLine: snapshot.currentLine.isEmpty ? "" : snapshot.nextLine,
            isPlaying: snapshot.isPlaying,
            playbackStartDate: snapshot.resolvedPlaybackStartDate,
            trackDuration: song.duration,
            settings: settings
        )
    }

    private func makeScheduledLineEntry(
        song: Song,
        sortedLyrics: [LyricLine],
        playbackTime: TimeInterval,
        entryDate: Date,
        startDate: Date,
        settings: KaraokeDisplaySettings
    ) -> CarKaraokeWidgetEntry {
        let resolved = LyricChunker.resolveLineWindow(in: sortedLyrics, at: playbackTime)
        let currentDisplay = resolved.current.isEmpty
            ? (resolved.next.isEmpty ? song.title : "♪  \(resolved.next)")
            : resolved.current

        return CarKaraokeWidgetEntry(
            date: entryDate,
            songTitle: song.title,
            artist: song.artist,
            previousLine: resolved.previous,
            currentLine: currentDisplay,
            nextLine: resolved.current.isEmpty ? "" : resolved.next,
            isPlaying: true,
            playbackStartDate: startDate,
            trackDuration: song.duration,
            settings: settings
        )
    }
}

// MARK: - Passive High-Contrast Widget View (No Interactive Controls)

struct CarKaraokeWidgetEntryView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme

    let entry: CarKaraokeWidgetEntry

    private static let amber = Color(red: 0.961, green: 0.620, blue: 0.043)          // #F59E0B
    private static let cockpitStage = Color(red: 0.051, green: 0.051, blue: 0.059)  // #0D0D0F

    private var primaryColor: Color {
        colorScheme == .dark
            ? Color(red: 0.929, green: 0.929, blue: 0.929)
            : Color(red: 0.07, green: 0.07, blue: 0.08)
    }

    private var secondaryColor: Color {
        colorScheme == .dark
            ? Color(red: 0.631, green: 0.631, blue: 0.651)
            : Color(red: 0.32, green: 0.32, blue: 0.35)
    }

    private var mutedColor: Color {
        colorScheme == .dark
            ? Color(red: 0.522, green: 0.522, blue: 0.545)
            : Color(red: 0.50, green: 0.50, blue: 0.54)
    }

    private var backgroundColor: Color {
        colorScheme == .dark ? Self.cockpitStage : .white
    }

    var body: some View {
        let scale = entry.settings.fontScale
        let lineCount = family == .systemSmall ? min(entry.settings.lineCount, 2) : entry.settings.lineCount
        let showSecondLine = lineCount >= 2 && !entry.nextLine.isEmpty

        VStack(alignment: .leading, spacing: family == .systemSmall ? 4 : 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(entry.isPlaying ? Self.amber : mutedColor.opacity(0.55))
                    .frame(width: 6, height: 6)
                Text(entry.songTitle)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(secondaryColor)
                    .lineLimit(1)
                if family != .systemSmall, !entry.artist.isEmpty {
                    Text("· \(entry.artist)")
                        .font(.caption)
                        .foregroundStyle(mutedColor)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }

            Spacer(minLength: 2)

            if lineCount >= 3, !entry.previousLine.isEmpty {
                Text(entry.previousLine)
                    .font(.system(size: 13 * scale, weight: .regular))
                    .foregroundStyle(mutedColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }

            Text(entry.currentLine)
                .font(
                    .system(
                        size: (family == .systemSmall ? 18 : 21) * scale,
                        weight: .semibold
                    )
                )
                .foregroundStyle(primaryColor)
                .lineLimit(showSecondLine ? 2 : 3)
                .minimumScaleFactor(0.65)
                .frame(maxWidth: .infinity, alignment: .leading)

            if showSecondLine {
                Text(entry.nextLine)
                    .font(
                        .system(
                            size: (family == .systemSmall ? 13 : 15) * scale,
                            weight: .medium
                        )
                    )
                    .foregroundStyle(secondaryColor)
                    .lineLimit(2)
                    .minimumScaleFactor(0.68)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Spacer(minLength: 2)

            // System-rendered live progress bar: advances smoothly via SpringBoard/CarPlay
            // directly from `playbackStartDate` without waking the app or spending budget.
            if entry.isPlaying,
               let start = entry.playbackStartDate,
               entry.trackDuration > 1.0 {
                let end = start.addingTimeInterval(entry.trackDuration)
                if end > start {
                    ProgressView(timerInterval: start...end, countsDown: false) {
                        EmptyView()
                    } currentValueLabel: {
                        EmptyView()
                    }
                    .tint(Self.amber)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .containerBackground(backgroundColor, for: .widget)
    }
}

// MARK: - Widget Configuration

struct CarKaraokeLyricsWidget: Widget {
    let kind: String = AppGroupConfig.widgetKind

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: CarKaraokeTimelineProvider()) { entry in
            CarKaraokeWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("CarKaraoke Lyrics")
        .description("Shows large, high-contrast synced lyrics for passengers on CarPlay Dashboard.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

#Preview(as: .systemMedium) {
    CarKaraokeLyricsWidget()
} timeline: {
    CarKaraokeWidgetEntry(
        date: .now,
        songTitle: "Blinding Lights",
        artist: "The Weeknd",
        previousLine: "I said, ooh, I'm blinded by the lights",
        currentLine: "No, I can't sleep until I feel your touch",
        nextLine: "I said, ooh, I'm drowning in the night",
        isPlaying: true,
        playbackStartDate: .now.addingTimeInterval(-42),
        trackDuration: 200,
        settings: .default
    )
}
