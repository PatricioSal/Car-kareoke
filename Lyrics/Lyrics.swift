//
//  Lyrics.swift
//  LyricsExtension
//
//  CarPlay Widget Screen & Home Screen WidgetKit widget (systemSmall / systemMedium).
//  Builds a full-song, budget-friendly timeline directly from `playbackStartDate`
//  (one timeline reload per song, policy `.never`, >= 2s spacing so chronod doesn't
//  drop rapid entries or exhaust the 40–70/day WidgetKit budget).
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

    /// Minimum spacing between consecutive pre-scheduled widget timeline entries
    /// so `chronod` does not penalize or coalesce sub-second lyric bursts.
    private static let minimumEntrySpacing: TimeInterval = 2.0
    private static let maxScheduledEntries = 120

    func placeholder(in context: Context) -> CarKaraokeWidgetEntry {
        CarKaraokeWidgetEntry(
            date: Date(),
            songTitle: "CarKaraoke",
            artist: "Apple Music • Spotify",
            previousLine: "Previous lyric line",
            currentLine: "Live synced lyrics for passengers",
            nextLine: "Next line appears right here",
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

        guard snapshot.isPlaying,
              !song.lyrics.isEmpty,
              let startDate = snapshot.resolvedPlaybackStartDate else {
            let staticEntry = makeEntry(from: snapshot, settings: settings, at: now)
            completion(Timeline(entries: [staticEntry], policy: .never))
            return
        }

        // Pre-sort once and anchor every entry to `startDate + line.time`.
        let sortedLyrics = song.lyrics.sorted { $0.time < $1.time }
        let currentPlaybackTime = max(0, now.timeIntervalSince(startDate))

        var entries: [CarKaraokeWidgetEntry] = []
        entries.append(
            makeScheduledEntry(
                song: song,
                sortedLyrics: sortedLyrics,
                playbackTime: currentPlaybackTime,
                entryDate: now,
                startDate: startDate,
                isPlaying: true,
                settings: settings
            )
        )

        var lastScheduledDate = now
        for line in sortedLyrics where line.time > currentPlaybackTime + 0.15 {
            guard entries.count < Self.maxScheduledEntries else { break }
            let entryDate = startDate.addingTimeInterval(line.time)
            guard entryDate.timeIntervalSince(lastScheduledDate) >= Self.minimumEntrySpacing else {
                continue
            }
            entries.append(
                makeScheduledEntry(
                    song: song,
                    sortedLyrics: sortedLyrics,
                    playbackTime: line.time + 0.01,
                    entryDate: entryDate,
                    startDate: startDate,
                    isPlaying: true,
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

        // Policy `.never`: the main app explicitly triggers a single clean reload when
        // the song changes, pauses/resumes, seeks, or sync buffer changes. This avoids
        // wasting WidgetKit's daily budget on redundant `.atEnd` reloads.
        completion(Timeline(entries: entries, policy: .never))
    }

    // MARK: - Helpers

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

    private func makeScheduledEntry(
        song: Song,
        sortedLyrics: [LyricLine],
        playbackTime: TimeInterval,
        entryDate: Date,
        startDate: Date,
        isPlaying: Bool,
        settings: KaraokeDisplaySettings
    ) -> CarKaraokeWidgetEntry {
        let resolved = resolveLines(in: sortedLyrics, at: playbackTime)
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
            isPlaying: isPlaying,
            playbackStartDate: startDate,
            trackDuration: song.duration,
            settings: settings
        )
    }

    private func resolveLines(
        in lyrics: [LyricLine],
        at time: TimeInterval
    ) -> (previous: String, current: String, next: String) {
        guard !lyrics.isEmpty else { return ("", "", "") }
        if time < lyrics[0].time {
            return ("", "", lyrics[0].text)
        }

        var low = 0
        var high = lyrics.count - 1
        var active = 0
        while low <= high {
            let mid = low + (high - low) / 2
            if lyrics[mid].time <= time {
                active = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }

        let prev = active > 0 ? lyrics[active - 1].text : ""
        let curr = lyrics[active].text
        let next = active + 1 < lyrics.count ? lyrics[active + 1].text : ""
        return (prev, curr, next)
    }
}

// MARK: - Passive High-Contrast Widget View (No Interactive Controls)

struct CarKaraokeWidgetEntryView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme

    let entry: CarKaraokeWidgetEntry

    private static let sunsetGold = Color(red: 1.00, green: 0.62, blue: 0.14)
    private static let midnightSurface = Color(red: 0.05, green: 0.02, blue: 0.10)

    private var primaryColor: Color {
        colorScheme == .dark ? .white : .black
    }

    private var secondaryColor: Color {
        colorScheme == .dark ? .white.opacity(0.68) : .black.opacity(0.66)
    }

    private var tertiaryColor: Color {
        colorScheme == .dark ? .white.opacity(0.45) : .black.opacity(0.45)
    }

    private var backgroundColor: Color {
        colorScheme == .dark ? Self.midnightSurface : .white
    }

    var body: some View {
        let scale = entry.settings.fontScale
        let lineCount = family == .systemSmall ? min(entry.settings.lineCount, 2) : entry.settings.lineCount

        VStack(alignment: .leading, spacing: family == .systemSmall ? 5 : 7) {
            HStack(spacing: 5) {
                Image(systemName: entry.isPlaying ? "music.mic" : "pause.fill")
                    .font(.caption2.bold())
                    .foregroundStyle(Self.sunsetGold)
                Text(entry.songTitle)
                    .font(.caption.bold())
                    .foregroundStyle(secondaryColor)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }

            Spacer(minLength: 2)

            if lineCount >= 3, !entry.previousLine.isEmpty {
                Text(entry.previousLine)
                    .font(.system(size: 13 * scale, weight: .medium, design: .rounded))
                    .foregroundStyle(tertiaryColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }

            Text(entry.currentLine)
                .font(
                    .system(
                        size: (family == .systemSmall ? 18 : 22) * scale,
                        weight: .heavy,
                        design: .rounded
                    )
                )
                .foregroundStyle(primaryColor)
                .lineLimit(2)
                .minimumScaleFactor(0.68)
                .frame(maxWidth: .infinity, alignment: .leading)

            if lineCount >= 2, !entry.nextLine.isEmpty {
                Text(entry.nextLine)
                    .font(
                        .system(
                            size: (family == .systemSmall ? 13 : 15) * scale,
                            weight: .semibold,
                            design: .rounded
                        )
                    )
                    .foregroundStyle(secondaryColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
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
                    .tint(Self.sunsetGold)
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
