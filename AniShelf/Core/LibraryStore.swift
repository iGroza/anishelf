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
        }
        L10n.currentLanguage = preferences.language
        ShelfStyle.currentTheme = preferences.accentTheme
        isRestoringSnapshot = false

        if startICloudSync {
            Task { @MainActor [weak self] in
                ICloudProgressSync.shared.start { [weak self] remote in
                    self?.mergeRemoteProgress(remote)
                }
            }
        }
    }

    func isSubscribed(_ id: Int) -> Bool {
        subscriptions.contains { $0.id == id }
    }

    func subscribe(_ anime: Anime) {
        guard !isSubscribed(anime.id) else { return }
        subscriptions.append(Subscription(anime: anime))
        save()
        fillDownloadWindow()
        #if os(iOS)
        BackgroundRefresh.schedule()
        #endif
    }

    func unsubscribe(_ id: Int) {
        subscriptions.removeAll { $0.id == id }
        DownloadManager.shared.cancelAutomatic(animeID: id)
        save()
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
        save()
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
    }

    func setDubSkipOverride(_ override: CustomSkipOverride?, animeID: Int, dubID: String) {
        dubSkipOverrides[Self.dubOverrideKey(animeID: animeID, dubID: dubID)] = override
        save()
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

        save()
        scheduleICloudSync()
        if completed && !wasCompleted {
            fillDownloadWindow()
        }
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

    func mergeRemoteProgress(_ remote: [String: PlaybackProgress]) {
        let merged = ProgressSyncMerger.merge(local: progress, remote: remote)
        if merged != progress {
            progress = merged
            save()
            fillDownloadWindow()
            DownloadManager.shared.runAutoCleanup()
        }
    }

    func syncProgressWithICloud() async {
        let merged = await ICloudProgressSync.shared.sync(localProgress: progress)
        if merged != progress {
            progress = merged
            save()
            fillDownloadWindow()
            DownloadManager.shared.runAutoCleanup()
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
        await EpisodeNotificationService.shared.processSubscriptionRefresh(
            subscriptions: subscriptions,
            preferredDubByAnime: preferredDubByAnime,
            notifyNewEpisodes: preferences.notifyNewEpisodes
        )

        // Layer 2: Refresh ongoing airing schedule and reschedule upcoming alerts.
        await rescheduleAiringNotifications(forceRefreshSchedule: true)
    }

    func rescheduleAiringNotifications(forceRefreshSchedule: Bool = false) async {
        let ongoingMalIDs = subscriptions
            .filter { $0.anime.isOngoing == true }
            .compactMap { $0.anime.effectiveMalID }
        let airingByMalID = await AiringScheduleService.shared.fetchNextAiring(
            malIDs: ongoingMalIDs,
            forceRefresh: forceRefreshSchedule
        )
        var airingByAnimeID: [Int: NextAiringInfo] = [:]
        for sub in subscriptions {
            if let malID = sub.anime.effectiveMalID, let info = airingByMalID[malID] {
                airingByAnimeID[sub.id] = info
            }
        }
        await EpisodeNotificationService.shared.rescheduleAiringAlerts(
            subscriptions: subscriptions,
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
            dubSkipOverrides: dubSkipOverrides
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
