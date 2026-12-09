import Combine
import Foundation

@MainActor
final class LibraryStore: ObservableObject {
    static let shared = LibraryStore()

    @Published private(set) var subscriptions: [Subscription] = []
    @Published private(set) var progress: [String: PlaybackProgress] = [:]
    @Published private(set) var preferredDubByAnime: [Int: String] = [:]
    @Published var preferences = Preferences() {
        didSet {
            guard !isRestoringSnapshot else { return }
            let clamped = min(max(preferences.lookAhead, 1), 200)
            if preferences.lookAhead != clamped {
                preferences.lookAhead = clamped
                return
            }
            save()
            if oldValue.lookAhead != preferences.lookAhead {
                fillDownloadWindow()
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

    struct Snapshot: Codable {
        var subscriptions: [Subscription]
        var progress: [String: PlaybackProgress]
        var preferences: Preferences
        var lastChecked: Date?
        var preferredDubByAnime: [Int: String]?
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
        }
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

    func record(episodeID: String, seconds: Double, duration: Double, completed: Bool = false) {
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
        save()
        scheduleICloudSync()
        if completed && !wasCompleted {
            fillDownloadWindow()
        }
    }

    func markWatched(_ episode: Episode) {
        let duration = Double(episode.safeDuration ?? 1)
        record(episodeID: episode.id, seconds: duration, duration: duration, completed: true)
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
            for episode in window {
                DownloadManager.shared.enqueue(anime: subscription.anime, episode: episode, automatic: true)
            }
        }
    }

    private func save() {
        do {
            try DiskStore.write(
                Snapshot(
                    subscriptions: subscriptions,
                    progress: progress,
                    preferences: preferences,
                    lastChecked: lastChecked,
                    preferredDubByAnime: preferredDubByAnime
                ),
                name: storageName
            )
        } catch {
            errorMessage = "Не удалось сохранить библиотеку: \(error.localizedDescription)"
        }
    }
}
