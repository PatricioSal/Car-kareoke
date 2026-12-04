# CarKaraoke

CarKaraoke is an iOS 26 SwiftUI app that connects to Apple Music or Spotify, pulls time-synced lyrics for the current track, and displays them in large, high-contrast type on the CarPlay Dashboard so passengers can sing along.

It uses ActivityKit Live Activities with `.supplementalActivityFamilies([.small])` instead of the restricted CarPlay framework, so no special CarPlay entitlement is needed and every CarPlay surface stays read-only (1 to 3 lines). It has no third-party dependencies.

## What it does

- Follows the current track and playback position from Apple Music (`MPMusicPlayerController`) or Spotify (OAuth 2.0 PKCE + Web API), with a launch priority setting (Spotify, Apple Music, or Last used).
- Looks up `.lrc` time-synced lyrics from LRCLIB (free, no API key) or an optional Musixmatch API key stored in the iOS Keychain, caches results on disk for offline replay, and falls back to evenly timed plain lyrics when no timestamps exist.
- Renders a single long-lived Live Activity on the CarPlay Dashboard, Lock Screen, and Dynamic Island with two pacing modes: Line by Line (default) and Verse Chunks, which pairs short lines and splits long verses at punctuation or word breaks to cut ActivityKit updates roughly in half on long drives.
- Anchors playback to a latency-compensated `playbackStartDate + elapsed` clock with a sync buffer (`-3000 ms` to `+3000 ms` in `50 ms` steps, plus quick `-250`/`-50`/`+50`/`+250` nudges), manual Pause/Resume, and one-tap Resync.
- Offers two Spotify polling modes: Responsive (`3.5s`) and Saver (`8s`), both clamping the final sleep right after the track's expected end so the next song loads immediately.
- Includes a driver-safe Dim Mode (manual moon button or 15-second Auto-dim) that drops screen brightness and shows a pure black OLED curtain while keeping the device awake for CarPlay Live Activity updates, restoring brightness automatically when you tap the screen, switch tabs, or background the app.
- Lets you adjust font scale (`85%` to `145%`), visible line count (`1`, `2`, or `3`), and a Light or Dark CarPlay preview in Settings.

## Architecture

```text
Apple Music (MPMusicPlayerController)  --+
                                         +--> KaraokeAppModel (@MainActor)
Spotify Web API (OAuth PKCE, 3.5s/8s)  --+        |
                                                  +--> LyricsLookupService (LRCLIB / Musixmatch + Disk Cache)
                                                  |          +--> LRCParser --> [LyricLine]
                                                  +--> playbackStartDate + elapsed (+ ms buffer)
                                                  +--> LyricSyncEngine (10 Hz DispatchSourceTimer)
                                                  |          +--> on line/chunk change only
                                                  +--> LiveActivityManager (0.65s rate limiter)
                                                             +--> CarPlay / Lock Screen / Dynamic Island Live Activity
```

### Targets and file layout

The Xcode project (`Car kareoke.xcodeproj`) uses folder-synchronized targets:

| Target | Folder | Purpose |
| --- | --- | --- |
| `Car kareoke` (Main app) | `Car kareoke/` | Sing, Connect, and Settings views, Apple Music and Spotify clients, lyrics lookup, sync engine, and Live Activity manager |
| `LyricsExtension` (Live Activity extension) | `Lyrics/` | `CarKaraokeLiveActivity` for CarPlay Dashboard (`.small`), Lock Screen, and Dynamic Island |

```text
Car kareoke/
├── Car_kareokeApp.swift               # @main SwiftUI app entry point
├── ContentView.swift                  # 3-tab UI (Sing, Connect, Settings) + Dim Mode curtain
├── Car kareoke.entitlements           # App Group entitlement
├── Assets.xcassets/                   # AppIcon, BrandLogo, AccentColor
├── Shared/
│   ├── KaraokeSharedModels.swift      # LyricLine, Song, LyricChunker, KaraokeAttributes, Settings
│   └── SharedKaraokeStore.swift       # App Group UserDefaults storage for display settings
├── Services/
│   ├── ExternalMusicModels.swift      # PlaybackSource, SourcePriorityPreference, ExternalTrackInfo
│   ├── KeychainStore.swift            # Keychain wrapper for Spotify tokens and Musixmatch key
│   ├── AppleMusicMonitor.swift        # MPMusicPlayerController.systemMusicPlayer monitor
│   ├── SpotifyClient.swift            # Spotify OAuth 2.0 PKCE + /v1/me/player/currently-playing
│   ├── LRCParser.swift                # .lrc timestamp and metadata parser
│   ├── LyricsLookupService.swift      # LRCLIB + optional Musixmatch + disk cache + plain fallback
│   ├── LyricSyncEngine.swift          # DispatchSourceTimer + O(log n) line lookup
│   └── LiveActivityManager.swift      # Single-session Live Activity with 0.65s rate limiter
├── ViewModels/
│   └── KaraokeAppModel.swift          # Central state coordinator, ms buffer, Dim Mode, and Resync
└── Views/
    ├── Theme.swift                    # Dark graphite cockpit palette and amber accent
    ├── PlayerView.swift               # Live lyric stage, telemetry bar, Dim toggle, and Resync
    ├── ConnectView.swift              # Apple Music, Spotify PKCE, launch priority, and Lyrics API
    └── SettingsView.swift             # Sync buffer, pacing, Spotify cadence, Auto-dim, and preview

Lyrics/
├── LyricsBundle.swift                 # Registers CarKaraokeLiveActivity
├── LyricsLiveActivity.swift           # CarPlay (.small), Lock Screen, and Dynamic Island UI
├── Assets.xcassets/                   # Extension icons and colors
└── Shared/
    └── KaraokeSharedModels.swift      # Shared model copy for LyricsExtension
```

