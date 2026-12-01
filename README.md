# CarKaraoke

**CarKaraoke** is an iOS 26 SwiftUI app that connects to **Apple Music** and **Spotify**, automatically pulls time-synced lyrics for whatever song is playing, and displays them in large, high-contrast typography on your **CarPlay Dashboard** so passengers can sing along.

It uses **ActivityKit Live Activities** and **WidgetKit** (rather than the restricted `CarPlay` framework or CarPlay entitlements), keeping every CarPlay surface **100% passive and read-only** (1–3 lines max) for road safety.

---

## Features

- **Apple Music & Spotify Live Sync:** Automatically detects the currently playing track and playback position from Apple Music (`MPMusicPlayerController`) or Spotify (OAuth 2.0 PKCE + Web API).
- **Automatic Synced Lyrics Lookup:** Fetches `.lrc` time-synced lyrics from **LRCLIB** (free, no API key required) or an optional **Musixmatch API key** (stored securely in iOS Keychain), with on-disk offline caching and a plain-lyrics timing fallback.
- **CarPlay Live Activity & Widget:** High-contrast dark graphite + warm-amber automotive layouts tailored for CarPlay Dashboard (`.supplementalActivityFamilies([.small])`), Lock Screen, Dynamic Island, and Home Screen widgets (`systemSmall` / `systemMedium`).
- **One-Fetch Timeline + Verse-Chunk Pacing + Clean Pause/Resume:** Fetches all synced lyrics once per song, anchors to a latency-compensated `playbackStartDate + elapsed`, groups CarPlay Widget & Live Activity updates into readable **Verse Chunks (~8–12s)** (slashing ActivityKit updates by 50–67% and keeping CarPlay Widget timelines to ~15–22 entries per song), and includes instant Pause/Resume & Resync controls.
- **Sync Buffer & Instant Resync:** Built-in millisecond offset slider (`-3000 ms` to `+3000 ms`, `50 ms` steps), **CarPlay Pacing** selector (`Verse Chunks` vs `Line by Line`), and one-tap **Pause / Resume / Resync** right on the Sing screen.
- **Customizable Display:** Font scale slider (`85%`–`145%`), visible line count (`1`, `2`, or `3` lines), and Light/Dark CarPlay Dashboard preview.

---

## Project Architecture

```text
Apple Music (MPMusicPlayerController)  ──┐
                                         ├──▶ KaraokeAppModel (@MainActor)
Spotify Web API (OAuth PKCE, 8s poll)   ─┘        │
                                                  ├──▶ LyricsLookupService (LRCLIB / Musixmatch + Disk Cache)
                                                  │          └──▶ LRCParser ──▶ [LyricLine]
                                                  ├──▶ playbackStartDate + elapsed (+ ms buffer)
                                                  ├──▶ LyricSyncEngine (10 Hz DispatchSourceTimer)
                                                  │          └── on line change only ──┐
                                                  ├──▶ LiveActivityManager ────────────┼──▶ CarPlay Live Activity
                                                  └──▶ SharedKaraokeStore (App Group) ─┴──▶ CarPlay / Home Widget (1 reload/song)
```

### Targets & File Layout

The Xcode project (`Car kareoke.xcodeproj`) uses folder-synchronized targets:

| Target | Folder | Purpose |
| --- | --- | --- |
| **`Car kareoke`** (Main App) | `Car kareoke/` | UI (`Sing`, `Connect`, `Settings`), Apple Music & Spotify clients, lyrics lookup, sync engine, Live Activity manager |
| **`LyricsExtension`** (Widget Extension) | `Lyrics/` | `CarKaraokeLyricsWidget` (`systemSmall` / `systemMedium`) and `CarKaraokeLiveActivity` (CarPlay Dashboard, Lock Screen, Dynamic Island) |

