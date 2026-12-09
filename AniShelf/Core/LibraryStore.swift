import Combine
import Foundation
import SwiftUI

@MainActor
final class LibraryStore: ObservableObject {
    static let shared = LibraryStore()

    @Published private(set) var subscriptions: [Subscription] = []
    @Published private(set) var progress: [String: PlaybackProgress] = [:]
    @Published private(set) var preferredDubByAnime: [Int: String] = [:]
    @Published private(set) var episodeSkipOverrides: [String: CustomSkipOverride] = [:]
    @Published private(set) var dubSkipOverrides: [String: CustomSkipOverride] = [:]
    @Published private(set) var mutedNotificationAnimeIDs: Set<Int> = []
    @Published private(set) var watchHistory: [WatchHistoryEntry] = [] {
        didSet {
            if !isRestoringSnapshot {
                rebuildGroupedWatchHistory()
            }
        }
    }
    @Published private(set) var groupedWatchHistory: [WatchHistoryDayGroup] = []
    @Published private(set) var bookmarks: [EpisodeBookmark] = []
    @Published private(set) var protectedDownloadAnimeIDs: Set<String> = []

    private var subscriptionUpdatedAt: [Int: Date] = [:]
    private var deletedSubscriptionDates: [Int: Date] = [:]
    private var preferredDubUpdatedAt: [Int: Date] = [:]
    private var historyClearedAt: Date?
    private var deletedBookmarkDates: [String: Date] = [:]
    private var protectedDownloadStates: [String: TimestampedValue<Bool>] = [:]
    @Published var preferences = Preferences() {
        didSet {
            guard !isRestoringSnapshot else { return }
            let clamped = min(max(preferences.lookAhead, 1), 200)
            if preferences.lookAhead != clamped {
                preferences.lookAhead = clamped
                return
            }
            L10n.currentLanguage = preferences.language
            ShelfStyle.currentTheme = preferences.accentTheme
            if oldValue.language != preferences.language {
                rebuildGroupedWatchHistory()
            }
            save()
            if oldValue.lookAhead != preferences.lookAhead {
                scheduleFillDownloadWindow()
            }
            if !oldValue.autoCleanupWatched && preferences.autoCleanupWatched {
                DownloadManager.shared.runAutoCleanup(
                    progress: progress,
                    enabled: preferences.autoCleanupWatched
                )
            }
        }
    }
    @Published var errorMessage: String?
    @Published var lastChecked: Date?
    @Published var isRefreshing = false

    private let storageName: String
    private var isRestoringSnapshot = false
    private var syncDebounceTask: Task<Void, Never>?
    private var fillWindowDebounceTask: Task<Void, Never>?

    var accentColor: Color {
        preferences.accentTheme.color
    }

    struct Snapshot: Codable, Sendable {
        var subscriptions: [Subscription]
        var progress: [String: PlaybackProgress]
        var preferences: Preferences
        var lastChecked: Date?
        var preferredDubByAnime: [Int: String]?
        var episodeSkipOverrides: [String: CustomSkipOverride]?
        var dubSkipOverrides: [String: CustomSkipOverride]?
        var mutedNotificationAnimeIDs: [Int]?
        var watchHistory: [WatchHistoryEntry]?
        var subscriptionUpdatedAt: [Int: Date]?
        var deletedSubscriptionDates: [Int: Date]?
        var preferredDubUpdatedAt: [Int: Date]?
        var historyClearedAt: Date?
        var bookmarks: [EpisodeBookmark]?
        var deletedBookmarkDates: [String: Date]?
        var protectedDownloadStates: [String: TimestampedValue<Bool>]?
    }

