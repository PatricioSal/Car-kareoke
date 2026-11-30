//
//  LyricsBundle.swift
//  LyricsExtension
//
//  Widget bundle registering the CarKaraoke WidgetKit widget and ActivityKit Live Activity.
//

import SwiftUI
import WidgetKit

@main
struct LyricsBundle: WidgetBundle {
    var body: some Widget {
        CarKaraokeLyricsWidget()
        CarKaraokeLiveActivity()
    }
}
