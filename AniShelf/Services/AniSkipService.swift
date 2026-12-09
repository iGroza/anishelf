import Foundation

struct AniSkipResult: Equatable {
    var opening: SkipInterval?
    var ending: SkipInterval?
}

actor AniSkipService {
    static let shared = AniSkipService()

    private let session: URLSession
    private var rawCache: [String: Data] = [:]
    private let maxBytes = 512 * 1024

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        config.httpAdditionalHeaders = ["User-Agent": "AniShelf/1.0 (personal Apple client)"]
        session = URLSession(configuration: config)
    }

    func fetchSkipTimes(malID: Int, episodeNumber: Int, episodeDuration: Double = 0) async -> AniSkipResult? {
        guard malID > 0, episodeNumber > 0 else { return nil }
        let key = "\(malID)-\(episodeNumber)"
        if let cachedData = rawCache[key] {
            return Self.parseResponse(data: cachedData, targetDuration: episodeDuration)
        }

        let urlString = "https://api.aniskip.com/v2/skip-times/\(malID)/\(episodeNumber)?types=op&types=ed&episodeLength=0"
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
                if data.count % 4096 == 0 { try Task.checkCancellation() }
                guard data.count < maxBytes else { return nil }
                data.append(byte)
            }
            rawCache[key] = data
            return Self.parseResponse(data: data, targetDuration: episodeDuration)
        } catch {
            return nil
        }
    }

    nonisolated static func parseResponse(data: Data, targetDuration: Double = 0) -> AniSkipResult {
        struct Response: Decodable {
            struct Item: Decodable {
                struct Interval: Decodable {
                    var startTime: Double
                    var endTime: Double
                }
                var interval: Interval
                var skipType: String
                var episodeLength: Double?
            }
            var found: Bool?
            var results: [Item]?
        }

        guard let decoded = try? JSONDecoder().decode(Response.self, from: data),
              decoded.found == true,
              let results = decoded.results else {
            return AniSkipResult(opening: nil, ending: nil)
        }

        var opCandidates: [(interval: SkipInterval, length: Double?)] = []
        var edCandidates: [(interval: SkipInterval, length: Double?)] = []

        for item in results {
            let start = item.interval.startTime
            let stop = item.interval.endTime
            guard start.isFinite, stop.isFinite, start >= 0, stop > start, stop <= 86_400 else { continue }
            let len: Double? = {
                guard let l = item.episodeLength, l.isFinite, l > 0 else { return nil }
                return l
            }()
            switch item.skipType.lowercased() {
            case "op", "mixed-op":
                opCandidates.append((SkipInterval(start: start, stop: stop), len))
            case "ed", "mixed-ed":
                edCandidates.append((SkipInterval(start: start, stop: stop), len))
            default:
                break
            }
        }

        return AniSkipResult(
            opening: bestCandidate(from: opCandidates, targetDuration: targetDuration),
            ending: bestCandidate(from: edCandidates, targetDuration: targetDuration)
        )
    }

    private nonisolated static func bestCandidate(
        from candidates: [(interval: SkipInterval, length: Double?)],
        targetDuration: Double
    ) -> SkipInterval? {
        guard !candidates.isEmpty else { return nil }
        guard targetDuration.isFinite, targetDuration > 0 else {
            return candidates.first?.interval
        }
        return candidates.min { lhs, rhs in
            let lDiff = lhs.length.map { abs($0 - targetDuration) } ?? Double.greatestFiniteMagnitude
            let rDiff = rhs.length.map { abs($0 - targetDuration) } ?? Double.greatestFiniteMagnitude
            return lDiff < rDiff
        }?.interval
    }
}