    init(storageName: String = "library.json", startICloudSync: Bool = true) {
        self.storageName = storageName
        isRestoringSnapshot = true
        if let saved = DiskStore.read(Snapshot.self, name: storageName) {
            var restoredPreferences = saved.preferences
            restoredPreferences.lookAhead = min(max(restoredPreferences.lookAhead, 1), 200)
            subscriptions = saved.subscriptions
            progress = saved.progress
            preferences = restoredPreferences
            lastChecked = saved.lastChecked
            preferredDubByAnime = saved.preferredDubByAnime ?? [:]
            episodeSkipOverrides = saved.episodeSkipOverrides ?? [:]
            dubSkipOverrides = saved.dubSkipOverrides ?? [:]
            mutedNotificationAnimeIDs = Set(saved.mutedNotificationAnimeIDs ?? [])
            watchHistory = saved.watchHistory ?? []
            subscriptionUpdatedAt = saved.subscriptionUpdatedAt ?? [:]
            deletedSubscriptionDates = saved.deletedSubscriptionDates ?? [:]
            preferredDubUpdatedAt = saved.preferredDubUpdatedAt ?? [:]
            historyClearedAt = saved.historyClearedAt
            bookmarks = saved.bookmarks ?? []
            deletedBookmarkDates = saved.deletedBookmarkDates ?? [:]
            protectedDownloadStates = saved.protectedDownloadStates ?? [:]
            protectedDownloadAnimeIDs = Set(protectedDownloadStates.filter { $0.value.value }.keys)
        }
        if watchHistory.isEmpty && !progress.isEmpty && historyClearedAt == nil {
            backfillWatchHistory()
        }
        L10n.currentLanguage = preferences.language
        ShelfStyle.currentTheme = preferences.accentTheme
        isRestoringSnapshot = false
        rebuildGroupedWatchHistory()

        if startICloudSync {
            Task { @MainActor [weak self] in
                ICloudProgressSync.shared.start { [weak self] remote in
                    self?.mergeRemoteState(remote)
                }
            }
        }
    }

    func rebuildGroupedWatchHistory(calendar: Calendar = .autoupdatingCurrent) {
        guard !watchHistory.isEmpty else {
            if !groupedWatchHistory.isEmpty {
                groupedWatchHistory = []
            }
            return
        }
        let locale = preferences.language.locale
        var byDayStart: [Date: [WatchHistoryEntry]] = [:]
        var orderedDays: [Date] = []
        orderedDays.reserveCapacity(16)

        for entry in watchHistory {
            let dayStart = calendar.startOfDay(for: entry.watchedAt)
            if byDayStart[dayStart] == nil {
                orderedDays.append(dayStart)
            }
            byDayStart[dayStart, default: []].append(entry)
        }

        let groups = orderedDays.map { day -> WatchHistoryDayGroup in
            let title: String
            if calendar.isDateInToday(day) {
                title = L10n.t("Сегодня", "Today")
            } else if calendar.isDateInYesterday(day) {
                title = L10n.t("Вчера", "Yesterday")
            } else {
                title = WatchTimestampFormatter.mediumDay(day, locale: locale, calendar: calendar)
            }
            return WatchHistoryDayGroup(
                id: "\(day.timeIntervalSince1970)",
                title: title,
                entries: byDayStart[day] ?? []
            )
        }
        if groupedWatchHistory != groups {
            groupedWatchHistory = groups
        }
    }

    func isNotificationsMuted(for animeID: Int) -> Bool {
        mutedNotificationAnimeIDs.contains(animeID)
    }

    func toggleNotificationsMuted(for animeID: Int) {
        if mutedNotificationAnimeIDs.contains(animeID) {
            mutedNotificationAnimeIDs.remove(animeID)
        } else {
            mutedNotificationAnimeIDs.insert(animeID)
        }
        save()
        Task { await rescheduleAiringNotifications(forceRefreshSchedule: false) }
    }

    func isSubscribed(_ id: Int) -> Bool {
        subscriptions.contains { $0.id == id }
    }

    func subscribe(_ anime: Anime) {
        guard !isSubscribed(anime.id) else { return }
        let now = Date()
        subscriptions.append(Subscription(anime: anime))
        subscriptionUpdatedAt[anime.id] = now
        deletedSubscriptionDates.removeValue(forKey: anime.id)
        save()
        scheduleICloudSync()
        fillDownloadWindow()
        #if os(iOS)
        BackgroundRefresh.schedule()
        #endif
    }

    func unsubscribe(_ id: Int) {
        subscriptions.removeAll { $0.id == id }
        subscriptionUpdatedAt.removeValue(forKey: id)
        deletedSubscriptionDates[id] = Date()
        DownloadManager.shared.cancelAutomatic(animeID: id)
        save()
        scheduleICloudSync()
    }

    func updateAnime(_ anime: Anime) {
        guard let index = subscriptions.firstIndex(where: { $0.id == anime.id }) else { return }
        subscriptions[index].anime = anime.mergingDubs(from: subscriptions[index].anime)
        save()
    }

