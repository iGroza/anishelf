import Foundation
import Combine

@MainActor
final class LibraryStore: ObservableObject {
    static let shared = LibraryStore()
    @Published private(set) var subscriptions: [Subscription] = []
    @Published private(set) var progress: [String: PlaybackProgress] = [:]
    @Published var preferences = Preferences() {
        didSet {
            save()
            if oldValue.lookAhead != preferences.lookAhead { fillDownloadWindow() }
        }
    }
    @Published var errorMessage: String?
    @Published var lastChecked: Date?
    @Published var isRefreshing = false
    private struct Snapshot: Codable {
        var subscriptions: [Subscription]
        var progress: [String: PlaybackProgress]
        var preferences: Preferences
        var lastChecked: Date?
    }
    private init() {
        if let saved = DiskStore.read(Snapshot.self, name: "library.json") {
            subscriptions = saved.subscriptions
            progress = saved.progress
            preferences = saved.preferences
            lastChecked = saved.lastChecked
        }
    }
    func isSubscribed(_ id: Int) -> Bool { subscriptions.contains { $0.id == id } }
    func subscribe(_ anime: Anime) {
        guard !isSubscribed(anime.id) else { return }
        subscriptions.append(Subscription(anime: anime))
        save()
        fillDownloadWindow()
        BackgroundRefresh.schedule()
    }
    func unsubscribe(_ id: Int) {
        subscriptions.removeAll { $0.id == id }
        DownloadManager.shared.cancelAutomatic(animeID: id)
        save()
    }
    func updateAnime(_ anime: Anime) {
        guard let index = subscriptions.firstIndex(where: { $0.id == anime.id }) else { return }
        subscriptions[index].anime = anime
        save()
    }
    func progressFor(_ episode: Episode) -> PlaybackProgress? { progress[episode.id] }
    func record(episodeID: String, seconds: Double, duration: Double, completed: Bool = false) {
        guard seconds.isFinite, duration.isFinite, seconds >= 0, duration > 0 else { return }
        let wasCompleted = progress[episodeID]?.completed == true
        progress[episodeID] = PlaybackProgress(seconds: min(seconds, duration), duration: duration,
                                               completed: completed || wasCompleted, updatedAt: Date())
        save()
        if completed && !wasCompleted { fillDownloadWindow() }
    }
    func markWatched(_ episode: Episode) {
        let duration = Double(max(1, min(episode.duration ?? 1, 86_400)))
        record(episodeID: episode.id, seconds: duration, duration: duration, completed: true)
    }
    func refreshSubscriptions() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        errorMessage = nil
        defer { isRefreshing = false }
        let ids = subscriptions.map(\.id)
        var allSucceeded = true
        for id in ids {
            if Task.isCancelled { return }
            do {
                let anime = try await AnimeAPI.shared.detail(id: id)
                try Task.checkCancellation()
                updateAnime(anime)
            } catch is CancellationError { return }
            catch { allSucceeded = false; errorMessage = error.localizedDescription }
        }
        if allSucceeded { lastChecked = Date() }
        save()
        fillDownloadWindow()
    }
    func fillDownloadWindow() {
        for subscription in subscriptions {
            let window = DownloadPlanner.window(anime: subscription.anime, progress: progress, limit: preferences.lookAhead)
            DownloadManager.shared.syncAutomaticWindow(animeID: subscription.id, episodeIDs: Set(window.map(\.id)))
            for episode in window {
                DownloadManager.shared.enqueue(anime: subscription.anime, episode: episode, automatic: true)
            }
        }
    }
    private func save() {
        do {
            try DiskStore.write(Snapshot(subscriptions: subscriptions, progress: progress,
                                         preferences: preferences, lastChecked: lastChecked), name: "library.json")
        } catch { errorMessage = "Не удалось сохранить библиотеку: \(error.localizedDescription)" }
    }
}
