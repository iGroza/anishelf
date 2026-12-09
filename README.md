# AniShelf

Personal native SwiftUI anime app for **iOS / iPadOS 17+** and **macOS 14+**, built with Apple SDKs only (zero third-party dependencies). Powered by the public [AniLiberty](https://aniliberty.top) API v1.

## Features

- **Catalog, Search & Schedule**: Browse the latest releases, filter ongoing titles, view the weekly release schedule grouped by day, search with debounce and cancellation, and paginate seamlessly.
- **Library ("Моя полка")**: Subscribe to anime, track per-episode watch progress, continue watching from where you left off, and manually mark episodes watched/unwatched.
- **Look-Ahead Auto-Downloads**: Automatically downloads upcoming episodes for subscribed anime using a sliding window of **up to N episodes after the last watched one** (default `50`, configurable `1...200`). New anime starts from episode 1; newly released episodes are queued automatically. Supports both Wi‑Fi and cellular (configurable), persists the queue across relaunches, limits concurrency to 2 active downloads, and requires manual retry on failures (no retry loops).
- **Auto-Cleanup (Off by Default)**: Optional setting to automatically delete a downloaded episode **1 day (24 hours)** after it was watched.
- **iCloud Drive Progress Sync**: Syncs watch progress JSON via an iCloud Drive ubiquity container (`Documents/AniShelfProgress.json`) using `NSFileCoordinator` and `NSFilePresenter`, resolving conflicts per episode by latest `updatedAt`. Downloaded videos are stored locally with `isExcludedFromBackup = true` and are **never** uploaded to iCloud. If iCloud or signing is unavailable, the app automatically falls back to local-only mode and reports status in Settings.
- **Modern Native Player**:
  - `AVPlayerViewController` on iOS/iPadOS and `AVPlayerView` on macOS.
  - Offline-first playback (automatically plays local downloaded HLS assets when available).
  - Resume from saved position, periodic + exit progress saving.
  - Opening & ending skip buttons + optional **auto-skip OP/ED** toggles.
  - Next/previous episode controls + 5-second autoplay countdown overlay.
  - Playback speed (`0.5×` – `2.0×`) and quality switching (`480p` / `720p` / `1080p`) preserving current timestamp.
  - Picture-in-Picture, AirPlay (`AVRoutePickerView`), Now Playing info & Lock Screen / media key remote commands, background audio on iOS.
  - iOS double-tap gestures (`−10s` / `+10s` on left/right sides) and macOS keyboard shortcuts (`Space`, `←`/`→`, `↑`/`↓`, `S` skip OP/ED, `N` next, `P` previous, `Esc` close).
- **Security Hygiene**: Strict HTTPS-only host allowlists for API, poster, and stream URLs; bounded streaming response sizes; bounded downsampled poster memory/disk cache (`ImageLoader`); defensive numeric validation; canonicalized path-containment checks before deleting downloaded assets; no secrets or OAuth tokens in the repository.

## Building Locally

### Prerequisites
- macOS with Xcode 16+ (tested on Xcode 27.0)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

### Generate the Xcode Project
```bash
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

## Installing on Your iPhone & Mac (Personal Team)

1. Run `xcodegen generate` and open `AniShelf.xcodeproj` in Xcode.
2. Select the **AniShelf** target (iOS) or **AniShelfMac** target (macOS) → **Signing & Capabilities**.
3. Check **Automatically manage signing** and select your **Personal Team** (your Apple ID).
4. Change the **Bundle Identifier** from `personal.anishelf.app` to something unique to you (e.g. `com.<yourname>.anishelf`), because Apple requires globally unique bundle IDs for provisioning.
5. **For iPhone / iPad**:
   - Connect your device via USB (or wireless debugging).
   - Enable **Developer Mode** on iOS: *Settings → Privacy & Security → Developer Mode*.
   - Select your device as the run destination and press **Run (`⌘R`)**.
   - On first launch, trust your developer certificate on the iPhone: *Settings → General → VPN & Device Management*.
   - **7-Day Re-Sign Note**: Apps signed with a free Apple Personal Team expire after **7 days**. Simply reconnect and re-run from Xcode (or use a paid Apple Developer account for 1-year signing). Your library, progress, and downloads are preserved when re-signing with the same Bundle ID.
6. **For Mac**:
   - Select the **AniShelfMac** scheme and **My Mac** destination, then press **Run (`⌘R`)** (or Archive/copy `AniShelf.app` to `/Applications`).

## iCloud Drive Sync Setup

Entitlements (`AniShelf/AniShelf.entitlements` and `AniShelf/AniShelfMac.entitlements`) and `NSUbiquitousContainers` in `Info.plist` / `Info-macOS.plist` are pre-configured for `iCloud.$(CFBundleIdentifier)`.

1. In Xcode → **Signing & Capabilities**, ensure the **iCloud** capability is present with **iCloud Documents** checked and your container (`iCloud.<your-bundle-id>`) selected on both **AniShelf** and **AniShelfMac** targets.
2. Update the `NSUbiquitousContainers` key in `AniShelf/Info.plist` and `AniShelf/Info-macOS.plist` to match `iCloud.<your-bundle-id>`.
3. **Important Apple Personal Team Limitation**: Apple only grants the **iCloud** entitlement to paid Apple Developer Program memberships ($99/year). If you sign with a **free** Personal Team, remove the iCloud capability (or clear the entitlements file) — AniShelf detects the missing container gracefully and runs in **local-only mode** (`Локальный режим (iCloud недоступен)` in Settings) without errors.

## Known iOS & macOS Background Limits

- **`BGAppRefreshTask` on iOS**: iOS schedules background app refresh opportunistically based on battery, Low Power Mode, network, and app usage patterns. There is no guarantee it runs every 30 minutes. Opening the app always refreshes subscriptions immediately.
- **Discretionary Background Downloads**: Automatic look-ahead downloads use a discretionary `AVAssetDownloadURLSession`. iOS may pause or defer them when battery is low, Low Power Mode is active, or thermal pressure is high. Manual downloads use a separate non-discretionary session.
- **iOS Simulator Limitation**: Apple's `AVAssetDownloadURLSession` does not download HLS streams on the iOS Simulator (it works on physical iPhone/iPad devices). Streaming playback works on both Simulator and devices.
- **macOS Refresh**: On macOS, subscriptions refresh on launch, manually via the refresh button, and periodically every 30 minutes while the app is running.
