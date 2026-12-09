import Foundation
import UserNotifications

struct PlannedNewEpisodeNotification: Equatable {
    var identifier: String
    var animeID: Int
    var episodeOrdinal: Double
    var title: String
    var body: String
}

struct NewEpisodeDetectionResult: Equatable {
    var notifications: [PlannedNewEpisodeNotification]
    var updatedMaxByAnime: [String: Double]
}

struct PlannedAiringAlert: Equatable {
    var identifier: String
    var animeID: Int
    var episode: Int
    var title: String
    var body: String
    var fireDate: Date
}

enum EpisodeNotificationPlanner {
    static func detectNewEpisodes(
        subscriptions: [Subscription],
        preferredDubByAnime: [Int: String],
        previousMaxByAnime: [String: Double]
    ) -> NewEpisodeDetectionResult {
        var updated = previousMaxByAnime
        var planned: [PlannedNewEpisodeNotification] = []

        for subscription in subscriptions {
            let dub = subscription.anime.resolvedDub(preferredID: preferredDubByAnime[subscription.id])
            let episodes = dub.sortedEpisodes
            guard let newMax = episodes.map(\.ordinal).max(), newMax.isFinite else { continue }

            let key = String(subscription.id)
            guard let prevMax = previousMaxByAnime[key] else {
                // First time seeing this subscription: seed baseline without emitting a notification.
                updated[key] = newMax
                continue
            }

            if newMax > prevMax {
                let newEpisodes = episodes
                    .filter { $0.ordinal > prevMax }
                    .sorted { $0.ordinal < $1.ordinal }
                guard !newEpisodes.isEmpty else {
                    updated[key] = newMax
                    continue
                }

                let dubTitle = dub.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let dubSuffix = dubTitle.isEmpty ? "" : " · \(dubTitle)"
                let maxOrdText = Episode.formatOrdinal(newMax)

                let body: String
                if newEpisodes.count == 1, let ep = newEpisodes.first {
                    let ordText = Episode.formatOrdinal(ep.ordinal)
                    let trimmedName = ep.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let isRedundantName = trimmedName.isEmpty
                        || trimmedName.caseInsensitiveCompare("Серия \(ordText)") == .orderedSame
                        || trimmedName.caseInsensitiveCompare("Episode \(ordText)") == .orderedSame
                    if isRedundantName {
                        body = L10n.t(
                            "Серия \(ordText) уже доступна\(dubSuffix)",
                            "Episode \(ordText) is now available\(dubSuffix)"
                        )
                    } else {
                        body = L10n.t(
                            "Серия \(ordText) «\(trimmedName)» уже доступна\(dubSuffix)",
                            "Episode \(ordText) \"\(trimmedName)\" is now available\(dubSuffix)"
                        )
                    }
                } else {
                    body = L10n.t(
                        "Вышло \(newEpisodes.count) новых серий (до \(maxOrdText)-й)\(dubSuffix)",
                        "\(newEpisodes.count) new episodes available (up to Ep. \(maxOrdText))\(dubSuffix)"
                    )
                }

                planned.append(
                    PlannedNewEpisodeNotification(
                        identifier: "anishelf.new.\(subscription.id).\(newMax)",
                        animeID: subscription.id,
                        episodeOrdinal: newMax,
                        title: L10n.t("Новая серия: \(subscription.anime.title)", "New Episode: \(subscription.anime.title)"),
                        body: body
                    )
                )
                updated[key] = newMax
            }
        }

        return NewEpisodeDetectionResult(notifications: planned, updatedMaxByAnime: updated)
    }

    static func plannedAiringAlerts(
        subscriptions: [Subscription],
        airingByAnime: [Int: NextAiringInfo],
        now: Date = Date()
    ) -> [PlannedAiringAlert] {
        var alerts: [PlannedAiringAlert] = []
        for subscription in subscriptions {
            guard let airing = airingByAnime[subscription.id],
                  airing.episode > 0,
                  airing.airingAt.isFinite,
                  airing.airingDate > now else { continue }
            alerts.append(
                PlannedAiringAlert(
                    identifier: "anishelf.airing.\(subscription.id).\(airing.episode)",
                    animeID: subscription.id,
                    episode: airing.episode,
                    title: L10n.t("Выходит новая серия: \(subscription.anime.title)", "New Episode Airing: \(subscription.anime.title)"),
                    body: L10n.t("Серия \(airing.episode) выходит по расписанию", "Episode \(airing.episode) is airing now"),
                    fireDate: airing.airingDate
                )
            )
        }
        return alerts.sorted {
            if $0.fireDate != $1.fireDate { return $0.fireDate < $1.fireDate }
            if $0.animeID != $1.animeID { return $0.animeID < $1.animeID }
            return $0.episode < $1.episode
        }
    }
}

