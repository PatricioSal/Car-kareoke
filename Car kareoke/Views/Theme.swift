//
//  Theme.swift
//  Car kareoke
//
//  Neon-sunset visual palette derived from the CarKaraoke app icon.
//

import SwiftUI

enum KaraokeTheme {
    static let midnightTop = Color(red: 0.05, green: 0.02, blue: 0.11)
    static let midnightBottom = Color(red: 0.11, green: 0.04, blue: 0.21)
    static let cardSurface = Color(red: 0.09, green: 0.05, blue: 0.16)
    static let stageBackground = Color(red: 0.04, green: 0.02, blue: 0.08)

    static let sunsetGold = Color(red: 1.00, green: 0.62, blue: 0.14)
    static let sunsetMagenta = Color(red: 0.90, green: 0.16, blue: 0.54)
    static let sunsetPurple = Color(red: 0.48, green: 0.17, blue: 0.75)

    static let spotifyGreen = Color(red: 0.11, green: 0.73, blue: 0.33)
    static let appleMusicPink = Color(red: 0.98, green: 0.18, blue: 0.33)

    static var accentGradient: LinearGradient {
        LinearGradient(
            colors: [sunsetGold, sunsetMagenta, sunsetPurple],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    static var backgroundView: some View {
        ZStack {
            LinearGradient(
                colors: [midnightTop, midnightBottom],
                startPoint: .top,
                endPoint: .bottom
            )
            RadialGradient(
                colors: [sunsetMagenta.opacity(0.22), sunsetPurple.opacity(0.08), .clear],
                center: .top,
                startRadius: 10,
                endRadius: 360
            )
        }
        .ignoresSafeArea()
    }
}
