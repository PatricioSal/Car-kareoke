//
//  Theme.swift
//  Car kareoke
//
//  Quiet, high-contrast automotive cockpit design tokens:
//  neutral dark graphite surfaces, three neutral text roles, subtle hairlines,
//  and a single restrained warm-amber instrument accent.
//

import SwiftUI

enum KaraokeTheme {
    // MARK: - Surface Ramp (Dark Graphite Cockpit)

    static let canvas = Color(red: 0.067, green: 0.067, blue: 0.075)       // #111113 page ground
    static let stage = Color(red: 0.051, green: 0.051, blue: 0.059)        // #0D0D0F matte instrument screen
    static let surface = Color(red: 0.094, green: 0.094, blue: 0.106)      // #18181B card surface
    static let raised = Color(red: 0.133, green: 0.133, blue: 0.149)       // #222226 controls & inputs

    // MARK: - Text Roles

    static let textPrimary = Color(red: 0.929, green: 0.929, blue: 0.929)  // #EDEDED
    static let textSecondary = Color(red: 0.631, green: 0.631, blue: 0.651)// #A1A1A6
    static let textMuted = Color(red: 0.522, green: 0.522, blue: 0.545)    // #85858B

    // MARK: - Borders & Hairlines

    static let hairline = textPrimary.opacity(0.08)
    static let hairlineStrong = textPrimary.opacity(0.14)

    // MARK: - Single Instrument Accent & Toned Semantics

    static let amber = Color(red: 0.961, green: 0.620, blue: 0.043)        // #F59E0B
    static let positive = Color(red: 0.298, green: 0.765, blue: 0.541)     // #4CC38A
    static let negative = Color(red: 0.898, green: 0.282, blue: 0.302)     // #E5484D

    // MARK: - Primary Action Pair

    static let primaryActionFill = Color(red: 0.957, green: 0.957, blue: 0.961) // #F4F4F5
    static let primaryActionText = canvas

    // MARK: - Radius & Spacing Scale (4pt grid, nested radii)

    static let stageRadius: CGFloat = 20
    static let cardRadius: CGFloat = 16
    static let controlRadius: CGFloat = 10
    static let innerRadius: CGFloat = 8

    static var backgroundView: some View {
        canvas.ignoresSafeArea()
    }
}

/// Quiet instrument telemetry dot used across Sing, Connect, and CarPlay surfaces.
struct InstrumentStatusDot: View {
    let isActive: Bool
    var activeColor: Color = KaraokeTheme.amber

    var body: some View {
        Circle()
            .fill(isActive ? activeColor : KaraokeTheme.textMuted.opacity(0.55))
            .frame(width: 6, height: 6)
    }
}