## Setup guide

### 1. Xcode prerequisites

1. Open `Car kareoke.xcodeproj` in Xcode 26 or later.
2. Set your Signing Team on both `Car kareoke` and `LyricsExtension` under Signing & Capabilities (Automatically manage signing).
3. Make sure App Groups uses the same group ID (`group.patricios.Car-kareoke`) on both targets:
   - `Car kareoke` (`Car kareoke/Car kareoke.entitlements`)
   - `LyricsExtension` (`LyricsExtension.entitlements`)
   - If you rename the App Group, update `AppGroupConfig.suiteName` in both `KaraokeSharedModels.swift` files.
4. `Car-kareoke-Info.plist` already configures `NSSupportsLiveActivitiesFrequentUpdates = YES`, `NSAppleMusicUsageDescription`, and the `carkaraoke` URL scheme. No silent-audio background mode is used.

### 2. Install on your iPhone

1. Connect your iPhone to your Mac with a USB data cable, unlock it, and tap Trust.
2. Turn on Developer Mode on iPhone under Settings > Privacy & Security > Developer Mode (this requires one restart).
3. In Xcode's toolbar, select the `Car kareoke` scheme and your iPhone (not `My Mac`), then press `Cmd+R`.
4. If iOS shows "Untrusted Developer" on first launch, open Settings > General > VPN & Device Management, tap your Apple ID, and tap Trust.

### 3. Connect Apple Music or Spotify

- Apple Music (no API key required): open the Connect tab, tap Connect Apple Music, grant Media & Apple Music permission, and play any song in Apple's Music app.
- Spotify (OAuth 2.0 PKCE, no client secret required):
  1. Create a free app at [developer.spotify.com/dashboard](https://developer.spotify.com/dashboard).
  2. Add the Redirect URI `carkaraoke://spotify-callback`.
  3. Paste the Client ID into Connect > Spotify, tap Sign in with Spotify, and play any track in Spotify.
  - Credentials and OAuth tokens are stored only in your iPhone's Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) and are never written to `UserDefaults` or committed to source control.
- Optional Musixmatch key: LRCLIB works without a key. If you have a Musixmatch API key, select "Musixmatch Key + LRCLIB Fallback" in Connect > Lyrics provider and enter your key.

### 4. Enable on CarPlay

1. On iPhone: Settings > Apps > Car kareoke > Live Activities > On (also turn on More Frequent Updates if available).
2. On your car's CarPlay screen: Settings > Live Activities > On.
3. Open CarKaraoke on your iPhone so Apple Music or Spotify is active (`CarPlay live` appears in the status line), then switch CarPlay to the Dashboard split-screen view.
4. To test on a Mac without a car, run `Car kareoke` on an iOS 26 iPhone Simulator and open Simulator > I/O > External Displays > CarPlay.

## Debugging

| Symptom | Cause | Fix |
| --- | --- | --- |
| Lyrics pause when the phone is locked or backgrounded | iOS suspends apps roughly 25 seconds after backgrounding, which halts local timers and Spotify polling. | Keep CarKaraoke open on the Sing tab with Keep screen awake on, and use Dim Mode or Auto-dim (15s) to black out the screen while driving. |
| Lyrics are slightly behind or ahead of the audio | Bluetooth or CarPlay audio latency, or offset `.lrc` timestamps. | Open Settings > Sync timing, move Sync buffer right (`+ms`) if lyrics are late or left (`-ms`) if they are early, then tap Resync. |
| `'ActivityAttributes' is unavailable in macOS` | Xcode build destination is set to `My Mac`. | Switch the toolbar destination to your iPhone or an iOS 26 Simulator. |
| Developer Mode is missing on iPhone | iOS hides Developer Mode until Xcode detects the device over USB. | Connect with a USB data cable, open Xcode > Window > Devices and Simulators (`Shift+Cmd+2`), tap Trust, force-close Settings on iPhone, and reopen Settings > Privacy & Security. |
| Spotify sign-in fails or says invalid redirect | Redirect URI mismatch in Spotify Developer Dashboard. | Add the exact URI `carkaraoke://spotify-callback` in your Spotify app settings and check the Client ID. |
| No lyrics appear for a track | The track is not in LRCLIB, or it is an instrumental, podcast, or ad. | Add a Musixmatch API key in Connect > Lyrics provider. Podcasts and ads are skipped on purpose. |

## Platform limits

- iOS version and hardware: requires an iPhone running iOS 26.0 or later. Dynamic Island requires iPhone 14 Pro, iPhone 15, or newer, while Lock Screen and CarPlay Live Activities work on all iOS 26 iPhones. Apple Music live monitoring (`MPMusicPlayerController.systemMusicPlayer`) only works on a physical iPhone, not on the iOS Simulator.
- Signing: a free Apple ID (Personal Team) requires re-installing from Xcode every 7 days and may restrict App Groups. A paid Apple Developer account removes both limits.
- CarPlay and ActivityKit: CarKaraoke does not use the CarPlay framework, so all CarPlay UI is read-only. iOS only allows starting a new Live Activity in the foreground (CarKaraoke starts one session up front and updates it across track changes) and caps active Live Activities at 8 hours.
- Lyrics and Spotify APIs: neither Apple Music nor Spotify exposes a public synced-lyrics API, so lyric timing depends on LRCLIB or your Musixmatch plan. Spotify's `/v1/me/player/currently-playing` endpoint is polled every `3.5s` (Responsive) or `8s` (Saver), respects HTTP `429 Retry-After` headers, and interpolates position from `playbackStartDate + elapsed` between polls.
