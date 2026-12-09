import XCTest
@testable import AniShelf

final class AniShelfTests: XCTestCase {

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
        let fakeLibrary = "/tmp/AniShelfTestContainer/Library"
        let validManaged = URL(fileURLWithPath: "\(fakeLibrary)/com.apple.UserManagedAssets.ABC/video.movpkg")
        let validCache = URL(fileURLWithPath: "\(fakeLibrary)/Caches/com.apple.nsurlsessiond/Downloads/personal.anishelf.downloads.manual/asset.movpkg")
        let traversal = URL(fileURLWithPath: "\(fakeLibrary)/com.apple.UserManagedAssets.ABC/../../Documents/secret.txt")
        let outside = URL(fileURLWithPath: "/etc/passwd")
        let arbitraryLibrary = URL(fileURLWithPath: "\(fakeLibrary)/Preferences/com.apple.plist")

        XCTAssertEqual(
            DownloadManager.relativeAssetPath(for: validManaged, libraryRoot: fakeLibrary),
            "com.apple.UserManagedAssets.ABC/video.movpkg"
        )
        XCTAssertNotNil(DownloadManager.relativeAssetPath(for: validCache, libraryRoot: fakeLibrary))
        XCTAssertNil(DownloadManager.relativeAssetPath(for: traversal, libraryRoot: fakeLibrary))
        XCTAssertNil(DownloadManager.relativeAssetPath(for: outside, libraryRoot: fakeLibrary))
        XCTAssertNil(DownloadManager.relativeAssetPath(for: arbitraryLibrary, libraryRoot: fakeLibrary))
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

        // Inside opening -> skip
        let action = PlaybackIntervalEngine.evaluate(
            time: range.lowerBound + 2,
            duration: 1420,
            episode: episodeWithOpening,
            autoSkipIntro: true,
            autoSkipOutro: true,
            alreadySkippedOpening: false,
            alreadyTriggeredEnding: false
        )
        XCTAssertEqual(action, .skipOpening(to: range.upperBound))

        // Already skipped -> no loop
        let second = PlaybackIntervalEngine.evaluate(
            time: range.lowerBound + 2,
            duration: 1420,
            episode: episodeWithOpening,
            autoSkipIntro: true,
            autoSkipOutro: true,
            alreadySkippedOpening: true,
            alreadyTriggeredEnding: false
        )
        XCTAssertEqual(second, .none)

        // Disabled in settings -> no skip
        let disabled = PlaybackIntervalEngine.evaluate(
            time: range.lowerBound + 2,
            duration: 1420,
            episode: episodeWithOpening,
            autoSkipIntro: false,
            autoSkipOutro: true,
            alreadySkippedOpening: false,
            alreadyTriggeredEnding: false
        )
        XCTAssertEqual(disabled, .none)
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
                time: 1312, duration: 1420, episode: epOpenEnded,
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
                time: 1406, duration: 1420, episode: epNoEnding,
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

    private func loadFixture(_ name: String) throws -> Data {
        let bundle = Bundle(for: Self.self)
        let url = try XCTUnwrap(bundle.url(forResource: name, withExtension: "json"), "Missing fixture \(name).json")
        return try Data(contentsOf: url)
    }
}