@MainActor
final class EpisodeNotificationService: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = EpisodeNotificationService()

    @Published private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    @Published private(set) var scheduledAiringCount: Int = 0
    @Published var pendingOpenAnimeID: Int?

    private let baselineDefaultsKey = "anishelf.notifications.lastKnownMaxEpisode.v1"
    private var isDelegateConfigured = false

    private override init() {
        super.init()
    }

    var isAuthorized: Bool {
        authorizationStatus == .authorized || authorizationStatus == .provisional
    }

    func configureDelegate() {
        guard !AniShelfApp.isTesting, !isDelegateConfigured else { return }
        isDelegateConfigured = true
        UNUserNotificationCenter.current().delegate = self
        Task { await refreshStatus() }
    }

    func refreshStatus() async {
        guard !AniShelfApp.isTesting else { return }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        authorizationStatus = settings.authorizationStatus
        let pending = await center.pendingNotificationRequests()
        scheduledAiringCount = pending.filter { $0.identifier.hasPrefix("anishelf.airing.") }.count
    }

    @discardableResult
    func requestAuthorizationIfNeeded() async -> Bool {
        guard !AniShelfApp.isTesting else { return false }
        await refreshStatus()
        if isAuthorized { return true }
        guard authorizationStatus == .notDetermined else { return false }
        let center = UNUserNotificationCenter.current()
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            await refreshStatus()
            return granted
        } catch {
            await refreshStatus()
            return false
        }
    }

    func processSubscriptionRefresh(
        subscriptions: [Subscription],
        preferredDubByAnime: [Int: String],
        notifyNewEpisodes: Bool
    ) async {
        let previous = loadBaseline()
        let result = EpisodeNotificationPlanner.detectNewEpisodes(
            subscriptions: subscriptions,
            preferredDubByAnime: preferredDubByAnime,
            previousMaxByAnime: previous
        )
        saveBaseline(result.updatedMaxByAnime)

        guard notifyNewEpisodes, !result.notifications.isEmpty, !AniShelfApp.isTesting else { return }
        await refreshStatus()
        guard isAuthorized else { return }

        let center = UNUserNotificationCenter.current()
        for item in result.notifications {
            let content = UNMutableNotificationContent()
            content.title = item.title
            content.body = item.body
            content.sound = .default
            content.userInfo = [
                "animeId": item.animeID,
                "episodeOrdinal": item.episodeOrdinal
            ]
            let request = UNNotificationRequest(
                identifier: item.identifier,
                content: content,
                trigger: nil
            )
            try? await center.add(request)
        }
    }

    func rescheduleAiringAlerts(
        subscriptions: [Subscription],
        airingByAnime: [Int: NextAiringInfo],
        enabled: Bool
    ) async {
        guard !AniShelfApp.isTesting else { return }
        let center = UNUserNotificationCenter.current()
        let existing = await center.pendingNotificationRequests()
        let oldIDs = existing.map(\.identifier).filter { $0.hasPrefix("anishelf.airing.") }
        if !oldIDs.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: oldIDs)
        }

        await refreshStatus()
        guard enabled, isAuthorized else {
            scheduledAiringCount = 0
            return
        }

        let alerts = EpisodeNotificationPlanner.plannedAiringAlerts(
            subscriptions: subscriptions,
            airingByAnime: airingByAnime
        )
        let calendar = Calendar.current
        var scheduled = 0
        for alert in alerts {
            let content = UNMutableNotificationContent()
            content.title = alert.title
            content.body = alert.body
            content.sound = .default
            content.userInfo = [
                "animeId": alert.animeID,
                "episodeOrdinal": Double(alert.episode)
            ]
            let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: alert.fireDate)
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            let request = UNNotificationRequest(
                identifier: alert.identifier,
                content: content,
                trigger: trigger
            )
            do {
                try await center.add(request)
                scheduled += 1
            } catch {
                // Skip individual scheduling failures cleanly.
            }
        }
        scheduledAiringCount = scheduled
    }

    func sendTestNotification() async -> Bool {
        guard !AniShelfApp.isTesting else { return false }
        if authorizationStatus == .notDetermined {
            let granted = await requestAuthorizationIfNeeded()
            guard granted else { return false }
        } else {
            await refreshStatus()
            guard isAuthorized else { return false }
        }

        let content = UNMutableNotificationContent()
        content.title = "AniShelf"
        content.body = L10n.t("Уведомления о новых сериях работают!", "New episode notifications are working!")
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 3, repeats: false)
        let request = UNNotificationRequest(identifier: "anishelf.test", content: content, trigger: trigger)
        do {
            try await UNUserNotificationCenter.current().add(request)
            return true
        } catch {
            return false
        }
    }

    private func loadBaseline() -> [String: Double] {
        guard let raw = UserDefaults.standard.dictionary(forKey: baselineDefaultsKey) else { return [:] }
        var result: [String: Double] = [:]
        for (key, value) in raw {
            if let num = value as? Double, num.isFinite {
                result[key] = num
            } else if let num = value as? NSNumber {
                result[key] = num.doubleValue
            }
        }
        return result
    }

    private func saveBaseline(_ map: [String: Double]) {
        UserDefaults.standard.set(map, forKey: baselineDefaultsKey)
    }

    // MARK: - UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .badge]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let userInfo = response.notification.request.content.userInfo
        let animeID: Int?
        if let id = userInfo["animeId"] as? Int {
            animeID = id
        } else if let num = userInfo["animeId"] as? NSNumber {
            animeID = num.intValue
        } else {
            animeID = nil
        }
        if let animeID {
            await MainActor.run {
                self.pendingOpenAnimeID = animeID
            }
        }
    }
}