```text
Car kareoke/
├── Car_kareokeApp.swift               # @main SwiftUI app entry point
├── ContentView.swift                  # 3-tab UI: Sing, Connect, Settings
├── Car kareoke.entitlements           # App Group entitlement
├── Assets.xcassets/                   # AppIcon, BrandLogo, Sunset AccentColor
├── Shared/
│   ├── KaraokeSharedModels.swift      # LyricLine, Song, KaraokeAttributes, Settings, Snapshot
│   └── SharedKaraokeStore.swift       # App Group UserDefaults(suiteName:) bridge
├── Services/
│   ├── ExternalMusicModels.swift      # PlaybackSource, ExternalTrackInfo, LyricsFetchResult
│   ├── KeychainStore.swift            # Keychain wrapper for Spotify tokens & Musixmatch key
│   ├── AppleMusicMonitor.swift        # MPMusicPlayerController.systemMusicPlayer monitor
│   ├── SpotifyClient.swift            # Spotify OAuth 2.0 PKCE + /v1/me/player/currently-playing
│   ├── LRCParser.swift                # .lrc timestamp & metadata parser
│   ├── LyricsLookupService.swift      # LRCLIB + optional Musixmatch + cache + plain fallback
│   ├── LyricSyncEngine.swift          # Background-safe DispatchSourceTimer + O(log n) lookup
│   └── LiveActivityManager.swift      # Single-session Live Activity with 0.65s rate limiter
├── ViewModels/
│   └── KaraokeAppModel.swift          # Central state coordinator, ms buffer & Resync
└── Views/
    ├── Theme.swift                    # Dark graphite cockpit palette + warm-amber accent
    ├── PlayerView.swift               # Live lyric stage, telemetry bar & quick Resync
    ├── ConnectView.swift              # Apple Music, Spotify PKCE & Lyrics API config
    └── SettingsView.swift             # ms sync buffer, Resync Now, font/lines & CarPlay preview

Lyrics/
├── LyricsBundle.swift                 # Registers Widget & Live Activity
├── Lyrics.swift                       # Passive CarPlay / Home Screen widget
├── LyricsLiveActivity.swift           # Passive CarPlay (.small) / Lock Screen / Dynamic Island UI
├── Assets.xcassets/                   # Widget AppIcon & AccentColor
└── Shared/
    ├── KaraokeSharedModels.swift      # Shared models copy for LyricsExtension
    └── SharedKaraokeStore.swift       # Shared App Group store copy for LyricsExtension
```

---

## Setup Guide

### 1. Xcode Prerequisites
1. Open `Car kareoke.xcodeproj` in **Xcode 26+**.
2. Set your **Signing Team** on both **`Car kareoke`** and **`LyricsExtension`** targets (**Signing & Capabilities → Automatically manage signing**).
3. Ensure **App Groups** is enabled with the exact same group ID (`group.patricios.Car-kareoke`) on **both**:
   - `Car kareoke` (`Car kareoke/Car kareoke.entitlements`)
   - `LyricsExtension` (`LyricsExtension.entitlements`)
   - *(If you rename the App Group, update `AppGroupConfig.suiteName` in both `KaraokeSharedModels.swift` files.)*
4. Verify capabilities on `Car kareoke` (already configured):
   - **Info.plist (`Car-kareoke-Info.plist`):** `NSSupportsLiveActivitiesFrequentUpdates = YES`, `NSAppleMusicUsageDescription`, and `CFBundleURLTypes` with URL scheme `carkaraoke`. *(No silent-audio background mode is used.)*

### 2. Install on Your iPhone
1. Connect your iPhone to your Mac using a **USB data cable**, unlock it, and tap **Trust**.
2. Enable **Developer Mode** on iPhone: **Settings → Privacy & Security → Developer Mode → On** (requires one restart).
3. In Xcode's top toolbar, select scheme **`Car kareoke`** and destination **your iPhone** (not `My Mac`), then press **`⌘R`**.
4. If prompted *"Untrusted Developer"* on launch: **Settings → General → VPN & Device Management → [Your Apple ID] → Trust**.

### 3. Connect Apple Music or Spotify
- **Apple Music (No API key required):**
  1. Open the **Connect** tab → tap **Connect Apple Music** and grant Media & Apple Music permission.
  2. Play any song in Apple's Music app.