    func progressFor(_ episode: Episode) -> PlaybackProgress? {
        progress[episode.id]
    }

    func preferredDubID(for animeID: Int) -> String? {
        preferredDubByAnime[animeID]
    }

    func setPreferredDub(_ dubID: String, for animeID: Int) {
        preferredDubByAnime[animeID] = dubID
        preferredDubUpdatedAt[animeID] = Date()
        save()
        scheduleICloudSync()
    }

    func resolvedDub(for anime: Anime) -> DubTrack {
        anime.resolvedDub(preferredID: preferredDubByAnime[anime.id])
    }

    static func dubOverrideKey(animeID: Int, dubID: String) -> String {
        "\(animeID)::\(dubID)"
    }

    func episodeSkipOverride(for episodeID: String) -> CustomSkipOverride? {
        episodeSkipOverrides[episodeID]
    }

    func dubSkipOverride(animeID: Int, dubID: String) -> CustomSkipOverride? {
        dubSkipOverrides[Self.dubOverrideKey(animeID: animeID, dubID: dubID)]
    }

    func setEpisodeSkipOverride(_ override: CustomSkipOverride?, for episodeID: String) {
        episodeSkipOverrides[episodeID] = override
        save()
        scheduleICloudSync()
    }

    func setDubSkipOverride(_ override: CustomSkipOverride?, animeID: Int, dubID: String) {
        dubSkipOverrides[Self.dubOverrideKey(animeID: animeID, dubID: dubID)] = override
        save()
        scheduleICloudSync()
    }

    func record(
        episodeID: String,
        seconds: Double,
        duration: Double,
        completed: Bool = false,
        inAnime anime: Anime? = nil
    ) {
        guard seconds.isFinite, duration.isFinite, seconds >= 0, duration > 0 else { return }
        let now = Date()
        let existing = progress[episodeID]
        let wasCompleted = existing?.completed == true
        let isNowCompleted = completed || wasCompleted
        let completedAt: Date? = isNowCompleted ? (existing?.completedAt ?? now) : nil

        progress[episodeID] = PlaybackProgress(
            seconds: min(seconds, duration),
            duration: duration,
            completed: isNowCompleted,
            completedAt: completedAt,
            updatedAt: now
        )

        if completed && !wasCompleted {
            inferEarlierWatchedEpisodes(completedEpisodeID: episodeID, anime: anime, now: now)
        }

        upsertWatchHistory(
            episodeID: episodeID,
            seconds: min(seconds, duration),
            duration: duration,
            anime: anime,
            watchedAt: now
        )

        save()
        scheduleICloudSync()
        if completed && !wasCompleted {
            fillDownloadWindow()
        }
    }

    func removeHistoryEntry(id: String) {
        watchHistory.removeAll { $0.id == id }
        save()
        scheduleICloudSync()
    }

    func clearWatchHistory() {
        watchHistory.removeAll()
        historyClearedAt = Date()
        save()
        scheduleICloudSync()
    }

    // MARK: - Bookmarks & Per-Anime Download Protection

    func bookmarks(forAnimeID animeID: Int) -> [EpisodeBookmark] {
        let key = String(animeID)
        return bookmarks
            .filter { $0.animeID == key }
            .sorted {
                if $0.episodeNumber != $1.episodeNumber { return $0.episodeNumber < $1.episodeNumber }
                if abs($0.positionSeconds - $1.positionSeconds) > 0.5 { return $0.positionSeconds < $1.positionSeconds }
                return $0.createdAt > $1.createdAt
            }
    }

    @discardableResult
    func addBookmark(
        anime: Anime,
        episode: Episode,
        dubName: String?,
        positionSeconds: Double,
        note: String? = nil,
        thumbnailData: Data? = nil
    ) -> EpisodeBookmark {
        let now = Date()
        let cleanedNote = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let bookmark = EpisodeBookmark(
            animeID: String(anime.id),
            animeTitle: anime.title,
            posterURL: anime.posterURL?.absoluteString,
            episodeID: episode.id,
            episodeNumber: max(0, Int(episode.ordinal.rounded())),
            episodeTitle: episode.name,
            dubName: dubName,
            positionSeconds: positionSeconds,
            note: (cleanedNote?.isEmpty == false) ? cleanedNote : nil,
            thumbnailData: thumbnailData,
            createdAt: now,
            updatedAt: now
        )
        bookmarks.insert(bookmark, at: 0)
        deletedBookmarkDates.removeValue(forKey: bookmark.id)
        save()
        scheduleICloudSync()
        return bookmark
    }

