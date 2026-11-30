//
//  LyricsLiveActivity.swift
//  LyricsExtension
//
//  ActivityKit Live Activity for iOS 26 CarPlay Dashboard, Lock Screen, and Dynamic Island.
//  Opted into `.supplementalActivityFamilies([.small])` so it renders cleanly in the
//  compact CarPlay Dashboard Live Activity tile with high contrast and 1–3 lines max.
//

import ActivityKit
import SwiftUI
import WidgetKit

struct CarKaraokeLiveActivity: Widget {
    private static let sunsetGold = Color(red: 1.00, green: 0.62, blue: 0.14)
    private static let midnightSurface = Color(red: 0.05, green: 0.02, blue: 0.10)

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: KaraokeAttributes.self) { context in
            CarKaraokeLiveActivityBannerView(state: context.state)
                .activityBackgroundTint(Self.midnightSurface)
                .activitySystemActionForegroundColor(Color.white)

        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label(context.state.songTitle, systemImage: "music.mic")
                        .font(.caption.bold())
                        .foregroundStyle(Self.sunsetGold)
                        .lineLimit(1)
                }

                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.state.isPlaying ? "SING" : "PAUSED")
                        .font(.caption2.bold())
                        .foregroundStyle(context.state.isPlaying ? Self.sunsetGold : .secondary)
                }

                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(context.state.currentLine)
                            .font(.system(size: 18 * context.state.fontScale, weight: .heavy, design: .rounded))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .minimumScaleFactor(0.75)

                        if context.state.maxVisibleLines >= 2, !context.state.nextLine.isEmpty {
                            Text(context.state.nextLine)
                                .font(.system(size: 13 * context.state.fontScale, weight: .semibold, design: .rounded))
                                .foregroundStyle(.white.opacity(0.68))
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 2)
                }
            } compactLeading: {
                Image(systemName: "music.mic")
                    .foregroundStyle(Self.sunsetGold)
            } compactTrailing: {
                Image(systemName: context.state.isPlaying ? "waveform" : "pause.fill")
                    .foregroundStyle(.white)
            } minimal: {
                Image(systemName: "music.mic")
                    .foregroundStyle(Self.sunsetGold)
            }
            .keylineTint(Self.sunsetGold)
        }
        // Required so iOS 26 CarPlay Dashboard (and Apple Watch Smart Stack) can render this Live Activity cleanly.
        .supplementalActivityFamilies([.small])
    }
}

private struct CarKaraokeLiveActivityBannerView: View {
    @Environment(\.activityFamily) private var activityFamily

    let state: KaraokeAttributes.ContentState

    private static let sunsetGold = Color(red: 1.00, green: 0.62, blue: 0.14)
    private static let midnightSurface = Color(red: 0.05, green: 0.02, blue: 0.10)

    var body: some View {
        let scale = min(max(state.fontScale, 0.85), 1.45)
        let isCompactCarPlay = activityFamily == .small
        let lines = isCompactCarPlay ? min(state.maxVisibleLines, 2) : min(max(state.maxVisibleLines, 1), 3)

        VStack(alignment: .leading, spacing: isCompactCarPlay ? 4 : 6) {
            HStack(spacing: 5) {
                Image(systemName: state.isPlaying ? "music.mic" : "pause.fill")
                    .font((isCompactCarPlay ? Font.caption2 : Font.caption).bold())
                    .foregroundStyle(Self.sunsetGold)

                Text(state.songTitle)
                    .font((isCompactCarPlay ? Font.caption2 : Font.caption).bold())
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(1)

                if !isCompactCarPlay, !state.artist.isEmpty {
                    Text("• \(state.artist)")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }

                Spacer(minLength: 0)
            }

            if lines >= 3, !state.previousLine.isEmpty {
                Text(state.previousLine)
                    .font(.system(size: 13 * scale, weight: .medium, design: .rounded))
                    .foregroundStyle(.white.opacity(0.45))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }

            Text(state.currentLine)
                .font(
                    .system(
                        size: (isCompactCarPlay ? 18 : 22) * scale,
                        weight: .heavy,
                        design: .rounded
                    )
                )
                .foregroundStyle(.white)
                .lineLimit(2)
                .minimumScaleFactor(0.70)
                .frame(maxWidth: .infinity, alignment: .leading)

            if lines >= 2, !state.nextLine.isEmpty {
                Text(state.nextLine)
                    .font(
                        .system(
                            size: (isCompactCarPlay ? 12 : 15) * scale,
                            weight: .semibold,
                            design: .rounded
                        )
                    )
                    .foregroundStyle(.white.opacity(0.68))
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if state.isPlaying,
               let start = state.playbackStartDate,
               state.trackDuration > 1.0 {
                let end = start.addingTimeInterval(state.trackDuration)
                if end > start {
                    ProgressView(timerInterval: start...end, countsDown: false) {
                        EmptyView()
                    } currentValueLabel: {
                        EmptyView()
                    }
                    .tint(Self.sunsetGold)
                    .padding(.top, 2)
                }
            }
        }
        .padding(.horizontal, isCompactCarPlay ? 12 : 16)
        .padding(.vertical, isCompactCarPlay ? 10 : 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Self.midnightSurface)
    }
}

extension KaraokeAttributes {
    fileprivate static var preview: KaraokeAttributes {
        KaraokeAttributes(songID: "preview-track")
    }
}

extension KaraokeAttributes.ContentState {
    fileprivate static var sampleLine: KaraokeAttributes.ContentState {
        KaraokeAttributes.ContentState(
            previousLine: "I said, ooh, I'm blinded by the lights",
            currentLine: "No, I can't sleep until I feel your touch",
            nextLine: "I said, ooh, I'm drowning in the night",
            songTitle: "Blinding Lights",
            artist: "The Weeknd",
            isPlaying: true,
            fontScale: 1.0,
            maxVisibleLines: 2
        )
    }
}

#Preview("CarPlay Live Activity", as: .content, using: KaraokeAttributes.preview) {
    CarKaraokeLiveActivity()
} contentStates: {
    KaraokeAttributes.ContentState.sampleLine
}
