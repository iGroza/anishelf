import Foundation

struct ExternalEpisodeMeta: Equatable {
    var title: String?
    var durationSeconds: Int?
}

struct ExternalAnimeMeta: Equatable {
    var episodeCount: Int?
    var episodes: [Int: ExternalEpisodeMeta]
}

actor EpisodeMetadataService {
    static let shared = EpisodeMetadataService()

    private let session: URLSession
    private var cache: [Int: ExternalAnimeMeta] = [:]
    private var fetchedJikanPages: Set<String> = []
    private let maxBytes = 8 * 1024 * 1024

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        config.httpAdditionalHeaders = ["User-Agent": "AniShelf/1.0 (personal Apple client)"]
        session = URLSession(configuration: config)
    }

    nonisolated static func jikanPage(forEpisode episodeNumber: Int) -> Int {
        ((max(1, episodeNumber) - 1) / 100) + 1
    }

    func fetchMetadata(malID: Int, episodeNumber: Int? = nil) async -> ExternalAnimeMeta? {
        guard malID > 0 else { return nil }

        var meta = cache[malID]
        if meta == nil {
            if let aniZip = await fetchAniZip(malID: malID) {
                meta = aniZip
                cache[malID] = aniZip
            }
        }

        // Paginated Jikan fallback for long-running series (>100 episodes) if AniZip failed or lacks this episode's title.
        let targetEp = episodeNumber ?? 1
        let needsJikanFallback: Bool = {
            guard let existing = meta else { return true }
            if let epNum = episodeNumber, epNum > 0 {
                let title = existing.episodes[epNum]?.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                return title.isEmpty
            }
            return existing.episodes.isEmpty
        }()

        if needsJikanFallback {
            let page = Self.jikanPage(forEpisode: targetEp)
            let pageKey = "\(malID)-p\(page)"
            if !fetchedJikanPages.contains(pageKey) {
                fetchedJikanPages.insert(pageKey)
                let jikanEpisodes = await fetchJikanPage(malID: malID, page: page)
                if !jikanEpisodes.isEmpty {
                    var merged = meta ?? ExternalAnimeMeta(episodeCount: nil, episodes: [:])
                    for (epNum, epMeta) in jikanEpisodes {
                        if let existing = merged.episodes[epNum] {
                            let existingTitle = existing.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                            merged.episodes[epNum] = ExternalEpisodeMeta(
                                title: existingTitle.isEmpty ? epMeta.title : existing.title,
                                durationSeconds: existing.durationSeconds ?? epMeta.durationSeconds
                            )
                        } else {
                            merged.episodes[epNum] = epMeta
                        }
                    }
                    meta = merged
                    cache[malID] = merged
                }
            }
        }

        return meta
    }

    private func fetchAniZip(malID: Int) async -> ExternalAnimeMeta? {
        let urlString = "https://api.ani.zip/mappings?mal_id=\(malID)"
        guard let url = URLPolicy.remote(urlString, kind: .api) else { return nil }

        do {
            let (bytes, response) = try await session.bytes(from: url)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  response.expectedContentLength <= Int64(maxBytes) else {
                return nil
            }
            var data = Data()
            for try await byte in bytes {
                if data.count % 8192 == 0 { try Task.checkCancellation() }
                guard data.count < maxBytes else { return nil }
                data.append(byte)
            }
            let parsed = Self.parseAniZip(data: data)
            if !parsed.episodes.isEmpty || parsed.episodeCount != nil {
                return parsed
            }
            return nil
        } catch {
            return nil
        }
    }

    private func fetchJikanPage(malID: Int, page: Int) async -> [Int: ExternalEpisodeMeta] {
        let urlString = "https://api.jikan.moe/v4/anime/\(malID)/episodes?page=\(max(1, page))"
        guard let url = URLPolicy.remote(urlString, kind: .api) else { return [:] }

        do {
            let (bytes, response) = try await session.bytes(from: url)
            guard let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  response.expectedContentLength <= Int64(maxBytes) else {
                return [:]
            }
            var data = Data()
            for try await byte in bytes {
                if data.count % 4096 == 0 { try Task.checkCancellation() }
                guard data.count < maxBytes else { return [:] }
                data.append(byte)
            }
            return Self.parseJikanPage(data: data)
        } catch {
            return [:]
        }
    }

    nonisolated static func parseAniZip(data: Data) -> ExternalAnimeMeta {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return ExternalAnimeMeta(episodeCount: nil, episodes: [:])
        }

        func parseInt(_ value: Any?) -> Int? {
            if let i = value as? Int { return i }
            if let d = value as? Double, d.isFinite { return Int(d.rounded()) }
            if let s = value as? String { return Int(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
            return nil
        }

        var map: [Int: ExternalEpisodeMeta] = [:]
        if let episodesDict = root["episodes"] as? [String: Any] {
            for (key, rawEntry) in episodesDict {
                guard let epNum = Int(key), epNum > 0, epNum < 100_000,
                      let entry = rawEntry as? [String: Any] else { continue }
                let rawTitles = entry["title"] as? [String: Any]
                let preferredTitle = pickTitle(from: rawTitles)
                let minutes = parseInt(entry["runtime"]) ?? parseInt(entry["length"])
                let durationSec: Int? = {
                    guard let minutes, minutes > 0, minutes <= 1440 else { return nil }
                    return minutes * 60
                }()
                if preferredTitle != nil || durationSec != nil {
                    map[epNum] = ExternalEpisodeMeta(title: preferredTitle, durationSeconds: durationSec)
                }
            }
        }

        let safeCount: Int? = {
            guard let c = parseInt(root["episodeCount"]), c > 0, c < 100_000 else { return nil }
            return c
        }()
        return ExternalAnimeMeta(episodeCount: safeCount, episodes: map)
    }

    nonisolated static func parseJikanPage(data: Data) -> [Int: ExternalEpisodeMeta] {
        struct Response: Decodable {
            struct Item: Decodable {
                var mal_id: Int
                var title: String?
                var title_romanji: String?
            }
            var data: [Item]?
        }

        guard let decoded = try? JSONDecoder().decode(Response.self, from: data),
              let items = decoded.data else {
            return [:]
        }

        var map: [Int: ExternalEpisodeMeta] = [:]
        for item in items where item.mal_id > 0 && item.mal_id < 100_000 {
            let raw = item.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let romaji = item.title_romanji?.trimmingCharacters(in: .whitespacesAndNewlines)
            let chosen = (raw?.isEmpty == false ? raw : (romaji?.isEmpty == false ? romaji : nil))
            if let chosen {
                map[item.mal_id] = ExternalEpisodeMeta(title: chosen, durationSeconds: nil)
            }
        }
        return map
    }

    private nonisolated static func pickTitle(from titles: [String: Any]?) -> String? {
        guard let titles else { return nil }
        let order = L10n.isEnglish ? ["en", "ru", "x-jat", "ja"] : ["ru", "en", "x-jat", "ja"]
        for key in order {
            if let raw = titles[key] as? String {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    return trimmed
                }
            }
        }
        return nil
    }
}