    func updateBookmarkThumbnail(id: String, thumbnailData: Data) {
        guard !thumbnailData.isEmpty,
              let index = bookmarks.firstIndex(where: { $0.id == id }) else { return }
        bookmarks[index].thumbnailData = thumbnailData
        bookmarks[index].updatedAt = Date()
        save()
        scheduleICloudSync()
    }

    func updateBookmarkNote(id: String, note: String?) {
        guard let index = bookmarks.firstIndex(where: { $0.id == id }) else { return }
        let cleaned = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        bookmarks[index].note = (cleaned?.isEmpty == false) ? cleaned : nil
        bookmarks[index].updatedAt = Date()
        save()
        scheduleICloudSync()
    }

    func deleteBookmark(id: String) {
        bookmarks.removeAll { $0.id == id }
        deletedBookmarkDates[id] = Date()
        save()
        scheduleICloudSync()
    }

    func isDownloadProtected(animeID: Int) -> Bool {
        protectedDownloadAnimeIDs.contains(String(animeID))
    }

    func setDownloadProtected(_ isProtected: Bool, forAnimeID animeID: Int) {
        let key = String(animeID)
        protectedDownloadStates[key] = TimestampedValue(value: isProtected, updatedAt: Date())
        if isProtected {
            protectedDownloadAnimeIDs.insert(key)
        } else {
            protectedDownloadAnimeIDs.remove(key)
        }
        save()
        scheduleICloudSync()
    }

    func toggleDownloadProtection(animeID: Int) {
        setDownloadProtected(!isDownloadProtected(animeID: animeID), forAnimeID: animeID)
    }

    private func upsertWatchHistory(
        episodeID: String,
        seconds: Double,
        duration: Double,
        anime: Anime?,
        watchedAt: Date
    ) {
        let resolvedAnime: Anime? = anime ?? subscriptions.first(where: { sub in
            sub.anime.availableDubs.contains { $0.sortedEpisodes.contains { $0.id == episodeID } }
                || sub.anime.sortedEpisodes.contains { $0.id == episodeID }
        })?.anime
        guard let targetAnime = resolvedAnime else { return }

        let matchingDub = targetAnime.availableDubs.first { dub in
            dub.sortedEpisodes.contains { $0.id == episodeID }
        }
        let ep = matchingDub?.sortedEpisodes.first(where: { $0.id == episodeID })
            ?? targetAnime.sortedEpisodes.first(where: { $0.id == episodeID })
        guard let ep else { return }

        let entry = WatchHistoryEntry(
            animeID: targetAnime.id,
            episodeID: ep.id,
            animeTitle: targetAnime.title,
            posterPath: targetAnime.posterURL?.absoluteString,
            episodeNumber: ep.ordinal,
            episodeTitle: ep.name ?? "",
            dubName: matchingDub?.title,
            positionSeconds: seconds,
            durationSeconds: duration,
            watchedAt: watchedAt
        )
        watchHistory.removeAll { $0.id == entry.id }
        watchHistory.insert(entry, at: 0)
        if watchHistory.count > 500 {
            watchHistory = Array(watchHistory.prefix(500))
        }
    }

    private func backfillWatchHistory() {
        var entries: [WatchHistoryEntry] = []
        for sub in subscriptions {
            let dub = resolvedDub(for: sub.anime)
            for ep in dub.sortedEpisodes {
                guard let prog = progress[ep.id], prog.seconds > 0 || prog.completed else { continue }
                entries.append(
                    WatchHistoryEntry(
                        animeID: sub.id,
                        episodeID: ep.id,
                        animeTitle: sub.anime.title,
                        posterPath: sub.anime.posterURL?.absoluteString,
                        episodeNumber: ep.ordinal,
                        episodeTitle: ep.name ?? "",
                        dubName: dub.title,
                        positionSeconds: prog.seconds,
                        durationSeconds: prog.duration,
                        watchedAt: prog.updatedAt
                    )
                )
            }
        }
        watchHistory = Array(entries.sorted { $0.watchedAt > $1.watchedAt }.prefix(500))
    }

