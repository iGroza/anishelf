import Foundation

struct NextAiringInfo: Codable, Equatable {
    var episode: Int
    var airingAt: TimeInterval

    var airingDate: Date {
        Date(timeIntervalSince1970: airingAt)
    }
}

enum ShelfScheduleGroup: Hashable, Comparable {
    case today
    case tomorrow
    case weekday(Int) // 1 = Monday ... 7 = Sunday

    private var sortRank: Int {
        switch self {
        case .today: return 0
        case .tomorrow: return 1
        case .weekday(let day): return 10 + day
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.sortRank < rhs.sortRank
    }

    var title: String {
        switch self {
        case .today: return L10n.t("Сегодня", "Today")
        case .tomorrow: return L10n.t("Завтра", "Tomorrow")
        case .weekday(let day): return ReleaseCountdownFormatter.fullWeekdayName(for: day)
        }
    }
}

struct ShelfReleaseEntry: Equatable {
    var badgeText: String
    var detailLine: String
    var timeLabel: String?
    var weekdayIndex: Int // 1 = Monday ... 7 = Sunday
    var group: ShelfScheduleGroup
    var airingDate: Date?
}

enum ReleaseCountdownFormatter {
    static let shortWeekdays = ["Пн", "Вт", "Ср", "Чт", "Пт", "Сб", "Вс"]
    static let shortWeekdaysEN = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
    static let fullWeekdays = [
        "Понедельник", "Вторник", "Среда", "Четверг", "Пятница", "Суббота", "Воскресенье"
    ]
    static let fullWeekdaysEN = [
        "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"
    ]

    static func shortWeekdayName(for mondayBasedIndex: Int) -> String {
        guard (1...7).contains(mondayBasedIndex) else { return "" }
        return L10n.isEnglish ? shortWeekdaysEN[mondayBasedIndex - 1] : shortWeekdays[mondayBasedIndex - 1]
    }

    static func fullWeekdayName(for mondayBasedIndex: Int) -> String {
        guard (1...7).contains(mondayBasedIndex) else { return L10n.t("Скоро", "Soon") }
        return L10n.isEnglish ? fullWeekdaysEN[mondayBasedIndex - 1] : fullWeekdays[mondayBasedIndex - 1]
    }

    /// Converts Foundation `Calendar.component(.weekday)` (1 = Sun ... 7 = Sat) to Monday-based 1...7.
    static func mondayBasedWeekday(for date: Date, calendar: Calendar = .current) -> Int {
        let sunBased = calendar.component(.weekday, from: date)
        return sunBased == 1 ? 7 : sunBased - 1
    }

