<div align="center">
  <img src="docs/screenshots/icon.png" width="112" height="112" alt="AniShelf App Icon" />
  <h1>AniShelf</h1>
  <p>
    <strong>Native SwiftUI anime client for iOS, iPadOS, and macOS</strong><br/>
    Crafted with Apple Liquid Glass, zero third-party dependencies, multi-source dubs, smart OP/ED skip, PiP mini-player, and offline HLS downloads.
  </p>
  <p>
    <img src="https://img.shields.io/badge/Swift-5.9+-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift" />
    <img src="https://img.shields.io/badge/iOS-17%2B%20%7C%20Liquid%20Glass%2026-007AFF?style=flat-square&logo=apple&logoColor=white" alt="iOS" />
    <img src="https://img.shields.io/badge/macOS-14%2B-000000?style=flat-square&logo=apple&logoColor=white" alt="macOS" />
    <img src="https://img.shields.io/badge/Dependencies-Zero-34C759?style=flat-square" alt="Zero Dependencies" />
    <img src="https://img.shields.io/badge/License-MIT-blue?style=flat-square" alt="License: MIT" />
  </p>
</div>

---

## Screenshots

### iOS (Liquid Glass)

| Каталог и расписание | Карточка и выбор озвучки | Поиск и диапазоны серий | Плеер и OP/ED | Загрузки и хранилище |
| :---: | :---: | :---: | :---: | :---: |
| <img src="docs/screenshots/ios-catalog.jpg" width="180" alt="iOS Catalog" /> | <img src="docs/screenshots/ios-detail-dubs.jpg" width="180" alt="iOS Detail & Dubs" /> | <img src="docs/screenshots/ios-episode-search.jpg" width="180" alt="iOS Episode Search" /> | <img src="docs/screenshots/ios-player.jpg" width="180" alt="iOS Player" /> | <img src="docs/screenshots/ios-downloads.jpg" width="180" alt="iOS Downloads" /> |

### macOS

<div align="center">
  <img src="docs/screenshots/macos-catalog.jpg" width="760" alt="macOS AniShelf" />
</div>

---

## Key Features

- **Apple Liquid Glass UI (iOS / iPadOS / macOS)**
  - Native iOS/macOS 26+ `.glassEffect(...)`, `GlassEffectContainer`, morphing filter chips, `.buttonStyle(.glass)` / `.glassProminent`, `.backgroundExtensionEffect()` hero backdrops, `tabBarMinimizeBehavior(.onScrollDown)`, and `tabViewBottomAccessory` mini-bar.
  - Graceful fallback to `.ultraThinMaterial` on iOS 17–25 / macOS 14–25 and automatic solid-surface adaptation for **Reduce Transparency**.
  - Custom Liquid Glass **AppIcon** (iOS Any / Dark / Tinted + full macOS squircle set), reproducibly generated via `design/icon/generate_icons.swift`.
- **Multi-Source Catalog, Dubs & Episode Metadata**
  - Combines **AniLiberty** (API v1) and **Kodik** (multi-dub Russian translations with per-anime dub memory and on-demand HLS resolution).
  - Automatic **multi-source metadata merge** prioritizing the active source, falling back to sibling dubs and **AniZip** (`api.ani.zip`) for Russian episode titles and runtimes — displayed across anime cards, searchable episode picker, player top bar, next-episode overlay, Continue Watching, and Downloads.
  - Fast searchable **Episode Picker** with range buckets (for 1,000+ episode series), instant jump-to-number, and sort order toggle, available both on the anime card and inside the player.
- **YouTube-Grade Native `AVPlayerLayer` Player**
  - **Shared app-level playback session**: minimize the player with the chevron button or start system **Picture-in-Picture** to keep watching while browsing the app, with a live Liquid Glass **mini-player bar** above the tab bar and seamless restore.
  - **Zero-tap binge watching**: instant autoplay from saved timestamp, resilient stall/interruption/foreground recovery with fresh stream re-resolve, and seamless in-player dub & episode switching.
  - **Smart OP/ED Skip**: native Liquid Glass skip pill with left-to-right animated countdown fill and inline cancel (`xmark`) to stay in manual mode; **AniSkip** (`api.aniskip.com`) + closest-duration sibling dub fallback + simplified active-by-default manual OP/ED slider editor with automatic smart scope.
  - **Gestures & Controls**: YouTube-style multi-tap seek (`10s → 15s → 20s…`), hold-to-speed (`1.25×–4×`) with horizontal drag control, pinch-to-fill edge-to-edge under Dynamic Island, smooth snap-free timeline scrubber with OP/ED zone markers, AirPlay, Now Playing / Lock Screen controls, and macOS keyboard shortcuts (`Space`, `←`/`→`, `↑`/`↓`, `F`, `S`, `N`, `P`, `Esc`).
