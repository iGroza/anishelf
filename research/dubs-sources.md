# Research: Multi-Dub & Shachiburi Sources for AniShelf

Date: 2026-12-09
Target test case: **One Piece** (`Ван-Пис`, MAL/Shikimori ID `21`) with **Shachiburi** voice-over and full episode count (1100+ episodes).

## Summary Matrix

| Source | One Piece Episodes | Has Shachiburi? | Other Russian Dubs | Direct HLS/MP4 API (No Scraping)? | Auth / Token Required | Reliability & Notes |
|---|---|---|---|---|---|---|
| **AniLiberty** (`aniliberty.top/api/v1`, current) | 45 (re-dubbing from ep 1 since 2026-07) | No (AniLibria team only) | No (1 dub) | **Yes** — direct HLS `.m3u8` (480/720/1080) + OP/ED timestamps | None (public) | High; best free source for AniLibria releases & skip timings |
| **Anime365** (`smotret-anime.com/api`) | **1,185** (up to ep 1180, verified live) | **Yes** (`Shachiburi` & `AniMedia (Shachiburi)`, verified live on ep 500 & 1100) | **Yes** (Persona99, AniMedia, AnimeVost, SHIZA, AniMaunt, Wakanim, subs, etc.) | **Yes** — `/api/translations/embed/{id}` returns direct stream JSON (MP4/HLS) with user token | **Yes** — Anime365 account `access_token` (subscription required for HD/API playback; metadata is public) | **Recommended.** Official REST API, zero iframe scraping, native `AVPlayer` compatible |
| **Kodik** (`kodikapi.com`) | ~1,100+ | **Yes** (in Kodik DB) | **Yes** (dozens of studios) | **No** — official API returns **iframe-only** embed URLs; direct `.m3u8` requires scraping obfuscated JS | **Yes** — partner API token | Not recommended for native `AVPlayer` (scraping breaks frequently & violates ToS) |
| **AnimeVost / SovetRomantica** | Partial / studio-only | No | Own studio only | Mixed / unofficial | None | No Shachiburi |
| **Anixart** | Via Kodik/Sibnet | Only via Kodik iframe | Via Kodik | **No** (aggregator wrapping iframe players) | Unofficial mobile API | Fragile, relies on iframe extractors |

## Live API Verification Notes

### 1. Anime365 (`https://smotret-anime.com/api`)
- `GET /api/series?myAnimeListId=21` → returned `seriesId: 8762`, title `Ван-Пис`, **1,185 episodes** (latest `episodeInt: 1180`, uploaded `2026-09-27`).
- `GET /api/episodes/88727` (ep 500) → 30 translations including `id: 673327 | AniMedia (Shachiburi)`, `Persona99`, `SHIZA Project`, `AnimeVost`.
- `GET /api/episodes/334577` (ep 1100) → 19 translations including `id: 4905616 | Shachiburi`, `AnimeVost`, `Persona99`, `Freya & Nazel`, `AniMaunt`.
- `GET /api/translations/embed/5094425` (unauthenticated) → `HTTP 403 {"error":{"code":403,"message":"You should login first."}}`.
- With an authenticated Anime365 `access_token` (stored in iOS/macOS Keychain, never hardcoded in the repo), `/api/translations/embed/{id}` returns direct `stream` URLs (`height: 360/480/720/1080`, `urls: [...]`) playable directly in `AVPlayer` without any WebView or iframe scraping.
- **Rate limits & ToS**: Standard personal client usage is well within Anime365's API limits; requires a personal Anime365 subscription (~250 ₽/month) for HD streams.

### 2. Kodik (`https://kodikapi.com`)
- Catalog API (`/search?token=...&shikimori_id=21`) requires a partner token and returns only iframe embed links (`//kodik.info/seria/...`).
- Direct `.m3u8` extraction is unsupported by Kodik's API and requires reverse-engineering rotating JS obfuscation inside the iframe HTML, which breaks frequently and violates ToS.

### 3. Recommendation
Add **Anime365 (`smotret-anime.com/api`)** as an optional second source alongside AniLiberty (which stays the free default with OP/ED skip intervals). Users who enter their personal Anime365 credentials/token in Settings (saved in Keychain) unlock full multi-dub switching (including **Shachiburi** and full 1,180+ One Piece episodes) directly in the native `AVPlayer` with zero scraping.
