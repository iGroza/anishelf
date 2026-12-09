import XCTest
@testable import AniShelf

final class AniShelfTests: XCTestCase {
    private var previousLanguage: AppLanguage = .system

    override func setUp() {
        super.setUp()
        previousLanguage = L10n.currentLanguage
        L10n.currentLanguage = .ru
    }

    override func tearDown() {
        L10n.currentLanguage = previousLanguage
        super.tearDown()
    }

    // MARK: - Helpers

    private func makeEpisode(
        id: String,
        ordinal: Double,
        hls720: String? = "https://cache-rfn.libria.fun/videos/media/ts/1/1/720/stream.m3u8",
        duration: Int? = 1440
    ) -> Episode {
        Episode(
            id: id,
            name: nil,
            ordinal: ordinal,
            hls480: nil,
            hls720: hls720,
            hls1080: nil,
            opening: nil,
            ending: nil,
            duration: duration
        )
    }

    private func makeAnime(id: Int = 100, episodes: [Episode]) -> Anime {
        Anime(
            id: id,
            name: AnimeName(main: "Тестовое аниме", english: "Test Anime"),
            poster: Poster(src: "/storage/releases/posters/100/poster.jpg", preview: nil, thumbnail: nil),
            description: "Описание",
            year: 2026,
            episodes: episodes,
            episodesTotal: episodes.count,
            isOngoing: true,
            publishDay: nil,
            genres: nil
        )
    }

    // MARK: - Look-ahead Planner

    func testLookAheadStartsFromEpisodeOneForNewAnime() {
        let episodes = (1...60).map { makeEpisode(id: "ep-\($0)", ordinal: Double($0)) }
        let anime = makeAnime(episodes: episodes)

        let defaultWindow = DownloadPlanner.window(anime: anime, progress: [:], limit: 50)
        XCTAssertEqual(defaultWindow.count, 50)
        XCTAssertEqual(defaultWindow.first?.id, "ep-1")
        XCTAssertEqual(defaultWindow.last?.id, "ep-50")
    }

    func testLookAheadSlidesWindowAfterLastWatchedIncludingSpecialsAndGaps() {
        let episodes = [
            makeEpisode(id: "ep-1", ordinal: 1),
            makeEpisode(id: "ep-2", ordinal: 2),
            makeEpisode(id: "ep-2.5", ordinal: 2.5),
            makeEpisode(id: "ep-3-unplayable", ordinal: 3, hls720: nil),
            makeEpisode(id: "ep-5", ordinal: 5),
            makeEpisode(id: "ep-6", ordinal: 6)
        ]
        let anime = makeAnime(episodes: episodes)
        let now = Date()
        let progress: [String: PlaybackProgress] = [
            "ep-2": PlaybackProgress(seconds: 1440, duration: 1440, completed: true, completedAt: now, updatedAt: now)
        ]

        let window = DownloadPlanner.window(anime: anime, progress: progress, limit: 2)
        XCTAssertEqual(window.map(\.id), ["ep-2.5", "ep-5"])
    }

    func testLookAheadClampsLimitBetweenOneAndTwoHundred() {
        let episodes = (1...250).map { makeEpisode(id: "ep-\($0)", ordinal: Double($0)) }
        let anime = makeAnime(episodes: episodes)

        XCTAssertEqual(DownloadPlanner.window(anime: anime, progress: [:], limit: 0).count, 1)
        XCTAssertEqual(DownloadPlanner.window(anime: anime, progress: [:], limit: -10).count, 1)
        XCTAssertEqual(DownloadPlanner.window(anime: anime, progress: [:], limit: 500).count, 200)
    }

    // MARK: - Auto-Cleanup Timing

    func testAutoCleanupDisabledByDefaultReturnsEmpty() {
        let prefs = Preferences()
        XCTAssertFalse(prefs.autoCleanupWatched)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let oldWatched = now.addingTimeInterval(-48 * 3600)
        let ep = makeEpisode(id: "ep-1", ordinal: 1)
        let anime = makeAnime(episodes: [ep])
        let record = DownloadRecord(
            id: ep.id, anime: anime, episode: ep,
            status: .completed, progress: 1, localPath: "com.apple.UserManagedAssets.123/ep.movpkg", automatic: true
        )
        let progress = [
            ep.id: PlaybackProgress(seconds: 1440, duration: 1440, completed: true, completedAt: oldWatched, updatedAt: oldWatched)
        ]

        let expired = CleanupPlanner.expiredEpisodeIDs(records: [record], progress: progress, now: now, enabled: false)
        XCTAssertTrue(expired.isEmpty)
    }

    func testAutoCleanupDeletesOnlyWatchedOlderThanOneDay() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let epOld = makeEpisode(id: "ep-old", ordinal: 1)
        let epExact24h = makeEpisode(id: "ep-24h", ordinal: 2)
        let epRecent = makeEpisode(id: "ep-recent", ordinal: 3)
        let epUnwatched = makeEpisode(id: "ep-unwatched", ordinal: 4)
        let epDownloading = makeEpisode(id: "ep-downloading", ordinal: 5)
        let anime = makeAnime(episodes: [epOld, epExact24h, epRecent, epUnwatched, epDownloading])

        let records = [
            DownloadRecord(id: epOld.id, anime: anime, episode: epOld, status: .completed, progress: 1, automatic: true),
            DownloadRecord(id: epExact24h.id, anime: anime, episode: epExact24h, status: .completed, progress: 1, automatic: true),
            DownloadRecord(id: epRecent.id, anime: anime, episode: epRecent, status: .completed, progress: 1, automatic: true),
            DownloadRecord(id: epUnwatched.id, anime: anime, episode: epUnwatched, status: .completed, progress: 1, automatic: true),
            DownloadRecord(id: epDownloading.id, anime: anime, episode: epDownloading, status: .downloading, progress: 0.5, automatic: true)
        ]

        let progress: [String: PlaybackProgress] = [
            epOld.id: PlaybackProgress(seconds: 1440, duration: 1440, completed: true, completedAt: now.addingTimeInterval(-90_000), updatedAt: now),
            epExact24h.id: PlaybackProgress(seconds: 1440, duration: 1440, completed: true, completedAt: now.addingTimeInterval(-86_400), updatedAt: now),
            epRecent.id: PlaybackProgress(seconds: 1440, duration: 1440, completed: true, completedAt: now.addingTimeInterval(-86_399), updatedAt: now),
            epUnwatched.id: PlaybackProgress(seconds: 400, duration: 1440, completed: false, completedAt: nil, updatedAt: now.addingTimeInterval(-200_000)),
            epDownloading.id: PlaybackProgress(seconds: 1440, duration: 1440, completed: true, completedAt: now.addingTimeInterval(-200_000), updatedAt: now)
        ]

