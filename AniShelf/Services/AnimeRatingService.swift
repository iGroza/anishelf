import Combine
import Foundation

struct PlatformRating: Codable, Equatable, Hashable, Sendable {
    var platform: String
    var score: Double
}

struct AnimeRatingsSummary: Codable, Equatable, Sendable {
    var sources: [PlatformRating]

    var average: Double? {
        let valid = sources.map(\.score).filter { $0.isFinite && $0 > 0 && $0 <= 10 }
        guard !valid.isEmpty else { return nil }
        return valid.reduce(0, +) / Double(valid.count)
    }

    var formattedAverage: String? {
        guard let avg = average else { return nil }
        return String(format: "%.1f", avg)
    }

    var breakdownText: String {
        sources
            .filter { $0.score.isFinite && $0.score > 0 && $0.score <= 10 }
            .map { "\($0.platform) \(String(format: "%.1f", $0.score))" }
            .joined(separator: " · ")
    }

    static func from(
        mal: Double? = nil,
        aniListScore100: Int? = nil,
        shikimori: Double? = nil,
        kinopoisk: Double? = nil,
        imdb: Double? = nil
    ) -> AnimeRatingsSummary {
        var list: [PlatformRating] = []
        func appendIfValid(_ platform: String, _ value: Double?) {
            guard let v = value, v.isFinite, v > 0, v <= 10 else { return }
            list.append(PlatformRating(platform: platform, score: v))
        }
        appendIfValid("MAL", mal)
        if let al = aniListScore100, al > 0, al <= 100 {
            appendIfValid("AniList", Double(al) / 10.0)
        }
        appendIfValid("Shiki", shikimori)
        appendIfValid("KP", kinopoisk)
        appendIfValid("IMDb", imdb)
        return AnimeRatingsSummary(sources: list)
    }
}

actor AnimeRatingService {
    static let shared = AnimeRatingService()

    private let session: URLSession
    private let cacheFile = "anime-ratings.json"
    private let ttl: TimeInterval = 24 * 60 * 60
    private let maxBytes = 256 * 1024

    private struct CachedEntry: Codable {
        var fetchedAt: Date
        var summary: AnimeRatingsSummary
    }

    private var cache: [Int: CachedEntry] = [:]

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 12
        config.httpAdditionalHeaders = ["User-Agent": "AniShelf/1.0 (personal Apple client)"]
        session = URLSession(configuration: config)
        cache = DiskStore.read([Int: CachedEntry].self, name: cacheFile) ?? [:]
    }

    func cachedSummary(for animeID: Int) -> AnimeRatingsSummary? {
        cache[animeID]?.summary
    }

    func fetchSummary(for anime: Anime) async -> AnimeRatingsSummary? {
        if let hit = cache[anime.id], Date().timeIntervalSince(hit.fetchedAt) < ttl {
            return hit.summary
        }

        let malID = anime.effectiveMalID ?? 0
        let shikiID = anime.shikimori?.id ?? malID

        async let aniListScore = fetchAniListScore(malID: malID)
        async let shikiScore = fetchShikimoriScore(shikiID: shikiID)
        async let jikanScore = fetchJikanScore(malID: malID)

        let (al, shiki, mal) = await (aniListScore, shikiScore, jikanScore)
        let summary = AnimeRatingsSummary.from(
            mal: mal,
            aniListScore100: al,
            shikimori: shiki
        )
        guard summary.average != nil else { return cache[anime.id]?.summary }

        cache[anime.id] = CachedEntry(fetchedAt: Date(), summary: summary)
        let snapshot = cache
        DiskStore.writeAsync(snapshot, name: cacheFile)
        return summary
    }

    private func fetchAniListScore(malID: Int) async -> Int? {
        guard malID > 0, let url = URLPolicy.remote("https://graphql.anilist.co", kind: .api) else { return nil }
        struct Body: Encodable {
            let query: String
            let variables: [String: Int]
        }
        struct Response: Decodable {
            struct DataPayload: Decodable {
                struct Media: Decodable { var averageScore: Int? }
                var Media: Media?
            }
            var data: DataPayload?
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONEncoder().encode(
            Body(query: "query ($id: Int) { Media(idMal: $id, type: ANIME) { averageScore } }", variables: ["id": malID])
        )
        guard let data = await fetchBounded(request: req),
              let decoded = try? JSONDecoder().decode(Response.self, from: data) else {
            return nil
        }
        return decoded.data?.Media?.averageScore
    }

    private func fetchShikimoriScore(shikiID: Int) async -> Double? {
        guard shikiID > 0, let url = URLPolicy.remote("https://shikimori.one/api/animes/\(shikiID)", kind: .api) else {
            return nil
        }
        struct Response: Decodable { var score: String? }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        guard let data = await fetchBounded(request: req),
              let decoded = try? JSONDecoder().decode(Response.self, from: data),
              let raw = decoded.score,
              let parsed = Double(raw),
              parsed > 0 else {
            return nil
        }
        return parsed
    }

    private func fetchJikanScore(malID: Int) async -> Double? {
        guard malID > 0, let url = URLPolicy.remote("https://api.jikan.moe/v4/anime/\(malID)", kind: .api) else {
            return nil
        }
        struct Response: Decodable {
            struct Item: Decodable { var score: Double? }
            var data: Item?
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        guard let data = await fetchBounded(request: req),
              let decoded = try? JSONDecoder().decode(Response.self, from: data),
              let score = decoded.data?.score,
              score > 0 else {
            return nil
        }
        return score
    }

    private func fetchBounded(request: URLRequest) async -> Data? {
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  response.expectedContentLength <= Int64(maxBytes) else {
                return nil
            }
            var data = Data()
            for try await byte in bytes {
                if data.count % 4096 == 0 { try Task.checkCancellation() }
                guard data.count < maxBytes else { return nil }
                data.append(byte)
            }
            return data
        } catch {
            return nil
        }
    }
}

@MainActor
final class RatingsStore: ObservableObject {
    static let shared = RatingsStore()

    @Published private(set) var summaries: [Int: AnimeRatingsSummary] = [:]
    private var inFlight: Set<Int> = []
    private var pendingUpdates: [Int: AnimeRatingsSummary] = [:]
    private var flushTask: Task<Void, Never>?

    init() {}

    func loadIfNeeded(for anime: Anime) {
        guard !AniShelfApp.isTesting, summaries[anime.id] == nil, !inFlight.contains(anime.id) else { return }
        inFlight.insert(anime.id)
        Task { @MainActor [weak self] in
            defer { self?.inFlight.remove(anime.id) }
            if let cached = await AnimeRatingService.shared.cachedSummary(for: anime.id) {
                self?.enqueueUpdate(animeID: anime.id, summary: cached)
            }
            if let fetched = await AnimeRatingService.shared.fetchSummary(for: anime) {
                self?.enqueueUpdate(animeID: anime.id, summary: fetched)
            }
        }
    }

    /// Coalesces rapid rating responses into a single @Published update every ~250ms
    /// to avoid re-render storms while scrolling grids/lists.
    func enqueueUpdate(animeID: Int, summary: AnimeRatingsSummary) {
        if summaries[animeID] == summary && pendingUpdates[animeID] == nil {
            return
        }
        pendingUpdates[animeID] = summary
        guard flushTask == nil else { return }
        flushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            self?.flushPendingUpdates()
        }
    }

    func flushPendingUpdates() {
        flushTask?.cancel()
        flushTask = nil
        guard !pendingUpdates.isEmpty else { return }
        var next = summaries
        for (id, summary) in pendingUpdates {
            next[id] = summary
        }
        pendingUpdates.removeAll()
        summaries = next
    }
}