    static func entry(
        for anime: Anime,
        airing: NextAiringInfo?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> ShelfReleaseEntry? {
        if let airing, airing.airingAt > 0 {
            let date = airing.airingDate
            let diff = date.timeIntervalSince(now)
            let weekday = mondayBasedWeekday(for: date, calendar: calendar)
            let shortDay = shortWeekdayName(for: weekday)

            let timeFormatter = DateFormatter()
            timeFormatter.locale = Locale(identifier: "ru_RU")
            timeFormatter.timeZone = calendar.timeZone
            timeFormatter.dateFormat = "HH:mm"
            let timeStr = timeFormatter.string(from: date)

            let group: ShelfScheduleGroup
            if calendar.isDate(date, inSameDayAs: now) {
                group = .today
            } else if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
                      calendar.isDate(date, inSameDayAs: tomorrow) {
                group = .tomorrow
            } else {
                group = .weekday(weekday)
            }

            let countdown = formatCountdown(seconds: diff)
            let epShort = L10n.t("С.", "Ep.")
            let badgeText: String
            switch group {
            case .today:
                badgeText = "\(epShort)\(airing.episode) · \(L10n.t("Сегодня", "Today")) \(timeStr)"
            case .tomorrow:
                badgeText = "\(epShort)\(airing.episode) · \(L10n.t("Завтра", "Tomorrow")) \(timeStr)"
            case .weekday:
                badgeText = "\(epShort)\(airing.episode) · \(shortDay) · \(countdown)"
            }

            let detailLine = "\(L10n.t("Серия", "Episode")) \(airing.episode) · \(countdown)"
            return ShelfReleaseEntry(
                badgeText: badgeText,
                detailLine: detailLine,
                timeLabel: timeStr,
                weekdayIndex: weekday,
                group: group,
                airingDate: date
            )
        }

        // Fallback to AniLiberty publishDay when ongoing.
        guard anime.isOngoing == true else { return nil }
        if let value = anime.publishDay?.value, (1...7).contains(value) {
            let todayWeekday = mondayBasedWeekday(for: now, calendar: calendar)
            let tomorrowWeekday = todayWeekday == 7 ? 1 : todayWeekday + 1
            let daysUntil = (value - todayWeekday + 7) % 7

            let group: ShelfScheduleGroup
            let badgeText: String
            let detailLine: String
            if value == todayWeekday {
                group = .today
                badgeText = L10n.t("Сегодня · новая серия", "Today · new episode")
                detailLine = L10n.t(
                    "Выходит сегодня (\(fullWeekdayName(for: value).lowercased()))",
                    "Airs today (\(fullWeekdayName(for: value)))"
                )
            } else if value == tomorrowWeekday {
                group = .tomorrow
                badgeText = L10n.t("Завтра · новая серия", "Tomorrow · new episode")
                detailLine = L10n.t(
                    "Выходит завтра (\(fullWeekdayName(for: value).lowercased()))",
                    "Airs tomorrow (\(fullWeekdayName(for: value)))"
                )
            } else {
                group = .weekday(value)
                let shortDay = shortWeekdayName(for: value)
                badgeText = L10n.t("\(shortDay) · через \(daysUntil) дн.", "\(shortDay) · in \(daysUntil)d")
                detailLine = L10n.t(
                    "Выходит: \(fullWeekdayName(for: value)) · через \(daysUntil) дн.",
                    "Airs \(fullWeekdayName(for: value)) · in \(daysUntil)d"
                )
            }

            return ShelfReleaseEntry(
                badgeText: badgeText,
                detailLine: detailLine,
                timeLabel: nil,
                weekdayIndex: value,
                group: group,
                airingDate: nil
            )
        }

        if let desc = anime.publishDay?.description?.trimmingCharacters(in: .whitespacesAndNewlines), !desc.isEmpty {
            return ShelfReleaseEntry(
                badgeText: desc,
                detailLine: "Выходит: \(desc)",
                timeLabel: nil,
                weekdayIndex: 7,
                group: .weekday(7),
                airingDate: nil
            )
        }

        return nil
    }

    static func formatCountdown(seconds: TimeInterval) -> String {
        guard seconds.isFinite else { return L10n.t("скоро", "soon") }
        if seconds <= 0 {
            return L10n.t("уже вышла", "out now")
        }
        let totalMinutes = Int(seconds / 60)
        if totalMinutes < 60 {
            let m = max(1, totalMinutes)
            return L10n.t("через \(m) мин.", "in \(m)m")
        }
        let totalHours = totalMinutes / 60
        let remMinutes = totalMinutes % 60
        if totalHours < 24 {
            if remMinutes == 0 {
                return L10n.t("через \(totalHours) ч.", "in \(totalHours)h")
            }
            return L10n.t("через \(totalHours) ч. \(remMinutes) мин.", "in \(totalHours)h \(remMinutes)m")
        }
        let days = totalHours / 24
        let remHours = totalHours % 24
        if remHours == 0 || days >= 3 {
            return L10n.t("через \(days) дн.", "in \(days)d")
        }
        return L10n.t("через \(days) дн. \(remHours) ч.", "in \(days)d \(remHours)h")
    }
}

actor AiringScheduleService {
    static let shared = AiringScheduleService()

    private let session: URLSession
    private let cacheFileName = "airing-schedule.json"
    private let maxBytes = 512 * 1024
    private let ttl: TimeInterval = 15 * 60

    private struct CacheSnapshot: Codable {
        var fetchedAt: Date
        var entries: [Int: NextAiringInfo]
    }

    private var cached: CacheSnapshot?

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        config.httpAdditionalHeaders = [
            "Content-Type": "application/json",
            "Accept": "application/json",
            "User-Agent": "AniShelf/1.0 (personal Apple client)"
        ]
        session = URLSession(configuration: config)
        cached = DiskStore.read(CacheSnapshot.self, name: cacheFileName)
    }

