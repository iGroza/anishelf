# AniShelf

Personal native SwiftUI anime app for **iOS / iPadOS 17+** and **macOS 14+**, built with Apple SDKs only (zero third-party dependencies) and designed with Apple **Liquid Glass** (iOS/iPadOS/macOS 26+ native APIs with graceful fallbacks to `.ultraThinMaterial` and Reduce Transparency support). Powered by the public [AniLiberty](https://aniliberty.top) API v1.

## Features

- **Apple Liquid Glass Design**:
  - Native iOS/macOS 26+ `.glassEffect(...)`, `GlassEffectContainer`, `.glassEffectID` morphing filter chips, `.buttonStyle(.glass)` / `.glassProminent`, `.backgroundExtensionEffect()` hero poster backdrops, `tabBarMinimizeBehavior(.onScrollDown)`, and `tabViewBottomAccessory` mini continue-watching bar.
  - Centralized fallback (`AniShelf/Views/LiquidGlass.swift`) for iOS 17–25 / macOS 14–25 and automatic solid-surface fallback when **Reduce Transparency** is enabled.
  - Custom Liquid Glass **AppIcon** (iOS Any / Dark / Tinted 1024×1024 + full macOS squircle set), generated reproducibly by `design/icon/generate_icons.swift`.
- **Catalog, Search & Schedule**: Browse the latest releases, filter ongoing titles, view the weekly release schedule grouped by day, search with debounce and cancellation, and paginate seamlessly.
- **Library ("Моя полка")**: Subscribe to anime, track per-episode watch progress, continue watching from where you left off, and manually mark episodes watched/unwatched.
- **Look-Ahead Auto-Downloads**: Automatically downloads upcoming episodes for subscribed anime using a sliding window of **up to N episodes after the last watched one** (default `50`, configurable `1...200`). New anime starts from episode 1; newly released episodes are queued automatically. Supports both Wi‑Fi and cellular (configurable), persists the queue across relaunches, limits concurrency to 2 active downloads, and requires manual retry on failures (no retry loops).
- **Auto-Cleanup (Off by Default)**: Optional setting to automatically delete a downloaded episode **1 day (24 hours)** after it was watched.
- **iCloud Drive Progress Sync**: Syncs watch progress JSON via an iCloud Drive ubiquity container (`Documents/AniShelfProgress.json`) using `NSFileCoordinator` and `NSFilePresenter`, resolving conflicts per episode by latest `updatedAt`. Downloaded videos are stored locally with `isExcludedFromBackup = true` and are **never** uploaded to iCloud. If iCloud or signing is unavailable (such as a free Personal Team), the app automatically falls back to local-only mode and reports status in Settings.
- **YouTube-Grade Native Player**:
  - Custom `AVPlayerLayer` surface with floating Liquid Glass controls so gestures are never swallowed.
  - **Zero-tap binge watching**: starts immediately on open (resuming saved position), auto-skips openings (default ON), detects endings (explicit `ending.start` or last-15s fallback) to mark watched and auto-advance to the next episode with a cancelable 4s glass countdown card.
  - **Long-press speed + drag control**: hold right half for fast-forward (starting `2×`) or left half for fast-rewind (native reverse rate if supported, otherwise smooth HLS timed seek scrubbing); drag finger right/left while holding to adjust speed (`1.25×`–`4×`) with a live Liquid Glass HUD.
  - **Multi-tap seek**: consecutive taps on left/right sides seek with growing YouTube-style steps (`2` taps = `10s`, `3` = `15s`, `4` = `20s`, `+5s` per tap) with a Liquid Glass bubble.
  - **True edge-to-edge fullscreen**: video fills under the Dynamic Island / safe areas, pinch out/in to toggle aspect-fill vs aspect-fit, landscape rotation toggle, hidden status bar & home indicator.
  - **Working Picture-in-Picture**: `AVPictureInPictureController` bound directly to the custom `AVPlayerLayer` with `canStartPictureInPictureAutomaticallyFromInline = true` and UI restoration on stop.
  - Speed menu (`0.5×`–`2×`), quality switching (`480p`/`720p`/`1080p`) preserving timestamp, offline-first playback, AirPlay (`AVRoutePickerView`), Now Playing + Lock Screen / media key remote commands, background audio on iOS, and macOS keyboard shortcuts (`Space`, `←`/`→`, `↑`/`↓`, `F`, `S`, `N`, `P`, `Esc`).
- **Security Hygiene**: Strict HTTPS-only host allowlists for API, poster, and stream URLs; bounded streaming response sizes; bounded downsampled poster memory/disk cache (`ImageLoader`); defensive numeric validation; canonicalized path-containment checks before deleting downloaded assets; no secrets or OAuth tokens in the repository.

## Building Locally

### Prerequisites
- macOS with Xcode 16+ (tested on Xcode 27.0)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

### Regenerate AppIcon & Xcode Project
```bash
swift design/icon/generate_icons.swift
xcodegen generate
```

### Build Without Signing (Simulator & macOS)
```bash
# iOS Simulator
xcodebuild -project AniShelf.xcodeproj \
  -scheme AniShelf \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  CODE_SIGNING_ALLOWED=NO build

# macOS
xcodebuild -project AniShelf.xcodeproj \
  -scheme AniShelfMac \
  -destination 'platform=macOS' \
  CODE_SIGNING_ALLOWED=NO build
```

### Run Unit Tests
```bash
xcodebuild -project AniShelf.xcodeproj \
  -scheme AniShelf \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  CODE_SIGNING_ALLOWED=NO test
```

## Installing a Signed Release Build on iPhone (Free Personal Team)

Free Apple Personal Teams cannot provision the iCloud capability. AniShelf provides `AniShelf/AniShelf-Personal.entitlements` (no iCloud keys) so you can sign and install a Release build cleanly while running in local-only mode:

```bash
# 1. Build signed Release .app for iPhone (Personal Team VY584L2N3F)
xcodebuild -project AniShelf.xcodeproj \
  -scheme AniShelf \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -allowProvisioningUpdates \
  DEVELOPMENT_TEAM=VY584L2N3F \
  CODE_SIGN_STYLE=Automatic \
  CODE_SIGN_ENTITLEMENTS=AniShelf/AniShelf-Personal.entitlements \
  -derivedDataPath build/DerivedDataRelease \
  build

# 2. Install to connected iPhone (replace device UDID if needed)
xcrun devicectl device install app \
  --device 00008140-000E34541EA3001C \
  build/DerivedDataRelease/Build/Products/Release-iphoneos/AniShelf.app
```

- **First-time iPhone setup**: Enable *Settings → Privacy & Security → Developer Mode*, and trust your developer certificate under *Settings → General → VPN & Device Management*.
- **7-Day Re-Sign Note**: Apps signed with a free Personal Team expire after **7 days**. Re-run the two commands above (keeping bundle ID `dev.igroza.AniShelf`) to refresh the signature — your library, progress, and downloaded episodes remain intact.

## iCloud Drive Sync Setup (Paid Apple Developer Team)

If you sign with a paid Apple Developer Program team, use the default entitlements (`AniShelf/AniShelf.entitlements` and `AniShelf/AniShelfMac.entitlements`), which are pre-configured for `iCloud.$(CFBundleIdentifier)` (`iCloud.dev.igroza.AniShelf`).

## Known iOS & macOS Background Limits

- **`BGAppRefreshTask` on iOS**: iOS schedules background app refresh opportunistically based on battery, Low Power Mode, network, and app usage patterns. Opening the app always refreshes subscriptions immediately.
- **Discretionary Background Downloads**: Automatic look-ahead downloads use a discretionary `AVAssetDownloadURLSession`. iOS may pause or defer them under Low Power Mode or thermal pressure. Manual downloads use a separate non-discretionary session.
- **iOS Simulator Limitation**: Apple's `AVAssetDownloadURLSession` does not download HLS streams on the iOS Simulator (works on physical iPhone/iPad devices). Streaming playback works on both Simulator and devices.
- **macOS Refresh**: On macOS, subscriptions refresh on launch, manually via the refresh button, and periodically every 30 minutes while running.