    /// Marks earlier episodes (`ordinal < completedEpisode.ordinal`) as watched without
    /// overwriting existing `completedAt` timestamps, and cancels obsolete queued/active downloads.
    func inferEarlierWatchedEpisodes(completedEpisodeID: String, anime: Anime? = nil, now: Date = Date()) {
        let targetAnime: Anime? = anime ?? subscriptions.first(where: { sub in
            sub.anime.availableDubs.contains { dub in dub.sortedEpisodes.contains { $0.id == completedEpisodeID } }
                || sub.anime.sortedEpisodes.contains { $0.id == completedEpisodeID }
        })?.anime

        guard let resolvedAnime = targetAnime else { return }

        let matchingDub = resolvedAnime.availableDubs.first { dub in
            dub.sortedEpisodes.contains { $0.id == completedEpisodeID }
        }
        let episodes = matchingDub?.sortedEpisodes ?? resolvedAnime.sortedEpisodes
        guard let completedEpisode = episodes.first(where: { $0.id == completedEpisodeID }) else { return }

        var obsoleteIDs = Set<String>()
        for ep in episodes where ep.ordinal <= completedEpisode.ordinal {
            obsoleteIDs.insert(ep.id)
            if ep.ordinal < completedEpisode.ordinal {
                if progress[ep.id]?.completed == true {
                    // Preserve real existing completedAt timestamp.
                    continue
                }
                let dur = Double(ep.safeDuration ?? 1)
                progress[ep.id] = PlaybackProgress(
                    seconds: dur,
                    duration: dur,
                    completed: true,
                    completedAt: now,
                    updatedAt: now
                )
            }
        }

        // Cancel any queued/in-progress downloads for episodes at or before the latest watched ordinal.
        DownloadManager.shared.cancelObsoleteDownloads(animeID: resolvedAnime.id, maxOrdinal: completedEpisode.ordinal)
    }

    func markWatched(_ episode: Episode, in anime: Anime? = nil) {
        let duration = Double(episode.safeDuration ?? 1)
        record(episodeID: episode.id, seconds: duration, duration: duration, completed: true, inAnime: anime)
    }

    func markUnwatched(_ episode: Episode) {
        let now = Date()
        let duration = Double(episode.safeDuration ?? 1)
        progress[episode.id] = PlaybackProgress(
            seconds: 0,
            duration: duration,
            completed: false,
            completedAt: nil,
            updatedAt: now
        )
        save()
        scheduleICloudSync()
        fillDownloadWindow()
    }

    func buildSyncState() -> ICloudSyncState {
        var syncedSubs: [String: SyncedSubscription] = [:]
        for sub in subscriptions {
            let lightAnime = DownloadManager.sanitizedMetadata(sub.anime)
            syncedSubs[String(sub.id)] = SyncedSubscription(
                anime: lightAnime,
                updatedAt: subscriptionUpdatedAt[sub.id] ?? Date.distantPast
            )
        }
        var deletedMap: [String: Date] = [:]
        for (id, date) in deletedSubscriptionDates {
            deletedMap[String(id)] = date
        }
        var dubMap: [String: TimestampedValue<String>] = [:]
        for (id, dubID) in preferredDubByAnime {
            dubMap[String(id)] = TimestampedValue(
                value: dubID,
                updatedAt: preferredDubUpdatedAt[id] ?? Date.distantPast
            )
        }
        return ICloudSyncState(
            schemaVersion: 2,
            updatedAt: Date(),
            subscriptions: syncedSubs,
            deletedSubscriptionDates: deletedMap,
            progress: progress,
            watchHistory: watchHistory,
            historyClearedAt: historyClearedAt,
            preferredDubByAnime: dubMap,
            episodeSkipOverrides: episodeSkipOverrides,
            dubSkipOverrides: dubSkipOverrides,
            bookmarks: bookmarks,
            deletedBookmarkDates: deletedBookmarkDates,
            protectedDownloadStates: protectedDownloadStates
        )
    }