        let expired = CleanupPlanner.expiredEpisodeIDs(records: records, progress: progress, now: now, enabled: true)
        XCTAssertEqual(expired, Set([epOld.id, epExact24h.id]))
    }

    // MARK: - iCloud Progress Conflict Resolution

    func testProgressMergePicksLatestUpdatedAtPerEpisode() {
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = Date(timeIntervalSince1970: 1_700_000_500)

        let local: [String: PlaybackProgress] = [
            "ep-local-only": PlaybackProgress(seconds: 120, duration: 1440, completed: false, updatedAt: t1),
            "ep-local-newer": PlaybackProgress(seconds: 900, duration: 1440, completed: false, updatedAt: t2),
            "ep-remote-newer": PlaybackProgress(seconds: 300, duration: 1440, completed: false, updatedAt: t1),
            "ep-tie": PlaybackProgress(seconds: 500, duration: 1440, completed: false, updatedAt: t2)
        ]
        let remote: [String: PlaybackProgress] = [
            "ep-remote-only": PlaybackProgress(seconds: 1440, duration: 1440, completed: true, completedAt: t1, updatedAt: t1),
            "ep-local-newer": PlaybackProgress(seconds: 200, duration: 1440, completed: false, updatedAt: t1),
            "ep-remote-newer": PlaybackProgress(seconds: 1440, duration: 1440, completed: true, completedAt: t2, updatedAt: t2),
            "ep-tie": PlaybackProgress(seconds: 1440, duration: 1440, completed: true, completedAt: t2, updatedAt: t2)
        ]

        let merged = ProgressSyncMerger.merge(local: local, remote: remote)
        XCTAssertEqual(merged.count, 5)
        XCTAssertEqual(merged["ep-local-only"]?.seconds, 120)
        XCTAssertEqual(merged["ep-remote-only"]?.completed, true)
        XCTAssertEqual(merged["ep-local-newer"]?.seconds, 900)
        XCTAssertEqual(merged["ep-remote-newer"]?.completed, true)
        XCTAssertEqual(merged["ep-tie"]?.completed, true)
    }

    // MARK: - URL Policy & Path Containment

    func testURLPolicyAllowlist() {
        // Allowed
        XCTAssertNotNil(URLPolicy.remote("https://aniliberty.top/api/v1/anime/catalog/releases", kind: .api))
        XCTAssertNotNil(URLPolicy.remote("https://aniliberty.top/storage/releases/posters/1/a.jpg", kind: .poster))
        XCTAssertNotNil(URLPolicy.remote("https://static-libria.weekstorm.one/poster.jpg", kind: .poster))
        XCTAssertNotNil(URLPolicy.remote("https://cache-rfn.libria.fun/videos/media/ts/1/1/720/a.m3u8", kind: .stream))

        // Rejected: non-HTTPS, credentials, custom port, IP, localhost, disallowed domains
        XCTAssertNil(URLPolicy.remote("http://aniliberty.top/api/v1/anime/catalog/releases", kind: .api))
        XCTAssertNil(URLPolicy.remote("https://user:pass@aniliberty.top/api/v1/test", kind: .api))
        XCTAssertNil(URLPolicy.remote("https://aniliberty.top:8443/api/v1/test", kind: .api))
        XCTAssertNil(URLPolicy.remote("https://127.0.0.1/video.m3u8", kind: .stream))
        XCTAssertNil(URLPolicy.remote("https://aniliberty.local/video.m3u8", kind: .stream))
        XCTAssertNil(URLPolicy.remote("https://evil.example.com/video.m3u8", kind: .stream))
        XCTAssertNil(URLPolicy.remote("https://aniliberty.top.evil.com/poster.jpg", kind: .poster))
        XCTAssertNil(URLPolicy.remote("https://cache-rfn.libria.fun/api/v1/releases", kind: .api))
    }

    func testDownloadPathContainmentRejectsTraversalAndForeignPaths() {
        let fakeSandbox = "/tmp/AniShelfTestContainer"
        let validManaged = URL(fileURLWithPath: "\(fakeSandbox)/Library/com.apple.UserManagedAssets.ABC/video.movpkg")
        let validCache = URL(fileURLWithPath: "\(fakeSandbox)/Library/Caches/com.apple.nsurlsessiond/Downloads/personal.anishelf.downloads.manual/asset.movpkg")
        let traversal = URL(fileURLWithPath: "\(fakeSandbox)/Library/com.apple.UserManagedAssets.ABC/../../../OtherApp/secret.txt")
        let outside = URL(fileURLWithPath: "/etc/passwd")
        let nonFile = URL(string: "https://example.com/video.movpkg")!

        XCTAssertEqual(
            DownloadManager.relativeAssetPath(for: validManaged, sandboxRoot: fakeSandbox),
            "Library/com.apple.UserManagedAssets.ABC/video.movpkg"
        )
        XCTAssertNotNil(DownloadManager.relativeAssetPath(for: validCache, sandboxRoot: fakeSandbox))
        XCTAssertNil(DownloadManager.relativeAssetPath(for: traversal, sandboxRoot: fakeSandbox))
        XCTAssertNil(DownloadManager.relativeAssetPath(for: outside, sandboxRoot: fakeSandbox))
        XCTAssertNil(DownloadManager.relativeAssetPath(for: nonFile, sandboxRoot: fakeSandbox))
    }

    // MARK: - API Fixture Decoding & Defensive Numbers

    func testDecodeCatalogFixture() throws {
        let data = try loadFixture("catalog-fixture")
        let page = try AnimeAPI.decode(CatalogPage.self, from: data)
        XCTAssertFalse(page.data.isEmpty)
        XCTAssertGreaterThan(page.meta.pagination.totalPages, 0)
        XCTAssertFalse(page.data[0].title.isEmpty)
        XCTAssertNotNil(page.data[0].posterURL)
    }

    func testDecodeDetailFixture() throws {
        let data = try loadFixture("detail-fixture")
        let anime = try AnimeAPI.decode(Anime.self, from: data)
        XCTAssertGreaterThan(anime.id, 0)
        XCTAssertFalse(anime.sortedEpisodes.isEmpty)
        let first = try XCTUnwrap(anime.sortedEpisodes.first)
        XCTAssertNotNil(first.streamURL(quality: .p720))
    }

    func testDecodeScheduleFixture() throws {
        let data = try loadFixture("schedule-fixture")
        let schedule = try AnimeAPI.decode([ScheduleEntry].self, from: data)
        XCTAssertFalse(schedule.isEmpty)
        XCTAssertFalse(schedule[0].release.title.isEmpty)
    }

    func testDefensiveDecodingOfExtremeNumbers() {
        let badEpisode = Episode(
            id: "bad",
            name: nil,
            ordinal: 1e100,
            hls480: nil,
            hls720: "https://cache-rfn.libria.fun/v.m3u8",
            hls1080: nil,
            opening: SkipInterval(start: 100, stop: 50),
            ending: SkipInterval(start: -5, stop: 999_999),
            duration: Int.max
        )
        let anime = makeAnime(episodes: [badEpisode])
        XCTAssertTrue(anime.sortedEpisodes.isEmpty)
        XCTAssertNil(badEpisode.safeDuration)
        XCTAssertNil(badEpisode.opening?.validRange)
        XCTAssertNil(badEpisode.ending?.validRange)
        XCTAssertEqual(badEpisode.title, "Серия ?")
    }

    // MARK: - Player Opening Skip, Ending Detection, Multi-Tap & Long-Press Engines

    func testPreferencesAutoSkipIntroAndOutroDefaultOn() {
        let prefs = Preferences()
        XCTAssertTrue(prefs.autoSkipIntro)
        XCTAssertTrue(prefs.autoSkipOutro)
    }

    func testOpeningSkipOnDetailFixtureAndGuards() throws {
        let data = try loadFixture("detail-fixture")
        let anime = try AnimeAPI.decode(Anime.self, from: data)
        let episodeWithOpening = try XCTUnwrap(anime.sortedEpisodes.first { $0.opening?.validRange != nil })
        let range = try XCTUnwrap(PlaybackIntervalEngine.openingRange(for: episodeWithOpening, duration: 1420))

        // Natural crossing into opening -> skip
        let action = PlaybackIntervalEngine.evaluate(
            time: range.lowerBound + 0.4,
            previousTime: range.lowerBound - 0.5,
            duration: 1420,
            episode: episodeWithOpening,
            isItemReady: true,
            isSeeking: false,
            autoSkipIntro: true,
            autoSkipOutro: true,
            alreadySkippedOpening: false,
            alreadyTriggeredEnding: false
        )
        XCTAssertEqual(action, .skipOpening(from: range.lowerBound, to: range.upperBound))

        // Already skipped -> no loop
        let second = PlaybackIntervalEngine.evaluate(
            time: range.lowerBound + 0.4,
            previousTime: range.lowerBound - 0.5,
            duration: 1420,
            episode: episodeWithOpening,
            isItemReady: true,
            isSeeking: false,
            autoSkipIntro: true,
            autoSkipOutro: true,
            alreadySkippedOpening: true,
            alreadyTriggeredEnding: false
        )
        XCTAssertEqual(second, .none)

        // Disabled in settings -> no skip
        let disabled = PlaybackIntervalEngine.evaluate(
            time: range.lowerBound + 0.4,
            previousTime: range.lowerBound - 0.5,
            duration: 1420,
            episode: episodeWithOpening,
            isItemReady: true,
            isSeeking: false,
            autoSkipIntro: false,
            autoSkipOutro: true,
            alreadySkippedOpening: false,
            alreadyTriggeredEnding: false
        )
        XCTAssertEqual(disabled, .none)
    }

    func testOpeningAutoSkipRootCauseGuards() {
        let epNormal = Episode(
            id: "op-normal", name: nil, ordinal: 1,
            hls480: nil, hls720: "https://cache-rfn.libria.fun/v.m3u8", hls1080: nil,
            opening: SkipInterval(start: 45, stop: 125), ending: nil, duration: 1500
        )
        let epStartZero = Episode(
            id: "op-zero", name: nil, ordinal: 8,
            hls480: nil, hls720: "https://cache-rfn.libria.fun/v.m3u8", hls1080: nil,
            opening: SkipInterval(start: 0, stop: 95), ending: nil, duration: 1445
        )
        let epAbsurd = Episode(
            id: "op-absurd", name: nil, ordinal: 9,
            hls480: nil, hls720: "https://cache-rfn.libria.fun/v.m3u8", hls1080: nil,
            opening: SkipInterval(start: 0, stop: 500), ending: nil, duration: 1445
        )

        // 1. Not-ready item must never skip (even when opening.start == 0)
        XCTAssertEqual(
            PlaybackIntervalEngine.evaluate(
                time: 0.2, previousTime: nil, duration: 1445, episode: epStartZero,
                isItemReady: false, isSeeking: false, autoSkipIntro: true, autoSkipOutro: true,
                alreadySkippedOpening: false, alreadyTriggeredEnding: false
            ),
            .none
        )

        // 2. Ready item with opening at 0s skips cleanly at start
        XCTAssertEqual(
            PlaybackIntervalEngine.evaluate(
                time: 0.5, previousTime: nil, duration: 1445, episode: epStartZero,
                isItemReady: true, isSeeking: false, autoSkipIntro: true, autoSkipOutro: true,
                alreadySkippedOpening: false, alreadyTriggeredEnding: false
            ),
            .skipOpening(from: 0, to: 95)
        )

        // 3. Seek in flight must not evaluate / double-skip
        XCTAssertEqual(
            PlaybackIntervalEngine.evaluate(
                time: 45.2, previousTime: 44.5, duration: 1500, episode: epNormal,
                isItemReady: true, isSeeking: true, autoSkipIntro: true, autoSkipOutro: true,
                alreadySkippedOpening: false, alreadyTriggeredEnding: false
            ),
            .none
        )

        // 4. Resuming inside OP (e.g. t=60) must NOT re-skip
        XCTAssertEqual(
            PlaybackIntervalEngine.evaluate(
                time: 60.5, previousTime: 60.0, duration: 1500, episode: epNormal,
                isItemReady: true, isSeeking: false, autoSkipIntro: true, autoSkipOutro: true,
                alreadySkippedOpening: false, alreadyTriggeredEnding: false
            ),
            .none
        )

        // 5. User scrubbing back from 130 -> 60 into OP must NOT re-skip
        XCTAssertEqual(
            PlaybackIntervalEngine.evaluate(
                time: 60.0, previousTime: 130.0, duration: 1500, episode: epNormal,
                isItemReady: true, isSeeking: false, autoSkipIntro: true, autoSkipOutro: true,
                alreadySkippedOpening: false, alreadyTriggeredEnding: false
            ),
            .none
        )

        // 6. Absurdly long OP (> 300s) is rejected
        XCTAssertNil(PlaybackIntervalEngine.openingRange(for: epAbsurd, duration: 1445))
    }

    func testDownloadStorageSizeAggregationAndRemoval() throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("AniShelfStorageTest-\(UUID().uuidString)", isDirectory: true)
        let movpkg = tempDir.appendingPathComponent("ep1.movpkg", isDirectory: true)
        try fm.createDirectory(at: movpkg, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let chunk1 = movpkg.appendingPathComponent("seg1.ts")
        let chunk2 = movpkg.appendingPathComponent("seg2.ts")
        try Data(repeating: 0xAA, count: 64 * 1024).write(to: chunk1)
        try Data(repeating: 0xBB, count: 32 * 1024).write(to: chunk2)

        let bytes = DownloadStorageCalculator.sizeBytes(at: movpkg)
        XCTAssertGreaterThanOrEqual(bytes, 96 * 1024)

        try fm.removeItem(at: movpkg)
        XCTAssertEqual(DownloadStorageCalculator.sizeBytes(at: movpkg), 0)
    }

    func testEndingDetectionExplicitAndFallbackAndInvalidEdgeCases() {
        // 1. Explicit ending.start with null stop (common in AniLiberty)
        let epOpenEnded = Episode(
            id: "ep-ending-open", name: nil, ordinal: 1,
            hls480: nil, hls720: "https://cache-rfn.libria.fun/v.m3u8", hls1080: nil,
            opening: nil, ending: SkipInterval(start: 1310, stop: nil), duration: 1420
        )
        XCTAssertEqual(PlaybackIntervalEngine.endingTriggerTime(for: epOpenEnded, duration: 1420), 1310)
        XCTAssertEqual(
            PlaybackIntervalEngine.evaluate(
                time: 1312, previousTime: 1311, duration: 1420, episode: epOpenEnded,
                isItemReady: true, isSeeking: false,
                autoSkipIntro: true, autoSkipOutro: true,
                alreadySkippedOpening: false, alreadyTriggeredEnding: false
            ),
            .finishAndAdvance(reason: .endingInterval)
        )

        // 2. Missing ending -> sensible fallback tail (last 15s) for full episodes
        let epNoEnding = makeEpisode(id: "ep-no-ending", ordinal: 2, duration: 1420)
        XCTAssertEqual(PlaybackIntervalEngine.endingTriggerTime(for: epNoEnding, duration: 1420), 1405)
        XCTAssertEqual(
            PlaybackIntervalEngine.evaluate(
                time: 1406, previousTime: 1405, duration: 1420, episode: epNoEnding,
                isItemReady: true, isSeeking: false,
                autoSkipIntro: true, autoSkipOutro: true,
                alreadySkippedOpening: false, alreadyTriggeredEnding: false
            ),
            .finishAndAdvance(reason: .fallbackTail)
        )

        // 3. Invalid intervals (start >= stop, beyond duration, negative) safely rejected
        let epBad = Episode(
            id: "ep-bad", name: nil, ordinal: 3,
            hls480: nil, hls720: "https://cache-rfn.libria.fun/v.m3u8", hls1080: nil,
            opening: SkipInterval(start: 300, stop: 200),
            ending: SkipInterval(start: 2000, stop: 2100),
            duration: 1420
        )
        XCTAssertNil(PlaybackIntervalEngine.openingRange(for: epBad, duration: 1420))
        // Falls back cleanly to last 15s since ending.start (2000) is beyond duration (1420)
        XCTAssertEqual(PlaybackIntervalEngine.endingTriggerTime(for: epBad, duration: 1420), 1405)

        // Short clip (< 3 min) with no ending does not misfire fallback
        XCTAssertNil(PlaybackIntervalEngine.endingTriggerTime(for: epNoEnding, duration: 90))
    }

    func testMultiTapSeekEngineProgression() {
        XCTAssertEqual(MultiTapSeekEngine.totalSeconds(forTapCount: 1), 0)
        XCTAssertEqual(MultiTapSeekEngine.totalSeconds(forTapCount: 2), 10)
        XCTAssertEqual(MultiTapSeekEngine.totalSeconds(forTapCount: 3), 15)
        XCTAssertEqual(MultiTapSeekEngine.totalSeconds(forTapCount: 4), 20)
        XCTAssertEqual(MultiTapSeekEngine.totalSeconds(forTapCount: 5), 25)
        XCTAssertEqual(MultiTapSeekEngine.incrementalDelta(forTapCount: 2), 10)
        XCTAssertEqual(MultiTapSeekEngine.incrementalDelta(forTapCount: 3), 5)
        XCTAssertEqual(MultiTapSeekEngine.incrementalDelta(forTapCount: 4), 5)
    }

    func testLongPressSpeedEngineDragSteps() {
        XCTAssertEqual(LongPressSpeedEngine.speed(forHorizontalDelta: 0), 2.0)
        XCTAssertEqual(LongPressSpeedEngine.speed(forHorizontalDelta: 45), 2.5)
        XCTAssertEqual(LongPressSpeedEngine.speed(forHorizontalDelta: 90), 3.0)
        XCTAssertEqual(LongPressSpeedEngine.speed(forHorizontalDelta: 300), 4.0)
        XCTAssertEqual(LongPressSpeedEngine.speed(forHorizontalDelta: -45), 1.5)
        XCTAssertEqual(LongPressSpeedEngine.speed(forHorizontalDelta: -200), 1.25)
    }

    // MARK: - Round 3: Failed-Status Path Fix, Episode Picker Engine, Multi-Dub Model

    func testDownloadPathContainmentAcceptsSignedDeviceBundleSubdirectory() {
        let fakeSandbox = "/tmp/AniShelfTestContainer"
        let managedAsset = URL(fileURLWithPath: "\(fakeSandbox)/Library/com.apple.UserManagedAssets.Lz2Nk0/Bleach_ep1.movpkg")
        let sessionAsset = URL(fileURLWithPath: "\(fakeSandbox)/Library/Caches/com.apple.nsurlsessiond/Downloads/any.bundle.id/CFNetworkDownload_abc.movpkg")
        let tmpAsset = URL(fileURLWithPath: "\(fakeSandbox)/tmp/stream_296.movpkg")
        let outsideAsset = URL(fileURLWithPath: "/private/var/mobile/OtherApp/asset.movpkg")
        let traversalAsset = URL(fileURLWithPath: "\(fakeSandbox)/Library/../../OtherApp/asset.movpkg")

        XCTAssertEqual(
            DownloadManager.relativeAssetPath(for: managedAsset, sandboxRoot: fakeSandbox),
            "Library/com.apple.UserManagedAssets.Lz2Nk0/Bleach_ep1.movpkg"
        )
        XCTAssertEqual(
            DownloadManager.relativeAssetPath(for: sessionAsset, sandboxRoot: fakeSandbox),
            "Library/Caches/com.apple.nsurlsessiond/Downloads/any.bundle.id/CFNetworkDownload_abc.movpkg"
        )
        XCTAssertEqual(
            DownloadManager.relativeAssetPath(for: tmpAsset, sandboxRoot: fakeSandbox),
            "tmp/stream_296.movpkg"
        )
        XCTAssertNil(DownloadManager.relativeAssetPath(for: outsideAsset, sandboxRoot: fakeSandbox))
        XCTAssertNil(DownloadManager.relativeAssetPath(for: traversalAsset, sandboxRoot: fakeSandbox))

        // Real iPhone /var vs /private/var symlink mismatch during willDownloadTo (before .movpkg exists)
        let privateSandbox = "/private/var/mobile/Containers/Data/Application/11111111-2222-3333-4444-555555555555"
        let varAsset = URL(fileURLWithPath: "/var/mobile/Containers/Data/Application/11111111-2222-3333-4444-555555555555/Library/com.apple.UserManagedAssets.Lz2Nk0/Bleach_ep1.movpkg")
        XCTAssertEqual(
            DownloadManager.relativeAssetPath(for: varAsset, sandboxRoot: privateSandbox),
            "Library/com.apple.UserManagedAssets.Lz2Nk0/Bleach_ep1.movpkg"
        )

        // Backwards compatibility: resolveAssetURL handles both sandbox-relative and legacy Library-relative paths
        let resolvedNew = DownloadManager.resolveAssetURL(
            relativePath: "Library/com.apple.UserManagedAssets.Lz2Nk0/Bleach_ep1.movpkg",
            sandboxRoot: privateSandbox
        )
        XCTAssertEqual(resolvedNew?.path, "\(privateSandbox)/Library/com.apple.UserManagedAssets.Lz2Nk0/Bleach_ep1.movpkg")

        let resolvedLegacy = DownloadManager.resolveAssetURL(
            relativePath: "com.apple.UserManagedAssets.Lz2Nk0/Bleach_ep1.movpkg",
            sandboxRoot: privateSandbox
        )
        XCTAssertEqual(resolvedLegacy?.path, "\(privateSandbox)/Library/com.apple.UserManagedAssets.Lz2Nk0/Bleach_ep1.movpkg")
        XCTAssertNil(DownloadManager.resolveAssetURL(relativePath: "../escape.movpkg", sandboxRoot: privateSandbox))

        // BRAIN-NOTE-22: Real iOS AVAssetDownloadDelegate passes a RELATIVE URL (scheme == nil, isFileURL == false)
        let iosRelativeURL = URL(string: "Library/com.apple.UserManagedAssets.Lz2Nk0/%D0%92%D0%B0%D0%BD-%D0%9F%D0%B8%D1%81%20%E2%80%94%20%D0%A1%D0%B5%D1%80%D0%B8%D1%8F%20296_3201DEBBB0B9B819.movpkg")!
        XCTAssertNil(iosRelativeURL.scheme)
        XCTAssertFalse(iosRelativeURL.isFileURL)
        let extractedRelative = DownloadManager.relativeAssetPath(for: iosRelativeURL, sandboxRoot: privateSandbox)
        XCTAssertNotNil(extractedRelative, "Real iOS relative URL from AVAssetDownloadDelegate must be accepted")
        XCTAssertTrue(extractedRelative?.hasPrefix("Library/com.apple.UserManagedAssets.Lz2Nk0/") == true)

        if let extractedRelative {
            let resolvedFromRelative = DownloadManager.resolveAssetURL(relativePath: extractedRelative, sandboxRoot: privateSandbox)
            XCTAssertNotNil(resolvedFromRelative)
            XCTAssertTrue(resolvedFromRelative?.path.hasPrefix("\(privateSandbox)/Library/com.apple.UserManagedAssets.Lz2Nk0/") == true)
        }

        // Also accept relative URL omitting "Library/" prefix (e.g. com.apple.UserManagedAssets.../ep.movpkg)
        let bareRelativeURL = URL(string: "com.apple.UserManagedAssets.Lz2Nk0/ep296.movpkg")!
        XCTAssertEqual(
            DownloadManager.relativeAssetPath(for: bareRelativeURL, sandboxRoot: privateSandbox),
            "Library/com.apple.UserManagedAssets.Lz2Nk0/ep296.movpkg"
        )

        // Still reject http:// and ../ traversal on relative URLs
        XCTAssertNil(DownloadManager.relativeAssetPath(for: URL(string: "http://evil.com/video.movpkg")!, sandboxRoot: privateSandbox))
        XCTAssertNil(DownloadManager.relativeAssetPath(for: URL(string: "../outside/video.movpkg")!, sandboxRoot: privateSandbox))

        // BRAIN-NOTE-23: Different iOS mount/container prefix between NSHomeDirectory() and AVAssetDownloadURLSession
        let mountMismatchURL = URL(fileURLWithPath: "/System/Volumes/Data/var/mobile/Containers/Data/Application/OTHER/Library/com.apple.UserManagedAssets.Lz2Nk0/ep296.movpkg")
        let extractedMount = DownloadManager.relativeAssetPath(for: mountMismatchURL, sandboxRoot: privateSandbox)
        XCTAssertEqual(extractedMount, "Library/com.apple.UserManagedAssets.Lz2Nk0/ep296.movpkg")
        if let extractedMount {
            XCTAssertEqual(
                DownloadManager.resolveAssetURL(relativePath: extractedMount, sandboxRoot: privateSandbox)?.path,
                "\(privateSandbox)/Library/com.apple.UserManagedAssets.Lz2Nk0/ep296.movpkg"
            )
        }
    }

    func testEpisodePickerRangesForLongAndMediumSeries() {
        let longEpisodes = (1...1185).map { makeEpisode(id: "ep-\($0)", ordinal: Double($0)) }
        let longBuckets = EpisodePickerEngine.rangeBuckets(for: longEpisodes)
        XCTAssertEqual(longBuckets.count, 12)
        XCTAssertEqual(longBuckets.first?.title, "1–100")
        XCTAssertEqual(longBuckets[1].title, "101–200")
        XCTAssertEqual(longBuckets.last?.title, "1101–1185")

        let mediumEpisodes = (1...45).map { makeEpisode(id: "op-\($0)", ordinal: Double($0)) }
        let mediumBuckets = EpisodePickerEngine.rangeBuckets(for: mediumEpisodes)
        XCTAssertEqual(mediumBuckets.count, 2)
        XCTAssertEqual(mediumBuckets.map(\.title), ["1–25", "26–45"])

        let shortEpisodes = (1...12).map { makeEpisode(id: "s-\($0)", ordinal: Double($0)) }
        XCTAssertTrue(EpisodePickerEngine.rangeBuckets(for: shortEpisodes).isEmpty)
    }

    func testEpisodePickerSearchJumpSortAndRecommendedTarget() {
        var episodes = (1...1100).map { makeEpisode(id: "ep-\($0)", ordinal: Double($0)) }
        episodes[1014].name = "Мугивара Луффи! Человек, который станет королём пиратов!"
        let buckets = EpisodePickerEngine.rangeBuckets(for: episodes)

        // Searching "1015" ignores active bucket (1-100) and finds ep 1015 across all 1100 episodes
        let numResults = EpisodePickerEngine.filter(episodes: episodes, query: "1015", range: buckets.first, sort: .ascending)
        XCTAssertEqual(numResults.first?.id, "ep-1015")

        // Jump-to-number parses "1015" and "серия 1015"
        XCTAssertEqual(EpisodePickerEngine.jumpTarget(in: episodes, query: "1015")?.id, "ep-1015")
        XCTAssertEqual(EpisodePickerEngine.jumpTarget(in: episodes, query: "серия 1015")?.id, "ep-1015")

        // Search by title substring
        let titleResults = EpisodePickerEngine.filter(episodes: episodes, query: "королём пиратов", range: buckets.first, sort: .ascending)
        XCTAssertEqual(titleResults.map(\.id), ["ep-1015"])

        // Descending sort within bucket 1-100
        let desc = EpisodePickerEngine.filter(episodes: episodes, query: "", range: buckets.first, sort: .descending)
        XCTAssertEqual(desc.first?.id, "ep-100")
        XCTAssertEqual(desc.last?.id, "ep-1")

        // Recommended auto-scroll target: prefers current > in-progress > next unwatched
        let now = Date()
        let progress: [String: PlaybackProgress] = [
            "ep-1": PlaybackProgress(seconds: 1400, duration: 1400, completed: true, completedAt: now, updatedAt: now),
            "ep-2": PlaybackProgress(seconds: 500, duration: 1400, completed: false, updatedAt: now)
        ]
        XCTAssertEqual(EpisodePickerEngine.recommendedScrollTarget(in: episodes, currentEpisodeID: "ep-50", progress: progress), "ep-50")
        XCTAssertEqual(EpisodePickerEngine.recommendedScrollTarget(in: episodes, currentEpisodeID: nil, progress: progress), "ep-2")
    }

    func testMultiDubModelSelectionAndFallback() {
        let ep1 = makeEpisode(id: "al-1", ordinal: 1)
        let sh1 = makeEpisode(id: "sh-1", ordinal: 1)
        let sh2 = makeEpisode(id: "sh-2", ordinal: 2)

        var anime = makeAnime(id: 10290, episodes: [ep1])
        XCTAssertEqual(anime.availableDubs.count, 1)
        XCTAssertEqual(anime.resolvedDub(preferredID: nil).title, "AniLibria")

        anime.dubs = [
            DubTrack(id: "aniliberty", title: "AniLibria", source: "AniLiberty", episodes: [ep1]),
            DubTrack(id: "shachiburi", title: "Shachiburi", source: "Anime365", episodes: [sh1, sh2])
        ]
        XCTAssertEqual(anime.resolvedDub(preferredID: "shachiburi").title, "Shachiburi")
        XCTAssertEqual(anime.resolvedDub(preferredID: "shachiburi").sortedEpisodes.count, 2)
        XCTAssertEqual(anime.resolvedDub(preferredID: "unknown-id").title, "AniLibria")
    }

    func testKodikParsersAndURLAllowlist() {
        let html = """
        <div class="serial-translations-box"><select>
          <option value="828" data-id="828" data-translation-type="voice" data-media-id="52881" data-media-hash="abc123" data-media-type="serial" data-title="Shachiburi" data-episode-count="1069-1180">Shachiburi (1069-1180 эп.)</option>
          <option value="739" data-id="739" data-translation-type="voice" data-media-id="11111" data-media-hash="def456" data-media-type="serial" data-title="Animedia" data-episode-count="1-1122">Animedia (1-1122 эп.)</option>
        </select></div>
        """
        let tracks = KodikService.parseTranslations(from: html, shikimoriID: 21)
        XCTAssertEqual(tracks.count, 2)
        XCTAssertEqual(tracks[0].title, "Shachiburi")
        XCTAssertEqual(tracks[0].episodes.first?.ordinal, 1069)
        XCTAssertEqual(tracks[0].episodes.last?.ordinal, 1180)
        XCTAssertEqual(tracks[1].title, "Animedia")
        XCTAssertEqual(tracks[1].episodes.count, 1122)

        // Caesar + base64 URL decoding
        let plain = "//cloud2.solodcdn.com/useruploads/abc/720.mp4:hls:manifest.m3u8"
        let b64 = Data(plain.utf8).base64EncodedString()
        // Rotate letters by 8 so shift 18 decodes it
        let rotated = String(b64.unicodeScalars.map { s -> Character in
            let v = s.value
            if v >= 65 && v <= 90 { return Character(UnicodeScalar(((Int(v) - 65 + 8) % 26) + 65)!) }
            if v >= 97 && v <= 122 { return Character(UnicodeScalar(((Int(v) - 97 + 8) % 26) + 97)!) }
            return Character(s)
        })
        XCTAssertEqual(KodikService.decodeKodikURL(rotated), plain)

        // Skip intervals parsing
        let skips = KodikService.parseSkipIntervals(from: #"parseSkipButton("01:30-03:00,21:10-22:40")"#)
        XCTAssertEqual(skips.count, 2)
        XCTAssertEqual(skips[0].start, 90)
        XCTAssertEqual(skips[0].stop, 180)

        // Kodik hosts in URLPolicy
        XCTAssertNotNil(URLPolicy.remote("https://kodik-api.com/get-player", kind: .api))
        XCTAssertNotNil(URLPolicy.remote("https://kodikplayer.com/serial/52881/abc/720p", kind: .api))
        XCTAssertNotNil(URLPolicy.remote("https://cloud2.solodcdn.com/useruploads/a/720.mp4:hls:manifest.m3u8", kind: .stream))
        XCTAssertNotNil(URLPolicy.remote("https://cloud.kodik-storage.com/useruploads/a/720.mp4:hls:manifest.m3u8", kind: .stream))
    }

    // MARK: - Regression: Launch Crash (Recursive dispatch_once in LibraryStore.init)

    @MainActor
    func testLibraryStoreInitWithAutoCleanupEnabledDoesNotDeadlockOrClobberSnapshot() throws {
        let testFile = "library-regression-\(UUID().uuidString).json"
        let fileURL = DiskStore.directory.appendingPathComponent(testFile)
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let checkedAt = Date(timeIntervalSince1970: 1_796_800_000)
        let ep = makeEpisode(id: "op-1", ordinal: 1)
        let anime = makeAnime(id: 10290, episodes: [ep])
        let snapshot = LibraryStore.Snapshot(
            subscriptions: [Subscription(anime: anime)],
            progress: [
                ep.id: PlaybackProgress(seconds: 600, duration: 1500, completed: false, updatedAt: checkedAt)
            ],
            preferences: Preferences(
                quality: .p1080,
                allowsCellular: false,
                lookAhead: 75,
                autoPlayNext: true,
                autoSkipIntro: true,
                autoSkipOutro: false,
                autoCleanupWatched: true
            ),
            lastChecked: checkedAt,
            preferredDubByAnime: [10290: "kodik-828"]
        )
        try DiskStore.write(snapshot, name: testFile)

        // Previously, assigning `preferences = saved.preferences` inside init() fired didSet
        // -> DownloadManager.shared.runAutoCleanup() -> LibraryStore.shared (recursive dispatch_once trap)
        // AND called save() before lastChecked & preferredDubByAnime were restored.
        let store = LibraryStore(storageName: testFile, startICloudSync: false)

        XCTAssertEqual(store.preferences.autoCleanupWatched, true)
        XCTAssertEqual(store.preferences.lookAhead, 75)
        XCTAssertEqual(store.preferences.quality, .p1080)
        XCTAssertEqual(store.lastChecked, checkedAt)
        XCTAssertEqual(store.preferredDubID(for: 10290), "kodik-828")
        XCTAssertEqual(store.subscriptions.count, 1)

        // Confirm disk file was NOT clobbered during init()
        let onDisk = try XCTUnwrap(DiskStore.read(LibraryStore.Snapshot.self, name: testFile))
        XCTAssertEqual(onDisk.lastChecked, checkedAt)
        XCTAssertEqual(onDisk.preferredDubByAnime?[10290], "kodik-828")
    }

    // MARK: - Regression: BRAIN-NOTE-8 Kodik Dubs Preserved Across AniLiberty Refresh

    @MainActor
    func testUpdateAnimePreservesCachedKodikDubsAndStaysOnPreferredDub() throws {
        let testFile = "library-dubs-regression-\(UUID().uuidString).json"
        let fileURL = DiskStore.directory.appendingPathComponent(testFile)
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let alEp1 = makeEpisode(id: "al-1", ordinal: 1)
        let alEp2 = makeEpisode(id: "al-2", ordinal: 2)
        let animediaEps = [makeEpisode(id: "k739-1", ordinal: 1, hls720: nil), makeEpisode(id: "k739-500", ordinal: 500, hls720: nil)]
        let shachiEps = [makeEpisode(id: "k828-1069", ordinal: 1069, hls720: nil)]

        var initial = makeAnime(id: 10290, episodes: [alEp1])
        initial.dubs = [
            DubTrack(id: "aniliberty-default", title: "AniLibria", source: "AniLiberty", episodes: [alEp1]),
            DubTrack(id: "kodik-739", title: "Animedia", source: "Kodik", episodes: animediaEps),
            DubTrack(id: "kodik-828", title: "Shachiburi", source: "Kodik", episodes: shachiEps)
        ]

        let store = LibraryStore(storageName: testFile, startICloudSync: false)
        store.subscribe(initial)
        store.setPreferredDub("kodik-739", for: 10290)

        // Simulate AniLiberty refresh returning dubs == nil with a new episode (alEp2)
        let freshFromAniLiberty = makeAnime(id: 10290, episodes: [alEp1, alEp2])
        XCTAssertNil(freshFromAniLiberty.dubs)
        store.updateAnime(freshFromAniLiberty)

        let updated = try XCTUnwrap(store.subscriptions.first(where: { $0.id == 10290 })?.anime)
        XCTAssertEqual(updated.availableDubs.count, 3)
        XCTAssertEqual(updated.availableDubs.first(where: { $0.id == "aniliberty-default" })?.sortedEpisodes.count, 2)
        XCTAssertEqual(store.resolvedDub(for: updated).id, "kodik-739")
        XCTAssertEqual(store.resolvedDub(for: updated).sortedEpisodes.count, 2)

        // Reload from disk to confirm persistence
        let reloaded = LibraryStore(storageName: testFile, startICloudSync: false)
        let persisted = try XCTUnwrap(reloaded.subscriptions.first(where: { $0.id == 10290 })?.anime)
        XCTAssertEqual(persisted.availableDubs.count, 3)
        XCTAssertEqual(reloaded.resolvedDub(for: persisted).id, "kodik-739")
    }

    // MARK: - BRAIN-NOTE-9 & BRAIN-NOTE-10 Unit Tests

    @MainActor
    func testAutoInferEarlierWatchedEpisodesPreservesExistingTimestamps() {
        let testFile = "library-infer-\(UUID().uuidString).json"
        let fileURL = DiskStore.directory.appendingPathComponent(testFile)
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let eps = (1...5).map { makeEpisode(id: "inf-\($0)", ordinal: Double($0)) }
        let anime = makeAnime(id: 9999, episodes: eps)
        let store = LibraryStore(storageName: testFile, startICloudSync: false)
        store.subscribe(anime)

        // Mark ep 1 watched first and record its original timestamp
        store.markWatched(eps[0], in: anime)
        let originalEp1CompletedAt = store.progress[eps[0].id]?.completedAt

        // Complete ep 4 -> ep 2 & ep 3 should be auto-inferred as watched, ep 1 keeps original completedAt, ep 5 unwatched
        store.markWatched(eps[3], in: anime)
        XCTAssertEqual(store.progress[eps[0].id]?.completed, true)
        XCTAssertEqual(store.progress[eps[0].id]?.completedAt, originalEp1CompletedAt)
        XCTAssertEqual(store.progress[eps[1].id]?.completed, true)
        XCTAssertEqual(store.progress[eps[2].id]?.completed, true)
        XCTAssertEqual(store.progress[eps[3].id]?.completed, true)
        XCTAssertNil(store.progress[eps[4].id])
    }

    func testWatchTimestampFormatterTodayYesterdayAndInProgress() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 21, minute: 30))!
        let todayWatch = cal.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 20, minute: 15))!
        let yesterdayWatch = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 18, minute: 5))!

        let completedToday = PlaybackProgress(seconds: 1400, duration: 1400, completed: true, completedAt: todayWatch, updatedAt: todayWatch)
        XCTAssertEqual(WatchTimestampFormatter.label(for: completedToday, now: now, calendar: cal), "Просмотрено · сегодня, 20:15")

        let completedYesterday = PlaybackProgress(seconds: 1400, duration: 1400, completed: true, completedAt: yesterdayWatch, updatedAt: yesterdayWatch)
        XCTAssertEqual(WatchTimestampFormatter.label(for: completedYesterday, now: now, calendar: cal), "Просмотрено · вчера, 18:05")

        let inProgress = PlaybackProgress(seconds: 500, duration: 1400, completed: false, completedAt: nil, updatedAt: todayWatch)
        XCTAssertEqual(WatchTimestampFormatter.label(for: inProgress, now: now, calendar: cal), "Смотрели · сегодня, 20:15")
    }

    func testAniSkipParsingAndSkipTimingsResolutionPriority() {
        let json = """
        {
          "found": true,
          "results": [
            { "interval": { "startTime": 10.958, "endTime": 130.333 }, "skipType": "op" },
            { "interval": { "startTime": 1320.0, "endTime": 1410.0 }, "skipType": "ed" }
          ]
        }
        """
        let aniSkip = AniSkipService.parseResponse(data: Data(json.utf8))
        XCTAssertEqual(aniSkip.opening?.start, 10.958)
        XCTAssertEqual(aniSkip.opening?.stop, 130.333)
        XCTAssertEqual(aniSkip.ending?.start, 1320.0)
        XCTAssertEqual(aniSkip.ending?.stop, 1410.0)

        let srcOp = SkipInterval(start: 45, stop: 125)
        let sibling = SiblingSkipCandidate(
            dubTitle: "SiblingDub",
            duration: 1440,
            opening: SkipInterval(start: 35, stop: 120),
            ending: SkipInterval(start: 1300, stop: 1390)
        )
        let dubFallback = CustomSkipOverride(opening: SkipInterval(start: 20, stop: 110), ending: SkipInterval(start: 1340, stop: 1430))
        let epOverride = CustomSkipOverride(opening: SkipInterval(start: 15, stop: 105), ending: nil)

        // Priority 1: manual episode override wins over AniSkip, source, sibling, dub fallback
        let r1 = SkipTimingsResolver.resolve(
            episodeOverride: epOverride,
            dubOverride: dubFallback,
            aniSkip: aniSkip,
            sourceOpening: srcOp,
            sourceEnding: nil,
            currentDuration: 1440,
            siblingCandidates: [sibling]
        )
        XCTAssertEqual(r1.opening?.start, 15)
        XCTAssertEqual(r1.openingSource, .manualEpisode)
        XCTAssertEqual(r1.ending?.start, 1320.0)
        XCTAssertEqual(r1.endingSource, .aniSkip)

        // Priority 2: AniSkip wins over source, sibling, and manual dub fallback template
        let r2 = SkipTimingsResolver.resolve(
            episodeOverride: nil,
            dubOverride: dubFallback,
            aniSkip: aniSkip,
            sourceOpening: srcOp,
            sourceEnding: nil,
            currentDuration: 1440,
            siblingCandidates: [sibling]
        )
        XCTAssertEqual(r2.opening?.start, 10.958)
        XCTAssertEqual(r2.openingSource, .aniSkip)

        // Priority 3: source wins over sibling and manual dub fallback template
        let r3 = SkipTimingsResolver.resolve(
            episodeOverride: nil,
            dubOverride: dubFallback,
            aniSkip: nil,
            sourceOpening: srcOp,
            sourceEnding: nil,
            currentDuration: 1440,
            siblingCandidates: [sibling]
        )
        XCTAssertEqual(r3.opening?.start, 45)
        XCTAssertEqual(r3.openingSource, .source)

        // Priority 4: closest-duration sibling dub wins over manual dub fallback template
        let r4 = SkipTimingsResolver.resolve(
            episodeOverride: nil,
            dubOverride: dubFallback,
            aniSkip: nil,
            sourceOpening: nil,
            sourceEnding: nil,
            currentDuration: 1440,
            siblingCandidates: [sibling]
        )
        XCTAssertEqual(r4.opening?.start, 35)
        XCTAssertEqual(r4.openingSource, .borrowedDub("SiblingDub"))

        // Priority 5: manual dub fallback template fills gaps when no episode/AniSkip/source/sibling timings exist
        let r5 = SkipTimingsResolver.resolve(
            episodeOverride: nil,
            dubOverride: dubFallback,
            aniSkip: nil,
            sourceOpening: nil,
            sourceEnding: nil,
            currentDuration: 1440,
            siblingCandidates: []
        )
        XCTAssertEqual(r5.opening?.start, 20)
        XCTAssertEqual(r5.openingSource, .manualDub)
        XCTAssertEqual(r5.ending?.start, 1340)
        XCTAssertEqual(r5.endingSource, .manualDub)

        // API allowlist includes api.aniskip.com
        XCTAssertNotNil(URLPolicy.remote("https://api.aniskip.com/v2/skip-times/21/1070?types=op&types=ed&episodeLength=0", kind: .api))
    }

    func testPlaybackRecoveryGuardBoundedRetriesAndHealthyReset() {
        var guardState = PlaybackRecoveryGuard(maxAttempts: 3)

        let a1 = guardState.requestRecovery(currentTime: 425.5)
        XCTAssertTrue(a1.shouldRetry)
        XCTAssertEqual(a1.resumeTime, 425.5)
        XCTAssertEqual(a1.attemptNumber, 1)

        let a2 = guardState.requestRecovery(currentTime: Double.nan)
        XCTAssertTrue(a2.shouldRetry)
        XCTAssertEqual(a2.resumeTime, 425.5) // preserves last valid resume time
        XCTAssertEqual(a2.attemptNumber, 2)

        let a3 = guardState.requestRecovery(currentTime: 426.0)
        XCTAssertTrue(a3.shouldRetry)
        XCTAssertEqual(a3.attemptNumber, 3)

        let a4 = guardState.requestRecovery(currentTime: 426.0)
        XCTAssertFalse(a4.shouldRetry)

        // Returning to healthy playback resets retry counter
        guardState.markPlaybackHealthy()
        let afterHealthy = guardState.requestRecovery(currentTime: 510.0)
        XCTAssertTrue(afterHealthy.shouldRetry)
        XCTAssertEqual(afterHealthy.attemptNumber, 1)
        XCTAssertEqual(afterHealthy.resumeTime, 510.0)
    }

    func testClosestDurationSiblingDubAndAniSkipFallback() {
        // 1. Sibling dub closest-duration fallback: currentDuration = 1440 should pick 1438 over 1320 and 1560
        let siblings = [
            SiblingSkipCandidate(
                dubTitle: "ShortDub",
                duration: 1320,
                opening: SkipInterval(start: 10, stop: 90),
                ending: SkipInterval(start: 1200, stop: 1290)
            ),
            SiblingSkipCandidate(
                dubTitle: "AniLibria",
                duration: 1438,
                opening: SkipInterval(start: 45, stop: 125),
                ending: SkipInterval(start: 1330, stop: 1420)
            ),
            SiblingSkipCandidate(
                dubTitle: "LongDub",
                duration: 1560,
                opening: SkipInterval(start: 80, stop: 170),
                ending: SkipInterval(start: 1450, stop: 1540)
            )
        ]

        let resolved = SkipTimingsResolver.resolve(
            episodeOverride: nil,
            dubOverride: nil,
            aniSkip: nil,
            sourceOpening: nil,
            sourceEnding: nil,
            currentDuration: 1440,
            siblingCandidates: siblings
        )
        XCTAssertEqual(resolved.opening?.start, 45)
        XCTAssertEqual(resolved.opening?.stop, 125)
        XCTAssertEqual(resolved.openingSource, .borrowedDub("AniLibria"))
        XCTAssertEqual(resolved.ending?.start, 1330)
        XCTAssertEqual(resolved.endingSource, .borrowedDub("AniLibria"))

        // 2. AniSkip multiple candidates: picks episodeLength closest to targetDuration (1440 -> 1438 over 1300)
        let multiAniSkipJSON = """
        {
          "found": true,
          "results": [
            { "interval": { "startTime": 5.0, "endTime": 95.0 }, "skipType": "op", "episodeLength": 1300.0 },
            { "interval": { "startTime": 42.0, "endTime": 132.0 }, "skipType": "op", "episodeLength": 1438.0 }
          ]
        }
        """
        let parsed = AniSkipService.parseResponse(data: Data(multiAniSkipJSON.utf8), targetDuration: 1440)
        XCTAssertEqual(parsed.opening?.start, 42.0)
        XCTAssertEqual(parsed.opening?.stop, 132.0)
    }

    func testSkipPillStateMachineCountdownCancelToManualAndAutoSkipOff() {
        let ep = Episode(
            id: "skip-pill-ep", name: nil, ordinal: 1,
            hls480: nil, hls720: "https://cache-rfn.libria.fun/v.m3u8", hls1080: nil,
            opening: SkipInterval(start: 45, stop: 125), ending: nil, duration: 1500
        )

        // 1. Entering OP with auto-skip ON -> .autoCountdown; Cancel -> .manualOnly until OP ends -> .hidden
        var sm = SkipPillStateMachine(countdownDuration: 3.5)
        XCTAssertNil(sm.update(time: 45.2, previousTime: 44.8, duration: 1500, episode: ep, isItemReady: true, isSeeking: false, isPlaying: true, autoSkipIntro: true, autoSkipOutro: true, tickDelta: 0.1))
        XCTAssertTrue(sm.phase.isAutoCountingDown)
        XCTAssertEqual(sm.phase.kind, .opening)

        // Advance 1.75s -> ~50% progress
        XCTAssertNil(sm.update(time: 47.0, previousTime: 45.2, duration: 1500, episode: ep, isItemReady: true, isSeeking: false, isPlaying: true, autoSkipIntro: true, autoSkipOutro: true, tickDelta: 1.75))
        XCTAssertEqual(sm.phase.countdownProgress, 0.5, accuracy: 0.01)

        // Tap Cancel (xmark) -> transitions to .manualOnly, clears progress, stays visible throughout [45, 125)
        sm.cancelAutoSkip()
        XCTAssertEqual(sm.phase, .manualOnly(kind: .opening, target: 125))
        XCTAssertNil(sm.update(time: 90.0, previousTime: 89.5, duration: 1500, episode: ep, isItemReady: true, isSeeking: false, isPlaying: true, autoSkipIntro: true, autoSkipOutro: true, tickDelta: 0.5))
        XCTAssertEqual(sm.phase, .manualOnly(kind: .opening, target: 125))

        // Exiting OP (>= 125) -> .hidden
        XCTAssertNil(sm.update(time: 125.1, previousTime: 124.8, duration: 1500, episode: ep, isItemReady: true, isSeeking: false, isPlaying: true, autoSkipIntro: true, autoSkipOutro: true, tickDelta: 0.3))
        XCTAssertEqual(sm.phase, .hidden)

        // 2. Completing countdown -> returns .opening to trigger skip and hides pill
        var sm2 = SkipPillStateMachine(countdownDuration: 3.5)
        XCTAssertNil(sm2.update(time: 45.1, previousTime: 44.9, duration: 1500, episode: ep, isItemReady: true, isSeeking: false, isPlaying: true, autoSkipIntro: true, autoSkipOutro: true, tickDelta: 0.1))
        XCTAssertEqual(sm2.update(time: 48.6, previousTime: 45.1, duration: 1500, episode: ep, isItemReady: true, isSeeking: false, isPlaying: true, autoSkipIntro: true, autoSkipOutro: true, tickDelta: 3.5), .opening)
        XCTAssertEqual(sm2.phase, .hidden)

        // 3. Entering OP with auto-skip OFF -> .manualOnly until OP ends
        var sm3 = SkipPillStateMachine(countdownDuration: 3.5)
        XCTAssertNil(sm3.update(time: 45.1, previousTime: 44.9, duration: 1500, episode: ep, isItemReady: true, isSeeking: false, isPlaying: true, autoSkipIntro: false, autoSkipOutro: false, tickDelta: 0.1))
        XCTAssertEqual(sm3.phase, .manualOnly(kind: .opening, target: 125))
    }

    // MARK: - BRAIN-NOTE-14: AniZip Parsing & Multi-Source Metadata Enrichment

    func testAniZipParsingAndMetadataMergerPriority() {
        let aniZipJSON = """
        {
          "episodeCount": 1184,
          "episodes": {
            "1": {
              "title": { "en": "I'm Luffy!", "ru": "Я — Луффи!" },
              "runtime": 25
            },
            "293": {
              "title": {
                "ja": "泡使いカリファ!",
                "en": "Bubble Master Kalifa!",
                "ru": "Повелительница пузырей Калифа! Нами в мыльной ловушке",
                "x-jat": "Awa Tsukai Kalifa!"
              },
              "runtime": 25,
              "length": 25
            },
            "294": {
              "title": { "en": "Resounding Bad News!", "x-jat": "Hibikiwataru Kyouhou!" },
              "length": 24
            },
            "S1": {
              "title": { "en": "Special" },
              "runtime": 45
            }
          }
        }
        """
        let meta = EpisodeMetadataService.parseAniZip(data: Data(aniZipJSON.utf8))
        XCTAssertEqual(meta.episodeCount, 1184)
        XCTAssertEqual(meta.episodes[293]?.title, "Повелительница пузырей Калифа! Нами в мыльной ловушке")
        XCTAssertEqual(meta.episodes[293]?.durationSeconds, 1500)
        XCTAssertEqual(meta.episodes[294]?.title, "Resounding Bad News!")
        XCTAssertEqual(meta.episodes[294]?.durationSeconds, 1440)
        XCTAssertNil(meta.episodes[0]) // S1 skipped

        // Priority: current episode > sibling dub (AniLibria) > AniZip
        var alEp1 = makeEpisode(id: "al-1", ordinal: 1, duration: 1505)
        alEp1.name = "Я — Луффи! Будущий король пиратов! (AniLibria)"

        let kodikEp1 = makeEpisode(id: "k-1", ordinal: 1, hls720: nil, duration: nil) // inherits AniLibria
        var kodikEp2 = makeEpisode(id: "k-2", ordinal: 2, hls720: nil, duration: 1480)
        kodikEp2.name = "Собственное название текущей озвучки" // MUST NOT be overwritten
        let kodikEp293 = makeEpisode(id: "k-293", ordinal: 293, hls720: nil, duration: nil) // inherits AniZip ru
        let kodikEp294 = makeEpisode(id: "k-294", ordinal: 294, hls720: nil, duration: nil) // inherits AniZip en

        var anime = makeAnime(id: 10290, episodes: [alEp1])
        anime.episodesTotal = nil
        anime.dubs = [
            DubTrack(id: "aniliberty-default", title: "AniLibria", source: "AniLiberty", episodes: [alEp1]),
            DubTrack(id: "kodik-739", title: "Animedia", source: "Kodik", episodes: [kodikEp1, kodikEp2, kodikEp293, kodikEp294])
        ]

        let enriched = MetadataMerger.enrich(anime: anime, external: meta)
        XCTAssertEqual(enriched.episodesTotal, 1184)

        let animedia = enriched.dubs!.first(where: { $0.id == "kodik-739" })!.episodes
        XCTAssertEqual(animedia[0].name, "Я — Луффи! Будущий король пиратов! (AniLibria)")
        XCTAssertEqual(animedia[0].duration, 1505)
        XCTAssertEqual(animedia[1].name, "Собственное название текущей озвучки")
        XCTAssertEqual(animedia[1].duration, 1480)
        XCTAssertEqual(animedia[2].name, "Повелительница пузырей Калифа! Нами в мыльной ловушке")
        XCTAssertEqual(animedia[2].duration, 1500)
        XCTAssertEqual(animedia[3].name, "Resounding Bad News!")
        XCTAssertEqual(animedia[3].duration, 1440)

        // mergingDubs preserves enriched titles & durations across an AniLiberty refresh (dubs == nil)
        var freshAniLiberty = makeAnime(id: 10290, episodes: [makeEpisode(id: "al-1", ordinal: 1, duration: nil)])
        freshAniLiberty.episodesTotal = nil
        let merged = freshAniLiberty.mergingDubs(from: enriched)
        XCTAssertEqual(merged.episodesTotal, 1184)
        XCTAssertEqual(merged.episodes?.first?.name, "Я — Луффи! Будущий король пиратов! (AniLibria)")
        XCTAssertEqual(merged.dubs?.first(where: { $0.id == "kodik-739" })?.episodes[2].name, "Повелительница пузырей Калифа! Нами в мыльной ловушке")
    }

    // MARK: - BRAIN-NOTE-15: Shared PlaybackSession & PiP Auto-Minimize Transitions

    @MainActor
    func testPlaybackSessionMinimizePiPRestoreAndCloseTransitions() {
        let ep1 = makeEpisode(id: "pip-ep-1", ordinal: 1)
        let anime = makeAnime(id: 5050, episodes: [ep1])
        let session = PlaybackSession()

        XCTAssertEqual(session.presentation, .hidden)
        XCTAssertNil(session.controller)

        // Open episode -> expanded
        session.play(PlaybackSelection(anime: anime, episode: ep1), autoStart: false)
        XCTAssertEqual(session.presentation, .expanded)
        XCTAssertEqual(session.controller?.episode.id, ep1.id)

        // Minimize manually -> minimized while preserving active controller & episode
        session.minimize()
        XCTAssertEqual(session.presentation, .minimized)
        XCTAssertEqual(session.controller?.episode.id, ep1.id)

        // Expand back -> expanded without recreating controller
        let controllerBeforeExpand = session.controller
        session.expand()
        XCTAssertEqual(session.presentation, .expanded)
        XCTAssertTrue(session.controller === controllerBeforeExpand)

        // System PiP starts -> auto-minimizes so user can browse app
        session.handlePiPStarted()
        XCTAssertEqual(session.presentation, .minimized)
        XCTAssertTrue(session.controller === controllerBeforeExpand)

        // System PiP restore UI -> re-expands seamlessly
        session.handlePiPRestoreUI()
        XCTAssertEqual(session.presentation, .expanded)
        XCTAssertTrue(session.controller === controllerBeforeExpand)

        // Explicit close -> stops playback and hides
        session.close()
        XCTAssertEqual(session.presentation, .hidden)
        XCTAssertNil(session.controller)
    }

    // MARK: - BRAIN-NOTE-16: Ending Skip Transitions Immediately Without Confirmation Popup

    @MainActor
    func testEndingSkipAdvancesDirectlyWithoutConfirmationPopup() {
        let ep1 = makeEpisode(id: "skip-ed-1", ordinal: 1, duration: 1440)
        let ep2 = makeEpisode(id: "skip-ed-2", ordinal: 2, duration: 1440)
        let anime = makeAnime(id: 5060, episodes: [ep1, ep2])

        // Case 1: Post-credits exist (target < duration - 2) -> seeks directly, stays on ep1
        let postCreditsController = PlaybackController(selection: PlaybackSelection(anime: anime, episode: ep1))
        postCreditsController.duration = 1440
        postCreditsController.skipPillPhase = .manualOnly(kind: .ending, target: 1380)
        postCreditsController.performSkipPillAction()
        XCTAssertEqual(postCreditsController.episode.id, ep1.id)
        XCTAssertEqual(postCreditsController.time, 1380, accuracy: 0.01)
        postCreditsController.stop(force: true)

        // Case 2: No post-credits & next episode exists -> immediately advances to ep2 with zero popup
        let advanceController = PlaybackController(selection: PlaybackSelection(anime: anime, episode: ep1))
        advanceController.duration = 1440
        advanceController.skipPillPhase = .manualOnly(kind: .ending, target: 1440)
        advanceController.performSkipPillAction()
        XCTAssertEqual(advanceController.episode.id, ep2.id, "Skipping ending should immediately play next episode")
        advanceController.stop(force: true)

        // Case 3: Natural end-of-episode with autoPlayNext ON -> immediately plays next episode with zero popup
        let prevAutoPlay = LibraryStore.shared.preferences.autoPlayNext
        LibraryStore.shared.preferences.autoPlayNext = true
        defer { LibraryStore.shared.preferences.autoPlayNext = prevAutoPlay }
        let naturalEndController = PlaybackController(selection: PlaybackSelection(anime: anime, episode: ep1))
        naturalEndController.duration = 1440
        naturalEndController.handleEpisodeFinished()
        XCTAssertEqual(naturalEndController.episode.id, ep2.id, "Natural episode finish with autoPlayNext ON should immediately advance")
        naturalEndController.stop(force: true)

        // Case 4: Last episode (next == nil) -> invokes onPlaybackEndedClose cleanly
        var didClose = false
        let lastEpController = PlaybackController(selection: PlaybackSelection(anime: anime, episode: ep2))
        lastEpController.duration = 1440
        lastEpController.onPlaybackEndedClose = { didClose = true }
        lastEpController.skipPillPhase = .autoCountdown(kind: .ending, target: 1440, progress: 1.0)
        lastEpController.performSkipPillAction()
        XCTAssertTrue(didClose, "Skipping ending on the last episode should close cleanly")
        lastEpController.stop(force: true)
    }

    // MARK: - BRAIN-NOTE-18: Scrubber Pending Seek Hold & Kodik Download Enqueue

    @MainActor
    func testScrubberHoldsPendingSeekTargetAndIgnoresStalePeriodicTicks() {
        let ep1 = makeEpisode(id: "scrub-ep-1", ordinal: 1, duration: 1440)
        let anime = makeAnime(id: 5070, episodes: [ep1])
        let controller = PlaybackController(selection: PlaybackSelection(anime: anime, episode: ep1))
        controller.duration = 1440
        controller.time = 120
        controller.scrubPreviewTime = 120

        // Begin scrubbing to 600s
        controller.isScrubbingTimeline = true
        controller.scrubPreviewTime = 600
        XCTAssertEqual(controller.displayTime, 600, accuracy: 0.01)

        // Release scrubber -> seek(600) sets pendingSeekTarget before isScrubbingTimeline becomes false
        controller.seek(600)
        controller.isScrubbingTimeline = false
        XCTAssertEqual(controller.pendingSeekTarget, 600)
        XCTAssertEqual(controller.displayTime, 600, accuracy: 0.01)

        // Stale periodic time observer fires with old 120.2s position while seek is in flight
        controller.applyObservedTime(120.2)
        XCTAssertEqual(controller.displayTime, 600, accuracy: 0.01, "Scrubber must not snap back to stale 120s position while seeking")
        XCTAssertEqual(controller.time, 600, accuracy: 0.01)

        controller.stop(force: true)
    }

    @MainActor
    func testDownloadManagerEnqueuesKodikEpisodeAndDownloadPlannerIncludesKodik() {
        let kodikRef = KodikEpisodeRef(
            mediaID: "123456",
            mediaHash: "abcdef",
            mediaType: "seria",
            episodeNumber: 295,
            translationID: "739"
        )
        let kodikEp = Episode(
            id: "kodik-enqueue-test-295-\(UUID().uuidString)",
            name: "Мираж",
            ordinal: 295,
            hls480: nil,
            hls720: nil,
            hls1080: nil,
            opening: nil,
            ending: nil,
            duration: 1440,
            kodik: kodikRef
        )
        XCTAssertNil(kodikEp.streamURL(quality: .p720))
        XCTAssertTrue(kodikEp.isStreamable)

        let anime = makeAnime(id: 5071, episodes: [kodikEp])

        // DownloadPlanner includes streamable Kodik episodes
        let planned = DownloadPlanner.window(anime: anime, progress: [:], limit: 3)
        XCTAssertEqual(planned.map(\.id), [kodikEp.id])

        // DownloadManager.enqueue accepts Kodik episodes instead of silently dropping them
        let manager = DownloadManager.shared
        manager.enqueue(anime: anime, episode: kodikEp, automatic: false)
        let record = manager.records.first(where: { $0.id == kodikEp.id })
        XCTAssertNotNil(record, "Kodik episode must be accepted into DownloadManager queue")
        XCTAssertEqual(record?.episode.kodik, kodikRef)

        // Clean up test record
        if let record {
            manager.remove(record)
        }
    }

    // MARK: - BRAIN-NOTE-20: Strip Dubs/Episodes Bloat, Batch Enqueue & Non-Discretionary Session

    @MainActor
    func testDownloadManagerStripsDubsAndEpisodesOnEnqueueBatchAndLegacySanitize() {
        let ep1 = makeEpisode(id: "strip-ep-1-\(UUID().uuidString)", ordinal: 1)
        let ep2 = makeEpisode(id: "strip-ep-2-\(UUID().uuidString)", ordinal: 2)
        var bloatedAnime = makeAnime(id: 5080, episodes: [ep1, ep2])
        bloatedAnime.description = String(repeating: "Heavy description ", count: 200)
        bloatedAnime.dubs = [
            DubTrack(id: "aniliberty-default", title: "AniLibria", source: "AniLiberty", episodes: [ep1, ep2]),
            DubTrack(id: "kodik-739", title: "Animedia", source: "Kodik", episodes: [ep1, ep2])
        ]

        // 1. enqueueBatch strips episodes, dubs, and description
        let manager = DownloadManager.shared
        manager.enqueueBatch(anime: bloatedAnime, episodes: [ep1, ep2], automatic: false)
        let r1 = manager.records.first(where: { $0.id == ep1.id })
        let r2 = manager.records.first(where: { $0.id == ep2.id })
        XCTAssertNotNil(r1)
        XCTAssertNotNil(r2)
        XCTAssertNil(r1?.anime.episodes, "DownloadRecord.anime.episodes must be stripped")
        XCTAssertNil(r1?.anime.dubs, "DownloadRecord.anime.dubs must be stripped to prevent 20MB downloads.json bloat")
        XCTAssertNil(r1?.anime.description)
        XCTAssertNil(r2?.anime.dubs)

        // Clean up
        if let r1 { manager.remove(r1) }
        if let r2 { manager.remove(r2) }

        // 2. Legacy downloads.json migration strips dubs & episodes in place
        var legacyRecords = [
            DownloadRecord(
                id: "legacy-1",
                anime: bloatedAnime,
                episode: ep1,
                status: .queued,
                progress: 0,
                automatic: true,
                quality: .p720
            )
        ]
        XCTAssertNotNil(legacyRecords[0].anime.dubs)
        let changed = DownloadManager.sanitizeRecords(&legacyRecords)
        XCTAssertTrue(changed)
        XCTAssertNil(legacyRecords[0].anime.episodes)
        XCTAssertNil(legacyRecords[0].anime.dubs)
        XCTAssertNil(legacyRecords[0].anime.description)
        XCTAssertFalse(DownloadManager.sanitizeRecords(&legacyRecords), "Second sanitize pass should be a no-op")
    }

    func testDownloadManagerSessionConfigurationIsNonDiscretionary() {
        let manualConfig = DownloadManager.sessionConfiguration(automatic: false, bundleIdentifier: "com.example.AniShelf")
        let autoConfig = DownloadManager.sessionConfiguration(automatic: true, bundleIdentifier: "com.example.AniShelf")
        XCTAssertFalse(manualConfig.isDiscretionary)
        XCTAssertFalse(autoConfig.isDiscretionary, "Automatic look-ahead downloads must be non-discretionary so iOS starts them immediately")
    }

    // MARK: - BRAIN-NOTE-21: AniList Next Airing Parsing, Countdown & PublishDay Fallback

    func testAiringScheduleParsingCountdownAndPublishDayFallback() {
        let json = """
        {
          "data": {
            "Page": {
              "media": [
                {
                  "idMal": 21,
                  "nextAiringEpisode": { "episode": 1181, "airingAt": 1800000000, "timeUntilAiring": 172800 }
                },
                {
                  "idMal": 999,
                  "nextAiringEpisode": null
                }
              ]
            }
          }
        }
        """
        let parsed = AiringScheduleService.parseBatchResponse(data: Data(json.utf8))
        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed[21]?.episode, 1181)
        XCTAssertEqual(parsed[21]?.airingAt, 1_800_000_000)
        XCTAssertNotNil(URLPolicy.remote("https://graphql.anilist.co", kind: .api))

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        // 2026-12-09 10:00:00 UTC is Wednesday (weekdayIndex = 3)
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 9, hour: 10, minute: 0))!
        let sundayAiring = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 12, minute: 30))!

        var onePiece = makeAnime(id: 10290, episodes: [makeEpisode(id: "op-1", ordinal: 1)])
        onePiece.isOngoing = true
        onePiece.publishDay = PublishDay(value: 7, description: "Воскресенье")

        let entryFromAniList = ReleaseCountdownFormatter.entry(
            for: onePiece,
            airing: NextAiringInfo(episode: 1181, airingAt: sundayAiring.timeIntervalSince1970),
            now: now,
            calendar: cal
        )
        XCTAssertEqual(entryFromAniList?.weekdayIndex, 7)
        XCTAssertEqual(entryFromAniList?.group, .weekday(7))
        XCTAssertEqual(entryFromAniList?.timeLabel, "12:30")
        XCTAssertTrue(entryFromAniList?.badgeText.contains("С.1181") == true)
        XCTAssertTrue(entryFromAniList?.badgeText.contains("Вс") == true)
        XCTAssertTrue(entryFromAniList?.badgeText.contains("через 4 дн.") == true)

        // Fallback to AniLiberty publishDay when AniList has no airing info
        let entryFromFallback = ReleaseCountdownFormatter.entry(
            for: onePiece,
            airing: nil,
            now: now,
            calendar: cal
        )
        XCTAssertEqual(entryFromFallback?.weekdayIndex, 7)
        XCTAssertEqual(entryFromFallback?.group, .weekday(7))
        XCTAssertEqual(entryFromFallback?.badgeText, "Вс · через 4 дн.")
        XCTAssertNil(entryFromFallback?.timeLabel)
    }

    // MARK: - BRAIN-NOTE-25: Episode Notifications & Backward-Compatible Preferences

    func testPreferencesBackwardCompatibleNotificationDecoding() throws {
        // Legacy library.json Preferences without notifyNewEpisodes / notifyAiringSchedule
        let legacyJSON = """
        {
          "quality": "p1080",
          "allowsCellular": false,
          "lookAhead": 25,
          "autoPlayNext": true,
          "autoSkipIntro": true,
          "autoSkipOutro": false,
          "autoCleanupWatched": true
        }
        """
        let decoded = try JSONDecoder().decode(Preferences.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.quality, .p1080)
        XCTAssertEqual(decoded.lookAhead, 25)
        XCTAssertTrue(decoded.notifyNewEpisodes, "Missing notifyNewEpisodes should default to true")
        XCTAssertTrue(decoded.notifyAiringSchedule, "Missing notifyAiringSchedule should default to true")
    }

    func testEpisodeNotificationPlannerDetectsNewEpisodesAndDeduplicates() {
        let ep10 = makeEpisode(id: "ep-10", ordinal: 10)
        var ep11 = makeEpisode(id: "ep-11", ordinal: 11)
        ep11.name = "Пробуждение"
        let ep12 = makeEpisode(id: "ep-12", ordinal: 12)
        let ep13 = makeEpisode(id: "ep-13", ordinal: 13)

        var anime = makeAnime(id: 9001, episodes: [ep10])
        anime.name = AnimeName(main: "Ван-Пис", english: "One Piece")
        anime.dubs = [
            DubTrack(id: "aniliberty-default", title: "AniLibria", source: "AniLiberty", episodes: [ep10]),
            DubTrack(id: "kodik-739", title: "Animedia", source: "Kodik", episodes: [ep10])
        ]
        let preferred: [Int: String] = [9001: "kodik-739"]

        // 1. Initial seed emits 0 notifications and records baseline 10
        let seedSub = Subscription(anime: anime)
        let seedResult = EpisodeNotificationPlanner.detectNewEpisodes(
            subscriptions: [seedSub],
            preferredDubByAnime: preferred,
            previousMaxByAnime: [:]
        )
        XCTAssertTrue(seedResult.notifications.isEmpty, "Initial seed must not spam notifications")
        XCTAssertEqual(seedResult.updatedMaxByAnime["9001"], 10)

        // 2. Single new episode (11 with Russian name) emits 1 notification including dub name
        anime.dubs?[1].episodes.append(ep11)
        let oneNewSub = Subscription(anime: anime)
        let oneNewResult = EpisodeNotificationPlanner.detectNewEpisodes(
            subscriptions: [oneNewSub],
            preferredDubByAnime: preferred,
            previousMaxByAnime: seedResult.updatedMaxByAnime
        )
        XCTAssertEqual(oneNewResult.notifications.count, 1)
        XCTAssertEqual(oneNewResult.notifications[0].identifier, "anishelf.new.9001.11.0")
        XCTAssertEqual(oneNewResult.notifications[0].title, "Новая серия: Ван-Пис")
        XCTAssertEqual(oneNewResult.notifications[0].body, "Серия 11 «Пробуждение» уже доступна · Animedia")
        XCTAssertEqual(oneNewResult.updatedMaxByAnime["9001"], 11)

        // 3. Repeated check with same episodes emits 0 duplicates
        let repeatResult = EpisodeNotificationPlanner.detectNewEpisodes(
            subscriptions: [oneNewSub],
            preferredDubByAnime: preferred,
            previousMaxByAnime: oneNewResult.updatedMaxByAnime
        )
        XCTAssertTrue(repeatResult.notifications.isEmpty)

        // 4. Multiple new episodes (12, 13) emits summary notification
        anime.dubs?[1].episodes.append(contentsOf: [ep12, ep13])
        let multiNewSub = Subscription(anime: anime)
        let multiResult = EpisodeNotificationPlanner.detectNewEpisodes(
            subscriptions: [multiNewSub],
            preferredDubByAnime: preferred,
            previousMaxByAnime: repeatResult.updatedMaxByAnime
        )
        XCTAssertEqual(multiResult.notifications.count, 1)
        XCTAssertEqual(multiResult.notifications[0].identifier, "anishelf.new.9001.13.0")
        XCTAssertEqual(multiResult.notifications[0].body, "Вышло 2 новых серий (до 13-й) · Animedia")
        XCTAssertEqual(multiResult.updatedMaxByAnime["9001"], 13)
    }

    func testEpisodeNotificationPlannerSchedulesFutureAiringAlertsAndSkipsPast() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var a1 = makeAnime(id: 101, episodes: [])
        a1.name = AnimeName(main: "Тайтл A", english: nil)
        var a2 = makeAnime(id: 102, episodes: [])
        a2.name = AnimeName(main: "Тайтл B", english: nil)
        var a3 = makeAnime(id: 103, episodes: [])
        a3.name = AnimeName(main: "Тайтл C", english: nil)

        let subs = [
            Subscription(anime: a1),
            Subscription(anime: a2),
            Subscription(anime: a3)
        ]
        let airingByAnime: [Int: NextAiringInfo] = [
            101: NextAiringInfo(episode: 12, airingAt: now.timeIntervalSince1970 + 7200), // later future
            102: NextAiringInfo(episode: 5, airingAt: now.timeIntervalSince1970 - 600),   // past -> skip
            103: NextAiringInfo(episode: 24, airingAt: now.timeIntervalSince1970 + 1800)  // earlier future
        ]

        let alerts = EpisodeNotificationPlanner.plannedAiringAlerts(
            subscriptions: subs,
            airingByAnime: airingByAnime,
            now: now
        )
        XCTAssertEqual(alerts.count, 2)
        // Sorted chronologically: 103 (+1800s) before 101 (+7200s)
        XCTAssertEqual(alerts[0].identifier, "anishelf.airing.103.24")
        XCTAssertEqual(alerts[0].title, "Выходит новая серия: Тайтл C")
        XCTAssertEqual(alerts[0].body, "Серия 24 выходит по расписанию")
        XCTAssertEqual(alerts[1].identifier, "anishelf.airing.101.12")
        XCTAssertEqual(alerts[1].title, "Выходит новая серия: Тайтл A")
    }

    // MARK: - BRAIN-NOTE-26: Localization, Accent Palette & Background Image Eviction

    func testPreferencesBackwardCompatibleLanguageAndAccentTheme() throws {
        let legacyJSON = """
        {
          "quality": "p720",
          "allowsCellular": true,
          "lookAhead": 50,
          "autoPlayNext": true,
          "autoSkipIntro": true,
          "autoSkipOutro": true,
          "autoCleanupWatched": false
        }
        """
        let decoded = try JSONDecoder().decode(Preferences.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.language, .system, "Legacy JSON without language must default to .system")
        XCTAssertEqual(decoded.accentTheme, .teal, "Legacy JSON without accentTheme must default to .teal")
    }

    func testLocalizationAndAccentThemePalette() {
        let previous = L10n.currentLanguage
        defer { L10n.currentLanguage = previous }

        XCTAssertEqual(L10n.t("Настройки", "Settings", language: .ru), "Настройки")
        XCTAssertEqual(L10n.t("Настройки", "Settings", language: .en), "Settings")

        L10n.currentLanguage = .en
        XCTAssertTrue(L10n.isEnglish)
        XCTAssertEqual(SkipKind.opening.buttonTitle, "Skip Opening")
        XCTAssertEqual(SkipKind.ending.buttonTitle, "Skip Ending")

        L10n.currentLanguage = .ru
        XCTAssertFalse(L10n.isEnglish)
        XCTAssertEqual(SkipKind.opening.buttonTitle, "Пропустить опенинг")
        XCTAssertEqual(SkipKind.ending.buttonTitle, "Пропустить эндинг")

        // Verify all 16 curated accent themes have distinct IDs and non-empty localized titles
        XCTAssertEqual(AppAccentTheme.allCases.count, 16)
        for theme in AppAccentTheme.allCases {
            XCTAssertFalse(theme.displayTitle.isEmpty)
            _ = theme.color
            _ = theme.secondaryColor
        }

        // Verify English notification copy when L10n is set to .en
        L10n.currentLanguage = .en
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var show = makeAnime(id: 777, episodes: [])
        show.name = AnimeName(main: "One Piece", english: "One Piece")
        let alerts = EpisodeNotificationPlanner.plannedAiringAlerts(
            subscriptions: [Subscription(anime: show)],
            airingByAnime: [777: NextAiringInfo(episode: 1181, airingAt: now.timeIntervalSince1970 + 3600)],
            now: now
        )
        XCTAssertEqual(alerts.first?.title, "New Episode Airing: One Piece")
        XCTAssertEqual(alerts.first?.body, "Episode 1181 is airing now")
    }

    func testImageLoaderMemoryEvictionIsSafe() async {
        await ImageLoader.shared.evictMemoryCache()
        let fakeURL = URL(string: "https://aniliberty.top/poster.jpg")!
        let cached = await ImageLoader.shared.cachedImage(for: fakeURL)
        XCTAssertNil(cached)
    }

    // MARK: - BRAIN-NOTE-31: Sequential Remaining Episodes Download Order

    @MainActor
    func testDownloadPlannerRemainingEpisodesInOrderStartsAfterLastWatchedAndPreservesAscendingOrder() {
        // Deliberately unsorted input episodes to verify strict ascending ordering
        let eps = [6, 2, 5, 1, 4, 3, 7].map { makeEpisode(id: "seq-ep-\($0)", ordinal: Double($0)) }
        let anime = makeAnime(id: 9100, episodes: eps)

        // 1. Unwatched -> starts from ep 1 in strict ascending order 1..7
        let allRemaining = DownloadPlanner.remainingEpisodesInOrder(anime: anime, progress: [:])
        XCTAssertEqual(allRemaining.map(\.ordinal), [1, 2, 3, 4, 5, 6, 7])

        // 2. Completed up to ep 4 (and ep 5 in progress, ep 6 already downloaded) -> queues 5, 7 in ascending order
        let progress: [String: PlaybackProgress] = [
            "seq-ep-4": PlaybackProgress(seconds: 1440, duration: 1440, completed: true, updatedAt: Date()),
            "seq-ep-5": PlaybackProgress(seconds: 400, duration: 1440, completed: false, updatedAt: Date())
        ]
        let afterEp4 = DownloadPlanner.remainingEpisodesInOrder(
            anime: anime,
            progress: progress,
            alreadyDownloadedIDs: ["seq-ep-6"]
        )
        XCTAssertEqual(afterEp4.map(\.ordinal), [5, 7])

        // 3. DownloadManager.enqueueBatch preserves exact FIFO ascending order
        let manager = DownloadManager.shared
        let uniqueEps = [5, 6, 7].map { makeEpisode(id: "fifo-\($0)-\(UUID().uuidString)", ordinal: Double($0)) }
        let fifoAnime = makeAnime(id: 9101, episodes: uniqueEps)
        manager.enqueueBatch(anime: fifoAnime, episodes: uniqueEps, automatic: false)
        let queued = manager.records.filter { $0.anime.id == 9101 }
        XCTAssertEqual(queued.map(\.episode.ordinal), [5, 6, 7])
        manager.removeAll(forAnimeID: 9101)
    }

    // MARK: - BRAIN-NOTE-32: Jikan Pagination & AniSkip mixed-op / Neighboring-Episode Fallback

    func testJikanPaginationAndAniSkipNeighborFallback() {
        // 1. Jikan page calculation (100 episodes per page)
        XCTAssertEqual(EpisodeMetadataService.jikanPage(forEpisode: 1), 1)
        XCTAssertEqual(EpisodeMetadataService.jikanPage(forEpisode: 100), 1)
        XCTAssertEqual(EpisodeMetadataService.jikanPage(forEpisode: 101), 2)
        XCTAssertEqual(EpisodeMetadataService.jikanPage(forEpisode: 299), 3)
        XCTAssertNotNil(URLPolicy.remote("https://api.jikan.moe/v4/anime/21/episodes?page=3", kind: .api))

        let jikanJSON = """
        {
          "data": [
            { "mal_id": 299, "title": "Fierce Sword Attacks! Zoro vs. Kaku", "title_romanji": "Hakujin no Moushuu!" }
          ]
        }
        """
        let jikanParsed = EpisodeMetadataService.parseJikanPage(data: Data(jikanJSON.utf8))
        XCTAssertEqual(jikanParsed[299]?.title, "Fierce Sword Attacks! Zoro vs. Kaku")

        // 2. AniSkip mixed-op parsing
        let mixedOpJSON = """
        {
          "found": true,
          "results": [
            { "interval": { "startTime": 15.735, "endTime": 161.437 }, "skipType": "mixed-op", "episodeLength": 1400.065 }
          ]
        }
        """
        let mixedOp = AniSkipService.parseResponse(data: Data(mixedOpJSON.utf8), targetDuration: 1440)
        XCTAssertEqual(mixedOp.opening?.start, 15.735)
        XCTAssertEqual(mixedOp.opening?.stop, 161.437)

        // 3. Neighbor search order and fallback when primary ep 299 has no OP (404 or recap-only)
        XCTAssertEqual(AniSkipService.neighborSearchOrder(for: 299), [298, 300, 297, 301])
        XCTAssertEqual(AniSkipService.neighborSearchOrder(for: 1), [2, 3])

        let ep299RecapOnly = AniSkipResult(opening: nil, ending: nil)
        let ep298Hit = AniSkipResult(opening: SkipInterval(start: 15.735, stop: 161.437), ending: nil)
        let resolved = AniSkipService.resolveWithNeighborFallback(
            primary: ep299RecapOnly,
            neighbors: [ep298Hit],
            maxDuration: 1440
        )
        XCTAssertEqual(resolved?.opening?.start, 15.735)
        XCTAssertEqual(resolved?.opening?.stop, 161.437)
    }

    // MARK: - BRAIN-NOTE-33: Full Cross-Device iCloud Sync Merge & Tombstones

    func testCloudStateMergerMultiDeviceMergeTombstonesAndV1Compatibility() throws {
        let t1 = Date(timeIntervalSince1970: 1_700_000_100)
        let t2 = Date(timeIntervalSince1970: 1_700_000_200)
        let t3 = Date(timeIntervalSince1970: 1_700_000_300)

        let animeX = makeAnime(id: 1001, episodes: [])
        let animeY = makeAnime(id: 1002, episodes: [])

        // 1. Device A (iPhone) has shelf + progress + history + dub; Device B (Mac) is empty
        let deviceA = ICloudSyncState(
            schemaVersion: 2,
            updatedAt: t1,
            subscriptions: ["1001": SyncedSubscription(anime: animeX, updatedAt: t1)],
            progress: ["ep-x-5": PlaybackProgress(seconds: 600, duration: 1440, completed: false, updatedAt: t1)],
            watchHistory: [
                WatchHistoryEntry(
                    animeID: 1001, episodeID: "ep-x-5", animeTitle: "Anime X", posterPath: nil,
                    episodeNumber: 5, episodeTitle: "Fifth", dubName: "Animedia",
                    positionSeconds: 600, durationSeconds: 1440, watchedAt: t1
                )
            ],
            preferredDubByAnime: ["1001": TimestampedValue(value: "kodik-739", updatedAt: t1)]
        )
        let emptyMac = ICloudSyncState()
        XCTAssertTrue(emptyMac.isEmpty)

        let mergedEmpty = CloudStateMerger.merge(local: emptyMac, remote: deviceA)
        XCTAssertEqual(mergedEmpty.subscriptions.keys.sorted(), ["1001"])
        XCTAssertEqual(mergedEmpty.progress["ep-x-5"]?.seconds, 600)
        XCTAssertEqual(mergedEmpty.watchHistory.count, 1)
        XCTAssertEqual(mergedEmpty.preferredDubByAnime["1001"]?.value, "kodik-739")

        // 2. Concurrent edits: Device A has Anime X + ep 5; Device B adds Anime Y + ep 2
        let deviceB = ICloudSyncState(
            schemaVersion: 2,
            updatedAt: t2,
            subscriptions: ["1002": SyncedSubscription(anime: animeY, updatedAt: t2)],
            progress: ["ep-y-2": PlaybackProgress(seconds: 1200, duration: 1440, completed: true, updatedAt: t2)],
            watchHistory: [
                WatchHistoryEntry(
                    animeID: 1002, episodeID: "ep-y-2", animeTitle: "Anime Y", posterPath: nil,
                    episodeNumber: 2, episodeTitle: "Second", dubName: "AniLibria",
                    positionSeconds: 1200, durationSeconds: 1440, watchedAt: t2
                )
            ],
            preferredDubByAnime: ["1002": TimestampedValue(value: "aniliberty-default", updatedAt: t2)]
        )
        let mergedBoth = CloudStateMerger.merge(local: deviceA, remote: deviceB)
        XCTAssertEqual(mergedBoth.subscriptions.keys.sorted(), ["1001", "1002"])
        XCTAssertEqual(mergedBoth.progress.keys.sorted(), ["ep-x-5", "ep-y-2"])
        XCTAssertEqual(mergedBoth.watchHistory.map(\.episodeID), ["ep-y-2", "ep-x-5"]) // newest first

        // 3. Tombstone test: Device A removes Anime X at t3 > t1 -> stays removed after merging with Device B (which had it at t1)
        let deviceADeletedX = ICloudSyncState(
            schemaVersion: 2,
            updatedAt: t3,
            subscriptions: [:],
            deletedSubscriptionDates: ["1001": t3]
        )
        let mergedAfterDelete = CloudStateMerger.merge(local: deviceADeletedX, remote: deviceA)
        XCTAssertNil(mergedAfterDelete.subscriptions["1001"], "Deleted subscription tombstone at t3 must prevent resurrection of t1 entry")
        XCTAssertEqual(mergedAfterDelete.deletedSubscriptionDates["1001"], t3)

        // 4. Backward compatibility: decoding legacy v1 ICloudProgressEnvelope (only `progress`)
        let v1JSON = """
        {
          "schemaVersion": 1,
          "updatedAt": 1700000100,
          "progress": {
            "legacy-ep-1": {
              "seconds": 320,
              "duration": 1440,
              "completed": false,
              "updatedAt": 1700000100
            }
          }
        }
        """
        let decodedV1 = ICloudProgressSync.decodeState(from: Data(v1JSON.utf8))
        XCTAssertNotNil(decodedV1)
        XCTAssertEqual(decodedV1?.progress["legacy-ep-1"]?.seconds, 320)
        XCTAssertTrue(decodedV1?.subscriptions.isEmpty == true)
        XCTAssertTrue(decodedV1?.watchHistory.isEmpty == true)
    }

    // MARK: - BRAIN-NOTE-34: Player Bookmarks, Tombstone Sync & Per-Anime Download Protection

    @MainActor
    func testBookmarksCreationICloudMergeTombstonesAndSeekPayload() {
        let t1 = Date(timeIntervalSince1970: 1_700_100_000)
        let t2 = Date(timeIntervalSince1970: 1_700_100_100)

        let ep = makeEpisode(id: "bm-ep-12", ordinal: 12)
        let anime = makeAnime(id: 8080, episodes: [ep])

        let bm1 = EpisodeBookmark(
            id: "bm-1",
            animeID: String(anime.id),
            animeTitle: anime.title,
            episodeID: ep.id,
            episodeNumber: 12,
            episodeTitle: "Climax",
            dubName: "Animedia",
            positionSeconds: 312.5,
            note: "Epic moment",
            createdAt: t1,
            updatedAt: t1
        )
        let bm2 = EpisodeBookmark(
            id: "bm-2",
            animeID: String(anime.id),
            animeTitle: anime.title,
            episodeID: ep.id,
            episodeNumber: 12,
            positionSeconds: 840.0,
            createdAt: t2,
            updatedAt: t2
        )

        // Selection payload carries exact bookmark timestamp
        let selection = PlaybackSelection(anime: anime, episode: ep, startAtSeconds: bm1.positionSeconds)
        XCTAssertEqual(selection.startAtSeconds, 312.5)

        // iCloud merge: Device A has bm1, Device B deletes bm1 at t2 > t1 and adds bm2
        let stateA = ICloudSyncState(schemaVersion: 2, updatedAt: t1, bookmarks: [bm1])
        let stateB = ICloudSyncState(
            schemaVersion: 2,
            updatedAt: t2,
            bookmarks: [bm2],
            deletedBookmarkDates: ["bm-1": t2]
        )
        let merged = CloudStateMerger.merge(local: stateA, remote: stateB)
        XCTAssertEqual(merged.bookmarks.map(\.id), ["bm-2"], "Tombstoned bm-1 must stay deleted while bm-2 merges cleanly")
        XCTAssertEqual(merged.deletedBookmarkDates["bm-1"], t2)
    }

    @MainActor
    func testDownloadProtectionPreservesProtectedAnimeInAutoCleanupAndDeleteAll() {
        let now = Date()
        let oldWatched = now.addingTimeInterval(-48 * 3600)
        let epProtected = makeEpisode(id: "prot-ep-1-\(UUID().uuidString)", ordinal: 1)
        let epNormal = makeEpisode(id: "norm-ep-1-\(UUID().uuidString)", ordinal: 1)
        let protectedAnime = makeAnime(id: 9201, episodes: [epProtected])
        let normalAnime = makeAnime(id: 9202, episodes: [epNormal])

        // 1. CleanupPlanner skips protected anime even when watched > 24h ago
        let records = [
            DownloadRecord(id: epProtected.id, anime: protectedAnime, episode: epProtected, status: .completed, progress: 1, automatic: false),
            DownloadRecord(id: epNormal.id, anime: normalAnime, episode: epNormal, status: .completed, progress: 1, automatic: false)
        ]
        let progress: [String: PlaybackProgress] = [
            epProtected.id: PlaybackProgress(seconds: 1440, duration: 1440, completed: true, completedAt: oldWatched, updatedAt: oldWatched),
            epNormal.id: PlaybackProgress(seconds: 1440, duration: 1440, completed: true, completedAt: oldWatched, updatedAt: oldWatched)
        ]
        let expired = CleanupPlanner.expiredEpisodeIDs(
            records: records,
            progress: progress,
            now: now,
            enabled: true,
            protectedAnimeIDs: ["9201"]
        )
        XCTAssertFalse(expired.contains(epProtected.id), "Protected anime must be skipped by auto-cleanup")
        XCTAssertTrue(expired.contains(epNormal.id), "Unprotected anime should still expire normally")

        // 2. DownloadManager.removeAllDownloads preserves protected anime and deletes unprotected anime
        let manager = DownloadManager.shared
        manager.enqueue(anime: protectedAnime, episode: epProtected, automatic: false)
        manager.enqueue(anime: normalAnime, episode: epNormal, automatic: false)
        let keptCount = manager.removeAllDownloads(protectedAnimeIDs: ["9201"])
        XCTAssertEqual(keptCount, 1)
        XCTAssertTrue(manager.records.contains(where: { $0.id == epProtected.id }), "Protected anime must survive Delete All")
        XCTAssertFalse(manager.records.contains(where: { $0.id == epNormal.id }), "Unprotected anime must be deleted by Delete All")

        // Clean up test record after removing protection
        _ = manager.removeAllDownloads(protectedAnimeIDs: [])
    }

    // MARK: - BRAIN-NOTE-35: Multi-Platform Average Rating Summary

    func testAnimeRatingsSummaryNormalizationAverageAndBreakdown() {
        // AniList 88/100 -> 8.8; ignores nil and <= 0 values
        let summary = AnimeRatingsSummary.from(
            mal: 8.72,
            aniListScore100: 88,
            shikimori: 8.8,
            kinopoisk: 0.0,
            imdb: 9.0
        )
        XCTAssertEqual(summary.sources.count, 4)
        XCTAssertEqual(summary.average ?? 0, (8.72 + 8.8 + 8.8 + 9.0) / 4.0, accuracy: 0.001)
        XCTAssertEqual(summary.formattedAverage, "8.8")
        XCTAssertEqual(summary.breakdownText, "MAL 8.7 · AniList 8.8 · Shiki 8.8 · IMDb 9.0")

        // Empty / all invalid -> nil average
        let empty = AnimeRatingsSummary.from(mal: nil, aniListScore100: 0, shikimori: -1, kinopoisk: nil, imdb: nil)
        XCTAssertNil(empty.average)
        XCTAssertNil(empty.formattedAverage)
        XCTAssertEqual(empty.breakdownText, "")
    }

    // MARK: - BRAIN-NOTE-36: Buffering & Stall Auto-Recovery State Machine

    func testBufferingRecoveryMachineUserPauseNudgeReloadBackoffAndReset() {
        var machine = BufferingRecoveryMachine(maxReloadAttempts: 3)

        // 1. User pause suppresses auto-resume & stall recovery ticks
        machine.setUserPaused(true)
        XCTAssertEqual(machine.onLikelyToKeepUp(playerRate: 0), .none)
        XCTAssertEqual(machine.onStallTick(deltaSeconds: 15), .none)

        // 2. Unpaused: likelyToKeepUp while rate == 0 resumes immediately
        machine.setUserPaused(false)
        XCTAssertEqual(machine.onLikelyToKeepUp(playerRate: 0), .resumeImmediately)
        XCTAssertEqual(machine.onLikelyToKeepUp(playerRate: 1), .none)

        // 3. Stall progression: < 5.5s none -> >= 5.5s gentleNudge -> >= 12s reloadItem(1, backoff 1s)
        XCTAssertEqual(machine.onStallTick(deltaSeconds: 4.0), .none)
        XCTAssertEqual(machine.onStallTick(deltaSeconds: 2.0), .gentleNudge)
        XCTAssertEqual(machine.onStallTick(deltaSeconds: 2.0), .none) // already nudged
        XCTAssertEqual(machine.onStallTick(deltaSeconds: 4.5), .reloadItem(attempt: 1, backoffSeconds: 1.0))

        // 4. Subsequent stalls escalate with exponential backoff up to cap (3), then giveUp
        XCTAssertEqual(machine.onStallTick(deltaSeconds: 12.0), .reloadItem(attempt: 2, backoffSeconds: 2.0))
        XCTAssertEqual(machine.onStallTick(deltaSeconds: 12.0), .reloadItem(attempt: 3, backoffSeconds: 4.0))
        XCTAssertEqual(machine.onStallTick(deltaSeconds: 12.0), .giveUp)

        // 5. Healthy playback advancing > 5s resets reload counter
        machine.onPlaybackAdvanced(deltaSeconds: 3.0)
        XCTAssertEqual(machine.reloadAttempts, 3)
        machine.onPlaybackAdvanced(deltaSeconds: 2.5)
        XCTAssertEqual(machine.reloadAttempts, 0)
        XCTAssertEqual(machine.onStallTick(deltaSeconds: 12.0), .reloadItem(attempt: 1, backoffSeconds: 1.0))
    }

    // MARK: - BRAIN-NOTE-37: 2x Playback Rate & defaultRate Persistence

    @MainActor
    func testPlaybackRateDefaultRatePersistenceAcrossPauseBufferingAndEpisodeSwitch() {
        let ep1 = makeEpisode(id: "rate-ep-1", ordinal: 1, duration: 1440)
        let ep2 = makeEpisode(id: "rate-ep-2", ordinal: 2, duration: 1440)
        let anime = makeAnime(id: 9300, episodes: [ep1, ep2])
        let controller = PlaybackController(selection: PlaybackSelection(anime: anime, episode: ep1))

        XCTAssertEqual(controller.rate, 1.0)
        XCTAssertEqual(controller.player.defaultRate, 1.0)

        // Selecting 2x while paused/not yet playing MUST still update defaultRate so AVPlayer uses 2x on play/resume
        controller.setPlaybackRate(2.0)
        XCTAssertEqual(controller.rate, 2.0)
        XCTAssertEqual(controller.player.defaultRate, 2.0, "AVPlayer.defaultRate must be updated unconditionally to 2.0x")

        // Toggle play/pause preserves 2.0x defaultRate
        controller.togglePlayPause()
        XCTAssertEqual(controller.player.defaultRate, 2.0)

        // Switching to next episode preserves 2.0x rate and defaultRate
        controller.selectEpisode(ep2)
        XCTAssertEqual(controller.episode.id, ep2.id)
        XCTAssertEqual(controller.rate, 2.0)
        XCTAssertEqual(controller.player.defaultRate, 2.0)

        controller.stop(force: true)
    }

    func testLongPressScrubModePolicyForHLSAndNativeRates() {
        // Menu rate clamping keeps HLS-safe [0.5, 2.0] range
        XCTAssertEqual(LongPressSpeedEngine.clampMenuRate(0.25), 0.5)
        XCTAssertEqual(LongPressSpeedEngine.clampMenuRate(1.5), 1.5)
        XCTAssertEqual(LongPressSpeedEngine.clampMenuRate(2.0), 2.0)
        XCTAssertEqual(LongPressSpeedEngine.clampMenuRate(3.0), 2.0)

        // Forward <= 2.0x always uses native rate
        XCTAssertEqual(
            LongPressSpeedEngine.scrubMode(isForward: true, speed: 2.0, canPlayFastForward: false, canPlayReverse: false),
            .nativeRate(2.0)
        )
        // Forward > 2.0x falls back to timed stepping when HLS item does not support fast forward
        XCTAssertEqual(
            LongPressSpeedEngine.scrubMode(isForward: true, speed: 3.0, canPlayFastForward: false, canPlayReverse: false),
            .timedStep(secondsPerTick: 0.72)
        )
        // Forward > 2.0x uses native rate when item reports canPlayFastForward
        XCTAssertEqual(
            LongPressSpeedEngine.scrubMode(isForward: true, speed: 3.0, canPlayFastForward: true, canPlayReverse: false),
            .nativeRate(3.0)
        )
        // Reverse falls back to negative timed stepping when canPlayReverse is false
        XCTAssertEqual(
            LongPressSpeedEngine.scrubMode(isForward: false, speed: 2.0, canPlayFastForward: false, canPlayReverse: false),
            .timedStep(secondsPerTick: -0.48)
        )
        XCTAssertEqual(
            LongPressSpeedEngine.scrubMode(isForward: false, speed: 2.0, canPlayFastForward: false, canPlayReverse: true),
            .nativeRate(-2.0)
        )
    }

    @MainActor
    func testLongPressScrubDeduplicatesUnchangedDragFramesAndRestoresRate() {
        let ep1 = makeEpisode(id: "scrub-ep-1", ordinal: 1, duration: 1440)
        let anime = makeAnime(id: 9301, episodes: [ep1])
        let controller = PlaybackController(selection: PlaybackSelection(anime: anime, episode: ep1))

        controller.setPlaybackRate(1.5)
        XCTAssertEqual(controller.seekFeedback, "\(Float(1.5).formatted())×")
        XCTAssertEqual(controller.player.defaultRate, 1.5)

        // Begin forward long-press at default 2.0x
        controller.beginLongPressScrub(normalizedX: 0.8)
        XCTAssertEqual(controller.longPressScrub?.speed, 2.0)
        XCTAssertEqual(controller.longPressApplyCount, 1)

        // Simulate 10 drag frames within the same speed bucket (dx in -15...+15) -> MUST NOT re-apply or spam
        for dx in stride(from: -12 as CGFloat, through: 12 as CGFloat, by: 3) {
            controller.updateLongPressScrub(horizontalDelta: dx)
        }
        XCTAssertEqual(controller.longPressApplyCount, 1, "Unchanged (direction, speed) drag frames must not re-apply playback rate")

        // Drag to 2.5x step (dx = +45) -> applies exactly once
        controller.updateLongPressScrub(horizontalDelta: 45)
        XCTAssertEqual(controller.longPressScrub?.speed, 2.5)
        XCTAssertEqual(controller.longPressApplyCount, 2)

        // Release long-press -> restores user's 1.5x defaultRate
        controller.stopLongPressScrub()
        XCTAssertNil(controller.longPressScrub)
        XCTAssertEqual(controller.rate, 1.5)
        XCTAssertEqual(controller.player.defaultRate, 1.5)

        // Simulate external reset of defaultRate (e.g. seek/PiP) -> enforcePlaybackRateIfNeeded restores it
        controller.player.defaultRate = 1.0
        controller.enforcePlaybackRateIfNeeded()
        XCTAssertEqual(controller.player.defaultRate, 1.5)

        controller.stop(force: true)
    }

    // MARK: - BRAIN-NOTE-38: iCloud Empty-Device Guard, Explicit Container Key & Scroll Perf

    func testICloudEmptyLocalStateNeverWritesFileOrOverwritesCloudData() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("anishelf-icloud-guard-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let targetURL = dir.appendingPathComponent("AniShelfProgress.json")
        let emptyLocal = ICloudSyncState()
        XCTAssertTrue(emptyLocal.isEmpty)

        // Case 1: Fresh empty device with no cloud file -> MUST NOT create an empty file on disk
        let pulledEmpty = try ICloudProgressSync.coordinatedMergeAndWrite(
            at: targetURL,
            localState: emptyLocal,
            maxBytes: 10 * 1024 * 1024
        )
        XCTAssertTrue(pulledEmpty.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: targetURL.path), "Empty local state must never create an empty iCloud file")

        // Case 2: Cloud has non-empty v1 legacy progress -> empty device pulls it WITHOUT rewriting or wiping cloud file
        let legacyProgress = [
            "ep-101": PlaybackProgress(seconds: 640, duration: 1440, completed: false, updatedAt: Date(timeIntervalSince1970: 1_700_000_000))
        ]
        let rawCloudData = try JSONEncoder().encode(legacyProgress)
        try rawCloudData.write(to: targetURL, options: [.atomic])

        let pulledFromCloud = try ICloudProgressSync.coordinatedMergeAndWrite(
            at: targetURL,
            localState: emptyLocal,
            maxBytes: 10 * 1024 * 1024
        )
        XCTAssertEqual(pulledFromCloud.progress["ep-101"]?.seconds, 640)
        // Verify file on disk was NOT overwritten by empty device
        let diskDataAfter = try Data(contentsOf: targetURL)
        XCTAssertEqual(diskDataAfter, rawCloudData, "Empty local device must perform read-only pull without rewriting cloud file")
    }

    func testInfoPlistHasExplicitICloudContainerKey() {
        let containers = Bundle.main.infoDictionary?["NSUbiquitousContainers"] as? [String: Any]
        XCTAssertNotNil(containers?["iCloud.io.igroza.anishelf"], "NSUbiquitousContainers must declare explicit iCloud.io.igroza.anishelf key")
        XCTAssertNil(containers?["iCloud.$(CFBundleIdentifier)"], "NSUbiquitousContainers must not contain unexpanded $(CFBundleIdentifier) key")
    }

    @MainActor
    func testRatingsStoreCoalescesBatchUpdates() {
        let store = RatingsStore()
        let s1 = AnimeRatingsSummary.from(mal: 8.8)
        let s2 = AnimeRatingsSummary.from(mal: 9.1)

        store.enqueueUpdate(animeID: 1, summary: s1)
        store.enqueueUpdate(animeID: 2, summary: s2)
        // Still buffered before 250ms debounce fires
        XCTAssertTrue(store.summaries.isEmpty)

        store.flushPendingUpdates()
        XCTAssertEqual(store.summaries[1], s1)
        XCTAssertEqual(store.summaries[2], s2)
    }

    func testBookmarkThumbnailDataRoundTripsAndMergesViaICloud() throws {
        let sampleJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0xFF, 0xD9])
        let bookmark = EpisodeBookmark(
            id: "bm-thumb-1",
            animeID: "42",
            animeTitle: "One Piece",
            episodeID: "ep-1",
            episodeNumber: 1,
            positionSeconds: 312,
            note: "Epic moment",
            thumbnailData: sampleJPEG
        )

        let encoded = try JSONEncoder().encode(bookmark)
        let decoded = try JSONDecoder().decode(EpisodeBookmark.self, from: encoded)
        XCTAssertEqual(decoded.thumbnailData, sampleJPEG)

        let local = ICloudSyncState()
        let remote = ICloudSyncState(bookmarks: [bookmark])
        let merged = CloudStateMerger.merge(local: local, remote: remote)
        XCTAssertEqual(merged.bookmarks.first?.thumbnailData, sampleJPEG)
    }

    // MARK: - BRAIN-NOTE-39: AniZip Null Title Resilience

    func testParseAniZipSurvivesNullTitlesInUpcomingEpisodesAndEnrichesKodikDub() throws {
        // Real-world One Piece payload shape: upcoming episodes 1181-1184 have {"en": null}
        let json = """
        {
          "episodeCount": 1265,
          "episodes": {
            "299": {
              "title": {
                "ru": "Мечи скрестились! Зоро против Каку, неистовая дуэль",
                "en": "Fierce Sword Attacks! Zoro vs. Kaku, Powerful Sword Fighting Showdown",
                "ja": "白刃の猛襲!"
              },
              "runtime": 24
            },
            "1181": {
              "title": {
                "en": null
              },
              "runtime": null
            },
            "1182": {
              "title": {
                "en": null,
                "ru": null
              },
              "length": "24"
            }
          }
        }
        """
        let meta = EpisodeMetadataService.parseAniZip(data: Data(json.utf8))
        XCTAssertEqual(meta.episodeCount, 1265)
        XCTAssertEqual(meta.episodes[299]?.title, "Мечи скрестились! Зоро против Каку, неистовая дуэль")
        XCTAssertEqual(meta.episodes[299]?.durationSeconds, 24 * 60)
        XCTAssertNil(meta.episodes[1181])
        XCTAssertEqual(meta.episodes[1182]?.durationSeconds, 24 * 60)

        // Verify EN locale picks English title cleanly
        let prevLang = L10n.currentLanguage
        L10n.currentLanguage = .en
        defer { L10n.currentLanguage = prevLang }
        let metaEN = EpisodeMetadataService.parseAniZip(data: Data(json.utf8))
        XCTAssertEqual(metaEN.episodes[299]?.title, "Fierce Sword Attacks! Zoro vs. Kaku, Powerful Sword Fighting Showdown")

        // Verify MetadataMerger populates Kodik dub episodes lacking names
        L10n.currentLanguage = .ru
        var kodikEp299 = makeEpisode(id: "kodik-21-739-299", ordinal: 299)
        kodikEp299.name = nil
        kodikEp299.duration = nil
        let kodikDub = DubTrack(id: "kodik-739", title: "Animedia", source: "Kodik", episodes: [kodikEp299])
        var anime = makeAnime(id: 10290, episodes: [])
        anime.dubs = [kodikDub]
        let enriched = MetadataMerger.enrich(anime: anime, external: meta)
        let enrichedEp = enriched.dubs?.first?.episodes.first
        XCTAssertEqual(enrichedEp?.name, "Мечи скрестились! Зоро против Каку, неистовая дуэль")
        XCTAssertEqual(enrichedEp?.duration, 24 * 60)
    }

    func testPrepareIncompleteDownloadsForRestartRequeuesInAscendingOrderAndPreservesCompleted() {
        let ep1 = makeEpisode(id: "dl-1", ordinal: 1)
        let ep2 = makeEpisode(id: "dl-2", ordinal: 2)
        let ep3 = makeEpisode(id: "dl-3", ordinal: 3)
        let ep4 = makeEpisode(id: "dl-4", ordinal: 4)
        let ep5 = makeEpisode(id: "dl-5", ordinal: 5)
        let anime = makeAnime(id: 9400, episodes: [ep1, ep2, ep3, ep4, ep5])

        let completedRec = DownloadRecord(
            id: ep1.id, anime: anime, episode: ep1, status: .completed, progress: 1,
            localPath: "Library/com.apple.UserManagedAssets.Demo/ep1.movpkg", automatic: false
        )
        let failedHighRec = DownloadRecord(
            id: ep4.id, anime: anime, episode: ep4, status: .failed, progress: 0.4,
            error: "Network lost", automatic: false
        )
        let interruptedLowRec = DownloadRecord(
            id: ep2.id, anime: anime, episode: ep2, status: .downloading, progress: 0.65,
            automatic: true, attemptID: "dead-attempt", pendingPath: "Library/Caches/temp-ep2.movpkg"
        )
        let liveDownloadingRec = DownloadRecord(
            id: ep3.id, anime: anime, episode: ep3, status: .downloading, progress: 0.5,
            automatic: false, attemptID: "live-attempt"
        )
        let exhaustedFailedRec = DownloadRecord(
            id: ep5.id, anime: anime, episode: ep5, status: .failed, progress: 0,
            error: "HTTP 404", automatic: false
        )

        let plan = DownloadManager.prepareIncompleteForRestart(
            records: [completedRec, failedHighRec, interruptedLowRec, liveDownloadingRec, exhaustedFailedRec],
            activeAttemptIDs: ["live-attempt"],
            sessionRetryCounts: [ep5.id: 3],
            maxAutoRetries: 3,
            includeFailed: true
        )

        // Ascending ordinal order: ep2 (ordinal 2) before ep4 (ordinal 4)
        XCTAssertEqual(plan.restartedIDs, [ep2.id, ep4.id])
        XCTAssertEqual(plan.pendingPathsToDelete, ["Library/Caches/temp-ep2.movpkg"])

        let byID = Dictionary(uniqueKeysWithValues: plan.updatedRecords.map { ($0.id, $0) })
        XCTAssertEqual(byID[ep1.id]?.status, .completed)
        XCTAssertEqual(byID[ep1.id]?.localPath, "Library/com.apple.UserManagedAssets.Demo/ep1.movpkg")
        XCTAssertEqual(byID[ep2.id]?.status, .queued)
        XCTAssertNil(byID[ep2.id]?.pendingPath)
        XCTAssertNil(byID[ep2.id]?.attemptID)
        XCTAssertEqual(byID[ep3.id]?.status, .downloading, "Live downloading task must stay downloading")
        XCTAssertEqual(byID[ep4.id]?.status, .queued)
        XCTAssertNil(byID[ep4.id]?.error)
        XCTAssertEqual(byID[ep5.id]?.status, .failed, "Retry-capped failed item must not loop infinitely")
    }

    private func loadFixture(_ name: String) throws -> Data {
        let bundle = Bundle(for: Self.self)
        let url = try XCTUnwrap(bundle.url(forResource: name, withExtension: "json"), "Missing fixture \(name).json")
        return try Data(contentsOf: url)
    }
}
