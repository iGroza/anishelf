<div align="center">
  <p><strong>English</strong> · <a href="README.ru.md">Русский</a></p>
  <img src="docs/screenshots/icon.png" width="112" height="112" alt="AniShelf App Icon" />
  <h1>AniShelf</h1>
  <p>
    <strong>Native SwiftUI anime client for iOS, iPadOS, and macOS</strong><br/>
    Crafted with Apple Liquid Glass, zero third-party dependencies, live RU/EN localization, custom accent themes, multi-source dubs, smart OP/ED skip, PiP mini-player, new-episode notifications, and offline HLS downloads.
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

| Catalog & Schedule | Detail & Dub Switcher | Episode Search & Ranges | Player & OP/ED | Downloads & Storage |
| :---: | :---: | :---: | :---: | :---: |
| <img src="docs/screenshots/ios-catalog.jpg" width="180" alt="iOS Catalog" /> | <img src="docs/screenshots/ios-detail-dubs.jpg" width="180" alt="iOS Detail & Dubs" /> | <img src="docs/screenshots/ios-episode-search.jpg" width="180" alt="iOS Episode Search" /> | <img src="docs/screenshots/ios-player.jpg" width="180" alt="iOS Player" /> | <img src="docs/screenshots/ios-downloads.jpg" width="180" alt="iOS Downloads" /> |

### macOS

<div align="center">
  <img src="docs/screenshots/macos-catalog.jpg" width="760" alt="macOS AniShelf" />
</div>

---

## Key Features

- **Apple Liquid Glass UI, Custom Accent Palette & Live RU/EN Localization**
  - Native iOS/macOS 26+ `.glassEffect(...)`, `GlassEffectContainer`, morphing filter chips, `.buttonStyle(.glass)` / `.glassProminent`, `.backgroundExtensionEffect()` hero backdrops, `tabBarMinimizeBehavior(.onScrollDown)`, and `tabViewBottomAccessory` mini-bar.
  - Graceful fallback to `.ultraThinMaterial` on iOS 17–25 / macOS 14–25 and automatic solid-surface adaptation for **Reduce Transparency**.
  - **Live Language Switcher** (`System / Русский / English`) and **8 curated Liquid Glass Accent Themes** (Teal, Indigo, Violet, Rose, Coral, Amber, Emerald, Sky) that apply instantly without restarting.
  - Custom Liquid Glass **AppIcon** (iOS Any / Dark / Tinted + full macOS squircle set), reproducibly generated via `design/icon/generate_icons.swift`.
- **Multi-Source Catalog, Dubs & Episode Metadata**
  - Combines **AniLiberty** (API v1) and **Kodik** (multi-dub translations with per-anime dub memory and on-demand HLS resolution).
  - Automatic **multi-source metadata merge** prioritizing the active source, falling back to sibling dubs and **AniZip** (`api.ani.zip`) for episode titles and runtimes — displayed across anime cards, searchable episode picker, player top bar, next-episode overlay, Continue Watching, and Downloads.
  - Fast searchable **Episode Picker** with range buckets (for 1,000+ episode series), instant jump-to-number, and sort order toggle, available both on the anime card and inside the player.
- **Shelf Airing Schedule & New-Episode Notifications**
  - **Next-episode countdowns & weekly Schedule** right inside *My Shelf* powered by batched keyless **AniList GraphQL** (`nextAiringEpisode`) with automatic fallback to AniLiberty release days.
  - **Two-layer local notifications**: instant alerts when a new episode appears in your preferred dub during foreground/background refresh + scheduled airing alerts from your ongoing shelf calendar, with tap-to-open directly to the anime card.