    func applyMergedSyncState(_ merged: ICloudSyncState) {
        let existingByID = Dictionary(uniqueKeysWithValues: subscriptions.map { ($0.id, $0) })
        var newSubs: [Subscription] = []
        var newSubDates: [Int: Date] = [:]
        var needsDetailFetchIDs: [Int] = []

        for (key, syncedSub) in merged.subscriptions {
            guard let id = Int(key) else { continue }
            newSubDates[id] = syncedSub.updatedAt
            if let existing = existingByID[id] {
                newSubs.append(existing)
            } else {
                newSubs.append(Subscription(anime: syncedSub.anime))
                if syncedSub.anime.sortedEpisodes.isEmpty {
                    needsDetailFetchIDs.append(id)
                }
            }
        }
        newSubs.sort { (newSubDates[$0.id] ?? .distantPast) > (newSubDates[$1.id] ?? .distantPast) }

        var newDeleted: [Int: Date] = [:]
        for (key, date) in merged.deletedSubscriptionDates {
            if let id = Int(key) { newDeleted[id] = date }
        }

        var newDubs: [Int: String] = [:]
        var newDubDates: [Int: Date] = [:]
        for (key, ts) in merged.preferredDubByAnime {
            if let id = Int(key) {
                newDubs[id] = ts.value
                newDubDates[id] = ts.updatedAt
            }
        }

        subscriptions = newSubs
        subscriptionUpdatedAt = newSubDates
        deletedSubscriptionDates = newDeleted
        progress = merged.progress
        watchHistory = merged.watchHistory
        historyClearedAt = merged.historyClearedAt
        preferredDubByAnime = newDubs
        preferredDubUpdatedAt = newDubDates
        episodeSkipOverrides = merged.episodeSkipOverrides
        dubSkipOverrides = merged.dubSkipOverrides
        bookmarks = merged.bookmarks
        deletedBookmarkDates = merged.deletedBookmarkDates
        protectedDownloadStates = merged.protectedDownloadStates
        protectedDownloadAnimeIDs = Set(merged.protectedDownloadStates.filter { $0.value.value }.keys)

        save()
        fillDownloadWindow()
        DownloadManager.shared.runAutoCleanup()

        // Hydrate full episode lists for any newly synced subscriptions from another device (e.g. iPhone -> Mac).
        if !needsDetailFetchIDs.isEmpty && !AniShelfApp.isTesting {
            Task { @MainActor [weak self] in
                for id in needsDetailFetchIDs {
                    if let full = try? await AnimeAPI.shared.detail(id: id) {
                        self?.updateAnime(full)
                    }
                }
            }
        }
    }

    func mergeRemoteProgress(_ remote: [String: PlaybackProgress]) {
        let merged = ProgressSyncMerger.merge(local: progress, remote: remote)
        if merged != progress {
            progress = merged
            save()
            fillDownloadWindow()
            DownloadManager.shared.runAutoCleanup()
        }
    }

    func mergeRemoteState(_ remote: ICloudSyncState) {
        let local = buildSyncState()
        let merged = CloudStateMerger.merge(local: local, remote: remote)
        applyMergedSyncState(merged)
    }

    func syncProgressWithICloud() async {
        let local = buildSyncState()
        let merged = await ICloudProgressSync.shared.sync(localState: local)
        if merged != local {
            applyMergedSyncState(merged)
        }
    }