- **Offline HLS Downloads & Watch Progress**
  - Downloads both AniLiberty and Kodik HLS streams into offline `.movpkg` packages via `AVAssetDownloadURLSession` (up to 2 concurrent downloads, persisted across relaunches).
  - **Look-ahead auto-downloads**: sliding window of upcoming episodes (`1…200`, default `50`) for subscribed titles, real on-disk storage calculation per episode/anime, one-tap force delete, and optional 24-hour post-watch auto-cleanup.
  - **Smart watch progress**: auto-infers earlier episodes as watched when completing a later episode, cancels obsolete queued downloads, displays Russian watch timestamps (`Сегодня в 21:10`, `Вчера в 19:45`), and supports optional **iCloud Drive** progress sync (`NSFileCoordinator`, never syncing video files).
- **Security & Privacy Hygiene**
  - Strict HTTPS-only host allowlists (`URLPolicy`), bounded streaming response sizes, downsampled disk/memory image cache (`ImageLoader`), canonicalized path containment before deleting downloaded assets, and zero third-party SDKs or analytics.

---

## Architecture

```text
AniShelf/
├── App/          # App entry point, Scene/Window wiring, Liquid Glass RootTabView
├── Core/         # Models, LibraryStore, PlaybackSession, PlayerEngines, MetadataMerger,
│                 # CleanupPlanner, ICloudProgressSync, URLPolicy, ImageLoader, DiskStore
├── Services/     # AniLibertyAPI, KodikService, AniSkipService, EpisodeMetadataService, DownloadManager
├── Views/        # CatalogView, DetailView, EpisodePickerView, PlayerView,
│                 # SkipTimingsEditorSheet, DownloadsView, LibraryView, SettingsView, LiquidGlass
└── Assets.xcassets/
AniShelfTests/    # 37 unit tests covering models, parsers, skip engines, downloads & playback state
design/icon/      # Reproducible Liquid Glass AppIcon generator (CoreGraphics Swift script)
project.yml       # XcodeGen specification (iOS + macOS targets)
```

---

## Requirements & Building Locally

### Prerequisites
- macOS with Xcode 16+ (tested with Xcode 26/27 SDKs)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

### 1. Generate the Xcode Project
```bash
# Optional: regenerate AppIcon assets
swift design/icon/generate_icons.swift

# Generate AniShelf.xcodeproj from project.yml
xcodegen generate
```

### 2. Build & Test Without Signing (Simulator & macOS)
```bash
# Run iOS Simulator unit tests
xcodebuild -project AniShelf.xcodeproj \
  -scheme AniShelf \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  CODE_SIGNING_ALLOWED=NO test

# Build macOS app
xcodebuild -project AniShelf.xcodeproj \
  -scheme AniShelfMac \
  -destination 'platform=macOS' \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGN_ENTITLEMENTS=AniShelf/AniShelfMac-Personal.entitlements \
  build
```

### 3. Install Signed Release Build on iPhone (Free Personal Team)
Free Apple Personal Teams cannot provision the iCloud capability. Use `AniShelf/AniShelf-Personal.entitlements` to build and install cleanly in local-only mode:

```bash
# 1. Build signed Release .app for iPhone
xcodebuild -project AniShelf.xcodeproj \
  -scheme AniShelf \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -allowProvisioningUpdates \
  DEVELOPMENT_TEAM=<YOUR_TEAM_ID> \
  CODE_SIGN_STYLE=Automatic \
  CODE_SIGN_ENTITLEMENTS=AniShelf/AniShelf-Personal.entitlements \
  -derivedDataPath build/DerivedDataRelease \
  build

# 2. Install to connected iPhone
xcrun devicectl device install app \
  --device <DEVICE_UDID> \
  build/DerivedDataRelease/Build/Products/Release-iphoneos/AniShelf.app
```

> **Note:** On a free Personal Team, Developer Mode must be enabled on iOS (*Settings → Privacy & Security → Developer Mode*) and the app must be re-signed every 7 days (keeping the same bundle identifier preserves your library, watch progress, and offline downloads).
> With a paid Apple Developer Program team, use the default `AniShelf/AniShelf.entitlements` and `AniShelf/AniShelfMac.entitlements` to enable iCloud Drive progress sync.

---

## Known Platform Limits

- **iOS Simulator**: Apple's `AVAssetDownloadURLSession` does not download HLS streams on the iOS Simulator (works on physical iPhone/iPad devices). Streaming playback works on both Simulator and devices.
- **Background Refresh**: `BGAppRefreshTask` on iOS is scheduled opportunistically by the system; opening the app always refreshes subscriptions immediately.

---

## Disclaimer & Credits

AniShelf is a personal open-source and educational project licensed under the [MIT License](LICENSE).
All anime catalog data, streams, translations, skip timings, and episode metadata are provided by third-party public services ([AniLiberty](https://aniliberty.top), [AniSkip](https://aniskip.com), [AniZip](https://ani.zip), and public Kodik embeds) and belong to their respective owners.
