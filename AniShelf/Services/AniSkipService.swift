import Foundation

struct AniSkipResult: Equatable {
    var opening: SkipInterval?
    var ending: SkipInterval?
}

actor AniSkipService {
    static let shared = AniSkipService()

    private let session: URLSession
    private var rawCache: [String: Data] = [:]
    private var missCache: Set<String> = []
    private let maxBytes = 512 * 1024

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        config.httpAdditionalHeaders = ["User-Agent": "AniShelf/1.0 (personal Apple client)"]
        session = URLSession(configuration: config)
    }

    nonisolated static func neighborSearchOrder(for episodeNumber: Int) -> [Int] {
        [episodeNumber - 1, episodeNumber + 1, episodeNumber - 2, episodeNumber + 2]
            .filter { $0 > 0 }
    }

    func fetchSkipTimes(
        malID: Int,
        episodeNumber: Int,
        episodeDuration: Double = 0,
        allowNeighborFallback: Bool = true
    ) async -> AniSkipResult? {
        guard malID > 0, episodeNumber > 0 else { return nil }

        let primary = await fetchSingleEpisode(malID: malID, episodeNumber: episodeNumber, episodeDuration: episodeDuration)
        if !allowNeighborFallback || (primary?.opening != nil && primary?.ending != nil) {
            return primary
        }

        // Smart neighboring-episode fallback: when episode N returns 404 or lacks OP (e.g. One Piece ep 299),
        // probe nearest neighbors [N-1, N+1, N-2, N+2] and borrow valid OP/ED timings within duration.
        var neighborResults: [AniSkipResult?] = []
        for neighbor in Self.neighborSearchOrder(for: episodeNumber) {
            if Task.isCancelled { break }
            let result = await fetchSingleEpisode(malID: malID, episodeNumber: neighbor, episodeDuration: episodeDuration)
            neighborResults.append(result)
            let merged = Self.resolveWithNeighborFallback(
                primary: primary,
                neighbors: neighborResults,
                maxDuration: episodeDuration
            )
            if merged?.opening != nil {
                return merged
            }
        }

        return Self.resolveWithNeighborFallback(
            primary: primary,
            neighbors: neighborResults,
            maxDuration: episodeDuration
        )
    }

    private func fetchSingleEpisode(malID: Int, episodeNumber: Int, episodeDuration: Double) async -> AniSkipResult? {
        let key = "\(malID)-\(episodeNumber)"
        if let cachedData = rawCache[key] {
            return Self.parseResponse(data: cachedData, targetDuration: episodeDuration)
        }
        if missCache.contains(key) {
            return nil
        }

        let urlString = "https://api.aniskip.com/v2/skip-times/\(malID)/\(episodeNumber)?types=op&types=ed&types=mixed-op&types=mixed-ed&types=recap&episodeLength=0"
        guard let url = URLPolicy.remote(urlString, kind: .api) else { return nil }

        do {
            let (bytes, response) = try await session.bytes(from: url)
            guard let http = response as? HTTPURLResponse else { return nil }
            if http.statusCode == 404 {
                missCache.insert(key)
                return nil
            }
            guard (200...299).contains(http.statusCode),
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

    nonisolated static func resolveWithNeighborFallback(
        primary: AniSkipResult?,
        neighbors: [AniSkipResult?],
        maxDuration: Double = 0
    ) -> AniSkipResult? {
        let hasDuration = maxDuration.isFinite && maxDuration > 0
        func isValid(_ interval: SkipInterval?) -> Bool {
            guard let range = interval?.validRange else { return false }
            if hasDuration {
                return range.start < maxDuration && range.stop <= maxDuration + 5
            }
            return true
        }

        var opening = isValid(primary?.opening) ? primary?.opening : nil
        var ending = isValid(primary?.ending) ? primary?.ending : nil

        for neighbor in neighbors {
            if opening == nil, let cand = neighbor?.opening, isValid(cand) {
                opening = cand
            }
            if ending == nil, let cand = neighbor?.ending, isValid(cand) {
                ending = cand
            }
            if opening != nil && ending != nil { break }
        }

        guard opening != nil || ending != nil else { return nil }
        return AniSkipResult(opening: opening, ending: ending)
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