- **YouTube-Grade Native `AVPlayerLayer` Player**
  - **Persistent single-layer playback session**: minimize the player with the chevron button or enter system **Picture-in-Picture** (including automatic PiP on backgrounding) with zero black-screen flicker on restore, paired with a live Liquid Glass **mini-player bar**.
  - **Zero-tap binge watching**: instant autoplay from saved timestamp, resilient stall/interruption/foreground recovery, and seamless in-player dub & episode switching.
  - **Smart OP/ED Skip**: native Liquid Glass skip pill with animated left-to-right countdown fill and inline cancel (`xmark`) to stay in manual mode; **AniSkip** (`api.aniskip.com`) + closest-duration sibling dub fallback + simplified active-by-default manual OP/ED slider editor with automatic smart scope.
  - **Gestures & Controls**: YouTube-style multi-tap seek (`10s → 15s → 20s…`), hold-to-speed (`1.25×–4×`) with horizontal drag control, pinch-to-fill edge-to-edge under Dynamic Island, snap-free timeline scrubber with OP/ED zone markers, AirPlay, Now Playing / Lock Screen controls, and macOS keyboard shortcuts (`Space`, `←`/`→`, `↑`/`↓`, `F`, `S`, `N`, `P`, `Esc`).
- **Offline HLS Downloads, Background Hardening & iCloud Progress Sync**
  - Downloads both AniLiberty and Kodik HLS streams into offline `.movpkg` packages via `AVAssetDownloadURLSession` (up to 2 concurrent downloads, persisted across relaunches).
  - **Look-ahead auto-downloads**: sliding window of upcoming episodes (`1…200`, default `50`) for subscribed titles, real on-disk storage calculation per episode/anime, one-tap force delete, and optional 24-hour post-watch auto-cleanup.
  - **Background stability**: off-main-thread serial async JSON persistence, automatic poster memory-cache eviction on background/memory warnings, and clean `AVAudioSession` lifecycle management.
  - **Optional iCloud Drive Sync**: syncs watch progress JSON via `NSFileCoordinator` (downloaded videos stay strictly on-device and excluded from iCloud backups).
- **Security & Privacy Hygiene**
  - Strict HTTPS-only host allowlists (`URLPolicy`), bounded streaming response sizes, downsampled disk/memory image cache (`ImageLoader`), canonicalized sandbox path containment, and zero third-party SDKs or analytics.

---

## Architecture

```text
AniShelf/
├── AniShelfApp.swift # App entry point, Scene lifecycle, BGAppRefreshTask, macOS periodic refresh
├── Core/             # Models, Localization, LibraryStore, PlaybackSession, PlayerEngines,
│                     # MetadataMerger, CleanupPlanner, ICloudProgressSync, DiskStore
├── Services/         # AniLibertyAPI, KodikService, AniSkipService, EpisodeMetadataService,
│                     # AiringScheduleService, EpisodeNotificationService, ImageLoader, DownloadManager
├── Views/            # RootView, CatalogView, DetailView, EpisodePickerView, PlayerView,
│                     # SkipTimingsEditorSheet, LibraryView, DownloadsView, SettingsView, LiquidGlass
└── Assets.xcassets/
AniShelfTests/        # Unit tests covering models, parsers, skip engines, notifications, downloads & state
design/icon/          # Reproducible Liquid Glass AppIcon generator (CoreGraphics Swift script)
scripts/              # Ad-Hoc IPA export helper for sideloading / iMazing
project.yml           # XcodeGen specification (iOS + macOS targets)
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

### 3. Install Signed Release Build on iPhone

#### Option A — Ad-Hoc `.ipa` Export (Paid Apple Developer Team, e.g. for iMazing)
```bash
TEAM_ID=<YOUR_TEAM_ID> BUNDLE_ID=dev.igroza.AniShelf ./scripts/export-adhoc-ipa.sh
# Produces dist/AniShelf-iOS-AdHoc.ipa (with full iCloud Drive sync enabled)
```

#### Option B — Direct Install via `xcodebuild` + `devicectl` (Free Personal Team)
Free Apple Personal Teams cannot provision the iCloud capability. Use `AniShelf/AniShelf-Personal.entitlements` to build cleanly in local-only mode:

```bash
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

xcrun devicectl device install app \
  --device <DEVICE_UDID> \
  build/DerivedDataRelease/Build/Products/Release-iphoneos/AniShelf.app
```

---

## Disclaimer & Credits

AniShelf is a personal open-source and educational project licensed under the [MIT License](LICENSE).
All anime catalog data, streams, translations, skip timings, airing schedules, and episode metadata are provided by third-party public services ([AniLiberty](https://aniliberty.top), [AniList](https://anilist.co), [AniSkip](https://aniskip.com), [AniZip](https://ani.zip), and public Kodik embeds) and belong to their respective owners.