    private func scheduleICloudSync() {
        syncDebounceTask?.cancel()
        syncDebounceTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            await self?.syncProgressWithICloud()
        }
    }

    func refreshSubscriptions() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        errorMessage = nil
        defer { isRefreshing = false }

        await syncProgressWithICloud()

        let ids = subscriptions.map(\.id)
        var allSucceeded = true
        for id in ids {
            if Task.isCancelled { return }
            do {
                var anime = try await AnimeAPI.shared.detail(id: id)
                try Task.checkCancellation()
                updateAnime(anime)

                // Preserve cached Kodik dubs (handled by updateAnime); if this subscribed title
                // has a shikimori ID and either lacks Kodik dubs or prefers a Kodik dub, refresh Kodik too.
                if let shikiID = anime.shikimori?.id {
                    let currentSub = subscriptions.first(where: { $0.id == id })?.anime
                    let hasKodikDubs = currentSub?.dubs?.contains(where: { $0.id != "aniliberty-default" }) == true
                    let prefersKodik = preferredDubByAnime[id]?.hasPrefix("kodik-") == true
                    if !hasKodikDubs || prefersKodik {
                        let kodikDubs = await KodikService.shared.fetchDubTracks(shikimoriID: shikiID)
                        if !Task.isCancelled, !kodikDubs.isEmpty {
                            let baseTrack = DubTrack(
                                id: "aniliberty-default",
                                title: "AniLibria",
                                source: "AniLiberty",
                                episodes: anime.sortedEpisodes
                            )
                            anime.dubs = [baseTrack] + kodikDubs
                            updateAnime(anime)
                        }
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                allSucceeded = false
                errorMessage = error.localizedDescription
            }
        }
        if allSucceeded {
            lastChecked = Date()
        }
        save()
        fillDownloadWindow()
        DownloadManager.shared.runAutoCleanup()

        // Layer 1: Instant new-episode notifications (also seeds baseline cleanly on first run).
        let notifySubscriptions = subscriptions.filter { !mutedNotificationAnimeIDs.contains($0.id) }
        await EpisodeNotificationService.shared.processSubscriptionRefresh(
            subscriptions: notifySubscriptions,
            preferredDubByAnime: preferredDubByAnime,
            notifyNewEpisodes: preferences.notifyNewEpisodes
        )

        // Layer 2: Refresh ongoing airing schedule and reschedule upcoming alerts.
        await rescheduleAiringNotifications(forceRefreshSchedule: true)
    }

    func rescheduleAiringNotifications(forceRefreshSchedule: Bool = false) async {
        let notifySubscriptions = subscriptions.filter { !mutedNotificationAnimeIDs.contains($0.id) }
        let ongoingMalIDs = notifySubscriptions
            .filter { $0.anime.isOngoing == true }
            .compactMap { $0.anime.effectiveMalID }
        let airingByMalID = await AiringScheduleService.shared.fetchNextAiring(
            malIDs: ongoingMalIDs,
            forceRefresh: forceRefreshSchedule
        )
        var airingByAnimeID: [Int: NextAiringInfo] = [:]
        for sub in notifySubscriptions {
            if let malID = sub.anime.effectiveMalID, let info = airingByMalID[malID] {
                airingByAnimeID[sub.id] = info
            }
        }
        await EpisodeNotificationService.shared.rescheduleAiringAlerts(
            subscriptions: notifySubscriptions,
            airingByAnime: airingByAnimeID,
            enabled: preferences.notifyNewEpisodes && preferences.notifyAiringSchedule
        )
    }

    private func scheduleFillDownloadWindow() {
        fillWindowDebounceTask?.cancel()
        fillWindowDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.fillDownloadWindow()
        }
    }

    func fillDownloadWindow() {
        for subscription in subscriptions {
            let window = DownloadPlanner.window(
                anime: subscription.anime,
                progress: progress,
                limit: preferences.lookAhead,
                preferredDubID: preferredDubByAnime[subscription.id]
            )
            DownloadManager.shared.syncAutomaticWindow(
                animeID: subscription.id,
                episodeIDs: Set(window.map(\.id))
            )
            DownloadManager.shared.enqueueBatch(
                anime: subscription.anime,
                episodes: window,
                automatic: true
            )
        }
    }

    private func save() {
        let snapshot = Snapshot(
            subscriptions: subscriptions,
            progress: progress,
            preferences: preferences,
            lastChecked: lastChecked,
            preferredDubByAnime: preferredDubByAnime,
            episodeSkipOverrides: episodeSkipOverrides,
            dubSkipOverrides: dubSkipOverrides,
            mutedNotificationAnimeIDs: Array(mutedNotificationAnimeIDs).sorted(),
            watchHistory: watchHistory,
            subscriptionUpdatedAt: subscriptionUpdatedAt,
            deletedSubscriptionDates: deletedSubscriptionDates,
            preferredDubUpdatedAt: preferredDubUpdatedAt,
            historyClearedAt: historyClearedAt,
            bookmarks: bookmarks,
            deletedBookmarkDates: deletedBookmarkDates,
            protectedDownloadStates: protectedDownloadStates
        )
        if AniShelfApp.isTesting {
            do {
                try DiskStore.write(snapshot, name: storageName)
            } catch {
                errorMessage = "Не удалось сохранить библиотеку: \(error.localizedDescription)"
            }
        } else {
            let fileName = storageName
            DiskStore.writeAsync(snapshot, name: fileName) { [weak self] error in
                Task { @MainActor in
                    self?.errorMessage = L10n.t(
                        "Не удалось сохранить библиотеку: \(error.localizedDescription)",
                        "Failed to save library: \(error.localizedDescription)"
                    )
                }
            }
        }
    }
}