    func cachedEntries() -> [Int: NextAiringInfo] {
        cached?.entries ?? [:]
    }

    func fetchNextAiring(malIDs: [Int], forceRefresh: Bool = false) async -> [Int: NextAiringInfo] {
        let uniqueIDs = Array(Set(malIDs.filter { $0 > 0 })).sorted()
        guard !uniqueIDs.isEmpty else { return cached?.entries ?? [:] }

        if !forceRefresh,
           let cached,
           Date().timeIntervalSince(cached.fetchedAt) < ttl,
           uniqueIDs.allSatisfy({ cached.entries[$0] != nil }) {
            return cached.entries
        }

        guard let url = URLPolicy.remote("https://graphql.anilist.co", kind: .api) else {
            return cached?.entries ?? [:]
        }

        let query = """
        query ($ids: [Int]) {
          Page(perPage: 50) {
            media(idMal_in: $ids, type: ANIME) {
              idMal
              nextAiringEpisode {
                episode
                airingAt
                timeUntilAiring
              }
            }
          }
        }
        """

        struct GraphQLBody: Encodable {
            let query: String
            let variables: [String: [Int]]
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = try? JSONEncoder().encode(
            GraphQLBody(query: query, variables: ["ids": Array(uniqueIDs.prefix(50))])
        )

        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  response.expectedContentLength <= Int64(maxBytes) else {
                return cached?.entries ?? [:]
            }
            var data = Data()
            for try await byte in bytes {
                if data.count % 4096 == 0 { try Task.checkCancellation() }
                guard data.count < maxBytes else { return cached?.entries ?? [:] }
                data.append(byte)
            }
            let parsed = Self.parseBatchResponse(data: data)
            var merged = cached?.entries ?? [:]
            for (k, v) in parsed {
                merged[k] = v
            }
            let snapshot = CacheSnapshot(fetchedAt: Date(), entries: merged)
            cached = snapshot
            try? DiskStore.write(snapshot, name: cacheFileName)
            return merged
        } catch {
            return cached?.entries ?? [:]
        }
    }

    nonisolated static func parseBatchResponse(data: Data) -> [Int: NextAiringInfo] {
        struct Response: Decodable {
            struct DataPayload: Decodable {
                struct Page: Decodable {
                    struct Media: Decodable {
                        struct NextAiring: Decodable {
                            var episode: Int
                            var airingAt: TimeInterval
                        }
                        var idMal: Int?
                        var nextAiringEpisode: NextAiring?
                    }
                    var media: [Media]?
                }
                var Page: Page?
            }
            var data: DataPayload?
        }

        guard let decoded = try? JSONDecoder().decode(Response.self, from: data),
              let mediaList = decoded.data?.Page?.media else {
            return [:]
        }

        var result: [Int: NextAiringInfo] = [:]
        for item in mediaList {
            guard let malID = item.idMal,
                  malID > 0,
                  let next = item.nextAiringEpisode,
                  next.episode > 0,
                  next.airingAt.isFinite,
                  next.airingAt > 0 else { continue }
            result[malID] = NextAiringInfo(episode: next.episode, airingAt: next.airingAt)
        }
        return result
    }
}
