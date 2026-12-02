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
    private static let amber = Color(red: 0.961, green: 0.620, blue: 0.043)          // #F59E0B
    private static let cockpitStage = Color(red: 0.051, green: 0.051, blue: 0.059)  // #0D0D0F
    private static let textPrimary = Color(red: 0.929, green: 0.929, blue: 0.929)
    private static let textSecondary = Color(red: 0.631, green: 0.631, blue: 0.651)
    private static let textMuted = Color(red: 0.522, green: 0.522, blue: 0.545)

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: KaraokeAttributes.self) { context in
            CarKaraokeLiveActivityBannerView(
                state: context.state,
                isStale: context.isStale
            )
            .activityBackgroundTint(Self.cockpitStage)
            .activitySystemActionForegroundColor(Self.textPrimary)

        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(context.state.isPlaying && !context.isStale ? Self.amber : Self.textMuted)
                            .frame(width: 6, height: 6)
                        Text(context.state.songTitle)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Self.textPrimary)
                            .lineLimit(1)
                    }
                }

                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.isStale ? "Paused" : (context.state.isPlaying ? "Live" : "Paused"))
                        .font(.caption2.monospaced())
                        .foregroundStyle(context.state.isPlaying && !context.isStale ? Self.amber : Self.textMuted)
                }

                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        if context.isStale {
                            Text("Sync paused")
                                .font(.system(size: 16 * context.state.fontScale, weight: .semibold))
                                .foregroundStyle(Self.textPrimary)
                                .lineLimit(1)
                            Text("Open CarKaraoke on iPhone to resume")
                                .font(.system(size: 13 * context.state.fontScale, weight: .medium))
                                .foregroundStyle(Self.textSecondary)
                                .lineLimit(1)
                        } else {
                            let showSecond = context.state.maxVisibleLines >= 2 && !context.state.nextLine.isEmpty
                            let equalVerseBlock = context.state.isVerseBlock && showSecond
                            Text(context.state.currentLine)
                                .font(.system(size: (equalVerseBlock ? 15 : 18) * context.state.fontScale, weight: .semibold))
                                .foregroundStyle(Self.textPrimary)
                                .lineLimit(showSecond ? 2 : 4)
                                .minimumScaleFactor(showSecond ? 0.60 : 0.55)

                            if showSecond {
                                Text(context.state.nextLine)
                                    .font(.system(size: (equalVerseBlock ? 15 : 13) * context.state.fontScale, weight: equalVerseBlock ? .semibold : .medium))
                                    .foregroundStyle(equalVerseBlock ? Self.textPrimary : Self.textSecondary)
                                    .lineLimit(2)
                                    .minimumScaleFactor(equalVerseBlock ? 0.60 : 0.65)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 2)
                }
            } compactLeading: {
                Image(systemName: "music.mic")
                    .foregroundStyle(Self.amber)
            } compactTrailing: {
                Image(systemName: context.state.isPlaying ? "waveform" : "pause.fill")
                    .foregroundStyle(Self.textPrimary)
            } minimal: {
                Image(systemName: "music.mic")
                    .foregroundStyle(Self.amber)
            }
            .keylineTint(Self.amber)
        }
        // Required so iOS 26 CarPlay Dashboard (and Apple Watch Smart Stack) can render this Live Activity cleanly.
        .supplementalActivityFamilies([.small])
    }
}

private struct CarKaraokeLiveActivityBannerView: View {
    @Environment(\.activityFamily) private var activityFamily

    let state: KaraokeAttributes.ContentState
    let isStale: Bool

    private static let amber = Color(red: 0.961, green: 0.620, blue: 0.043)          // #F59E0B
    private static let cockpitStage = Color(red: 0.051, green: 0.051, blue: 0.059)  // #0D0D0F
    private static let textPrimary = Color(red: 0.929, green: 0.929, blue: 0.929)
    private static let textSecondary = Color(red: 0.631, green: 0.631, blue: 0.651)
    private static let textMuted = Color(red: 0.522, green: 0.522, blue: 0.545)

