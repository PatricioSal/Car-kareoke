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
    @State private var isAlertPresented = false

    var body: some View {
        ZStack {
            TabView(selection: $model.selectedTab) {
                PlayerView(syncEngine: model.syncEngine)
                    .tabItem {
                        Label("Sing", systemImage: "music.mic")
                    }
                    .tag(AppTab.player)

                ConnectView(spotifyClient: model.spotifyClient)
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

            if model.isDimmed {
                dimDrivingOverlay
                    .transition(.opacity)
            }
        }
        .preferredColorScheme(.dark)
        .animation(.easeInOut(duration: 0.25), value: model.isDimmed)
        #if os(iOS)
        .statusBarHidden(model.isDimmed)
        .persistentSystemOverlays(model.isDimmed ? .hidden : .automatic)
        #endif
        .task {
            model.autoConnectPreferredSourceIfNeeded()
        }
        .onChange(of: model.alertMessage) { _, newValue in
            isAlertPresented = newValue != nil
        }
        .alert("CarKaraoke", isPresented: $isAlertPresented) {
            Button("OK", role: .cancel) {
                model.alertMessage = nil
            }
        } message: {
            Text(model.alertMessage ?? "")
        }
    }

    /// Pure-black OLED curtain shown while keeping the device awake for CarPlay Live Activity.
    private var dimDrivingOverlay: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 8) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(model.isManuallyPaused ? KaraokeTheme.textMuted : KaraokeTheme.amber)
                        .frame(width: 5, height: 5)
                    Text(model.isManuallyPaused ? "Paused" : "CarPlay live")
                        .font(.caption2.monospaced())
                }

                if let song = model.currentSong {
                    Text(song.title)
                        .font(.caption2)
                        .lineLimit(1)
                }

                Text("Tap anywhere to wake")
                    .font(.caption2)
                    .padding(.top, 4)
            }
            .foregroundStyle(Color.white.opacity(0.20))
            .padding(.horizontal, 24)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            model.wakeFromDim()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Dim driving mode active. Tap anywhere to wake screen.")
    }
}

#Preview {
    ContentView()
        .environmentObject(KaraokeAppModel())
}