- **Spotify (OAuth 2.0 PKCE — No client secret required):**
  1. Create a free app at [developer.spotify.com/dashboard](https://developer.spotify.com/dashboard).
  2. Add Redirect URI: `carkaraoke://spotify-callback`.
  3. Copy the **Client ID** into **Connect → Spotify**, tap **Sign In with Spotify**, then play any song in Spotify.
  - *(All credentials and OAuth tokens are stored only in your iPhone's encrypted Keychain—never committed to source control.)*
- **Optional Musixmatch Key:**
  - LRCLIB works out of the box with no API key. If you have a Musixmatch key, select **Musixmatch Key + LRCLIB Fallback** in **Connect → Lyrics API** and enter your key.

### 4. Enable on CarPlay
1. **Live Activity (Recommended for real-time line-by-line lyrics):**
   - On iPhone: **Settings → Apps → Car kareoke → Live Activities → On**.
   - On your car's CarPlay screen: **Settings → Live Activities → On**.
   - Open CarKaraoke on your iPhone once so **Follow Apple Music / Spotify** is active (`CarPlay Live` pill visible), then switch CarPlay to the **Dashboard** split-screen view.
2. **CarPlay Widget:**
   - On iPhone: **Settings → CarPlay → [Your Car] → Customize → Widgets** → add **CarKaraoke Lyrics**.
3. **CarPlay Simulator (Mac testing):**
   - Run `Car kareoke` on an **iOS 26 iPhone Simulator**, then open **Simulator menu → I/O → External Displays → CarPlay**.

---

## Basic Debugging

| Symptom | Cause | Fix |
| --- | --- | --- |
| **Lyrics freeze when Spotify is backgrounded / phone locked** | iOS suspends apps shortly after backgrounding, halting in-process timers and Spotify Web API polling (silent-audio keep-alive is intentionally avoided). | Enable **Settings → Keep screen awake** while CarKaraoke is mounted for a passenger, or rely on the CarPlay Widget's single-reload full-song timeline. |
| **CarPlay Widget screen doesn't advance unless Resync is tapped** | Calling `WidgetCenter.reloadTimelines` too often exhausts `chronod`'s 40–70/day budget (blocking background reloads while foreground Resync stays exempt), and CarPlay throttles sub-minute widget flips. | CarKaraoke now reloads the widget **once per song** with a full-song timeline anchored to `playbackStartDate` (`policy: .never`, ≥2s entry spacing) + a live `ProgressView(timerInterval:)`. For real-time every-line updates on CarPlay, use the **CarPlay Live Activity** on the Dashboard. |
| **Lyrics are slightly behind or ahead of the music** | Bluetooth/CarPlay audio latency or slightly offset `.lrc` timestamps. | Open **Settings → Lyrics Sync Timing**: slide **Sync Buffer** right (`+ms`) if lyrics arrive late, or left (`-ms`) if too early, then tap **Resync Lyrics Now**. |
| **`'ActivityAttributes' is unavailable in macOS`** | Xcode build destination is set to **`My Mac`**. | Change the top toolbar from `LyricsExtension > My Mac` to **`Car kareoke > [Your iPhone / iOS 26 Simulator]`**. |
| **Developer Mode option is missing on iPhone** | iOS hides Developer Mode until Xcode sees the phone over a USB data connection. | Plug in with a USB data cable, open **Xcode → Window → Devices and Simulators** (`⇧⌘2`), tap **Trust**, force-close **Settings** on iPhone, and reopen **Settings → Privacy & Security**. |
| **Widget stays on placeholder / doesn't reflect playing song** | App Group isn't enabled on `LyricsExtension` or doesn't match `AppGroupConfig.suiteName`. | Add **App Groups** capability (`group.patricios.Car-kareoke`) to `LyricsExtension` in Xcode and check **Settings → App Group** shows green. |
| **Spotify sign-in fails or says invalid redirect** | Redirect URI mismatch in Spotify Developer Dashboard. | Add the exact URI `carkaraoke://spotify-callback` in your Spotify app settings and re-check your Client ID. |
| **No lyrics appear for a track** | Track isn't in LRCLIB (or is an instrumental/podcast/ad). | Try adding a Musixmatch API key in **Connect → Lyrics API**; podcasts and ads are intentionally ignored. |

---

## Project Restrictions & Platform Limits

- **iPhone & iOS Version Restrictions:**
  - Requires an **iPhone running iOS 26.0 or later**. Older iPhones that cannot upgrade to iOS 26, iPads without CarPlay, macOS, and Android devices are **not supported** for CarPlay Live Activities.
  - **Dynamic Island** presentation requires iPhone 14 Pro / iPhone 15 series or newer (Lock Screen & CarPlay Live Activities work on all iOS 26 iPhones).
  - **Apple Music live monitoring** (`MPMusicPlayerController.systemMusicPlayer`) only works on a **physical iPhone** with Apple's Music app—not on the iOS Simulator.
- **Apple Developer Account Limits:**
  - A **free Apple ID** (Personal Team) requires re-installing the app from Xcode every 7 days and may restrict **App Groups** (required for app-to-widget sharing). A paid Apple Developer account removes both limitations.
- **CarPlay & WidgetKit / ActivityKit Limits:**
  - **No CarPlay entitlement:** Because CarKaraoke does not use the `CarPlay` framework, it cannot render custom interactive CarPlay app screens. All CarPlay UI is strictly read-only.
  - **CarPlay Widget throttling:** iOS enforces a daily WidgetKit reload budget (~40–70 reloads/day) and aggressively throttles sub-minute widget flips on CarPlay. CarKaraoke reloads the widget once per song with pre-scheduled Verse Chunks (`policy: .never`, ≥3s spacing); use the **Live Activity** on the CarPlay Dashboard for live updates while mounted.
  - **ActivityKit foreground start & duration cap:** iOS only allows *creating* a new Live Activity while the app is in the foreground (CarKaraoke handles this by starting one persistent session up front and reusing `activity.update(...)` across song changes). Apple caps active Live Activities at **8 hours**.
- **Streaming & Lyrics API Restrictions:**
  - Neither Apple Music nor Spotify provides a public synced-lyrics API. Lyrics accuracy depends on **LRCLIB** (or your optional **Musixmatch** plan). When only unsynced plain lyrics are available, CarKaraoke distributes lines evenly across the track duration as an approximation.
  - Spotify's `/v1/me/player/currently-playing` endpoint is polled every **8 seconds** while playing (respecting `429 Retry-After` limits) and smoothly interpolated from `playbackStartDate + elapsed` between polls; rapid scrubbing in Spotify snaps on the next poll or immediately when you tap **Resync**.
