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
    private let maxBytes = 8 * 1024 * 1024

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        config.httpAdditionalHeaders = ["User-Agent": "AniShelf/1.0 (personal Apple client)"]
        session = URLSession(configuration: config)
    }

    func fetchMetadata(malID: Int) async -> ExternalAnimeMeta? {
        guard malID > 0 else { return nil }
        if let hit = cache[malID] {
            return hit
        }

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
                cache[malID] = parsed
                return parsed
            }
            return nil
        } catch {
            return nil
        }
    }

    nonisolated static func parseAniZip(data: Data) -> ExternalAnimeMeta {
        struct Response: Decodable {
            struct EpisodeEntry: Decodable {
                var title: [String: String]?
                var runtime: Int?
                var length: Int?
                var absoluteEpisodeNumber: Int?
            }
            var episodeCount: Int?
            var episodes: [String: EpisodeEntry]?
        }

        guard let decoded = try? JSONDecoder().decode(Response.self, from: data) else {
            return ExternalAnimeMeta(episodeCount: nil, episodes: [:])
        }

        var map: [Int: ExternalEpisodeMeta] = [:]
        for (key, entry) in decoded.episodes ?? [:] {
            guard let epNum = Int(key), epNum > 0, epNum < 100_000 else { continue }
            let preferredTitle = pickTitle(from: entry.title)
            let minutes = entry.runtime ?? entry.length
            let durationSec: Int? = {
                guard let minutes, minutes > 0, minutes <= 1440 else { return nil }
                return minutes * 60
            }()
            if preferredTitle != nil || durationSec != nil {
                map[epNum] = ExternalEpisodeMeta(title: preferredTitle, durationSeconds: durationSec)
            }
        }

        let safeCount: Int? = {
            guard let c = decoded.episodeCount, c > 0, c < 100_000 else { return nil }
            return c
        }()
        return ExternalAnimeMeta(episodeCount: safeCount, episodes: map)
    }

    private nonisolated static func pickTitle(from titles: [String: String]?) -> String? {
        guard let titles else { return nil }
        for key in ["ru", "en", "x-jat", "ja"] {
            if let raw = titles[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                return raw
            }
        }
        return nil
    }
}
