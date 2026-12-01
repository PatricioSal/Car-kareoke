//
//  ContentView.swift
//  Car kareoke
//
//  Streamlined 3-tab interface: Sing (live lyrics), Connect (Apple Music & Spotify),
//  and Settings (ms sync buffer, Resync, typography, and CarPlay preview).
//

import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var model: KaraokeAppModel

    var body: some View {
        TabView(selection: $model.selectedTab) {
            PlayerView(syncEngine: model.syncEngine)
                .tabItem {
                    Label("Sing", systemImage: "music.mic")
                }
                .tag(AppTab.player)

            ConnectView()
                .tabItem {
                    Label("Connect", systemImage: "antenna.radiowaves.left.and.right")
                }
                .tag(AppTab.connect)

            SettingsView(syncEngine: model.syncEngine)
                .tabItem {
                    Label("Settings", systemImage: "slider.horizontal.3")
                }
                .tag(AppTab.settings)
        }
        .tint(KaraokeTheme.amber)
        .preferredColorScheme(.dark)
        .alert(
            "CarKaraoke",
            isPresented: Binding(
                get: { model.alertMessage != nil },
                set: { if !$0 { model.alertMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {
                model.alertMessage = nil
            }
        } message: {
            Text(model.alertMessage ?? "")
        }
    }
}

#Preview {
    ContentView()
        .environmentObject(KaraokeAppModel())
}