    var body: some View {
        let scale = min(max(state.fontScale, 0.85), 1.45)
        let isCompactCarPlay = activityFamily == .small
        let lines = isCompactCarPlay ? min(state.maxVisibleLines, 2) : min(max(state.maxVisibleLines, 1), 3)
        let isActivelyPlaying = state.isPlaying && !isStale
        let hidePeekForLongLine = isCompactCarPlay && !state.isVerseBlock && state.currentLine.count > 68
        let showSecondLine = lines >= 2 && !state.nextLine.isEmpty && !hidePeekForLongLine
        let equalVerseBlock = state.isVerseBlock && showSecondLine
        let isMediumLongCompactLine = isCompactCarPlay && !state.isVerseBlock && state.currentLine.count > 52

        VStack(alignment: .leading, spacing: isCompactCarPlay ? (equalVerseBlock ? 3 : 4) : (equalVerseBlock ? 6 : 8)) {
            HStack(spacing: 6) {
                Circle()
                    .fill(isActivelyPlaying ? Self.amber : Self.textMuted.opacity(0.55))
                    .frame(width: 6, height: 6)

                Text(state.songTitle)
                    .font((isCompactCarPlay ? Font.caption2 : Font.caption).weight(.medium))
                    .foregroundStyle(Self.textSecondary)
                    .lineLimit(1)

                if !isCompactCarPlay, !state.artist.isEmpty {
                    Text("· \(state.artist)")
                        .font(.caption)
                        .foregroundStyle(Self.textMuted)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)
            }

            if isStale {
                Text("Sync paused")
                    .font(
                        .system(
                            size: (isCompactCarPlay ? 17 : 20) * scale,
                            weight: .semibold
                        )
                    )
                    .foregroundStyle(Self.textPrimary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)

                Text("Open CarKaraoke on iPhone to resume")
                    .font(
                        .system(
                            size: (isCompactCarPlay ? 12 : 14) * scale,
                            weight: .medium
                        )
                    )
                    .foregroundStyle(Self.textSecondary)
                    .lineLimit(2)
                    .minimumScaleFactor(0.75)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                if lines >= 3, !state.previousLine.isEmpty {
                    Text(state.previousLine)
                        .font(.system(size: 13 * scale, weight: .regular))
                        .foregroundStyle(Self.textMuted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }

                Text(state.currentLine)
                    .font(
                        .system(
                            size: (
                                equalVerseBlock
                                    ? (isCompactCarPlay ? 15.5 : 18.5)
                                    : (isCompactCarPlay ? 17.5 : 21)
                            ) * scale,
                            weight: .semibold
                        )
                    )
                    .foregroundStyle(Self.textPrimary)
                    .lineLimit(
                        showSecondLine
                            ? (isMediumLongCompactLine ? 3 : 2)
                            : 4
                    )
                    .minimumScaleFactor(showSecondLine ? 0.58 : 0.52)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if showSecondLine {
                    Text(state.nextLine)
                        .font(
                            .system(
                                size: (
                                    equalVerseBlock
                                        ? (isCompactCarPlay ? 15.5 : 18.5)
                                        : (isCompactCarPlay ? 12 : 14)
                                ) * scale,
                                weight: equalVerseBlock ? .semibold : .medium
                            )
                        )
                        .foregroundStyle(equalVerseBlock ? Self.textPrimary : Self.textSecondary)
                        .lineLimit(isMediumLongCompactLine ? 1 : 2)
                        .minimumScaleFactor(equalVerseBlock ? 0.58 : 0.62)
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
                        .tint(Self.amber)
                        .padding(.top, 2)
                    }
                }
            }
        }
        .padding(.horizontal, isCompactCarPlay ? 12 : 16)
        .padding(.vertical, isCompactCarPlay ? 12 : 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Self.cockpitStage)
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
