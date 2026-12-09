import Foundation

enum EpisodeSortOrder: String, CaseIterable, Identifiable {
    case ascending
    case descending

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ascending: return "Сначала 1-я"
        case .descending: return "Сначала новые"
        }
    }

    var symbol: String {
        switch self {
        case .ascending: return "arrow.up.arrow.down"
        case .descending: return "arrow.down.to.line"
        }
    }
}

struct EpisodeRangeBucket: Identifiable, Equatable, Hashable {
    let id: String
    let title: String
    let startIndex: Int
    let endIndex: Int
}

enum EpisodePickerEngine {
    /// Builds range buckets for long series:
    /// - > 100 episodes: chunks of 100 (1–100, 101–200, ...)
    /// - 40...100 episodes: chunks of 25 (1–25, 26–50, ...)
    /// - < 40 episodes: no range chips needed
    static func rangeBuckets(for sortedEpisodes: [Episode], explicitChunkSize: Int? = nil) -> [EpisodeRangeBucket] {
        let count = sortedEpisodes.count
        let chunkSize: Int
        if let explicitChunkSize, explicitChunkSize > 0 {
            chunkSize = explicitChunkSize
        } else if count > 100 {
            chunkSize = 100
        } else if count >= 40 {
            chunkSize = 25
        } else {
            return []
        }

        var buckets: [EpisodeRangeBucket] = []
        var start = 0
        while start < count {
            let end = min(start + chunkSize - 1, count - 1)
            let firstLabel = formattedOrdinal(sortedEpisodes[start].ordinal)
            let lastLabel = formattedOrdinal(sortedEpisodes[end].ordinal)
            let title = start == end ? firstLabel : "\(firstLabel)–\(lastLabel)"
            buckets.append(
                EpisodeRangeBucket(
                    id: "\(start)-\(end)",
                    title: title,
                    startIndex: start,
                    endIndex: end
                )
            )
            start += chunkSize
        }
        return buckets
    }

    static func filter(
        episodes sortedEpisodes: [Episode],
        query: String,
        range: EpisodeRangeBucket?,
        sort: EpisodeSortOrder
    ) -> [Episode] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let base: [Episode]
        if !trimmed.isEmpty {
            let lowered = trimmed.lowercased()
            let numericToken = extractNumericToken(from: lowered)
            base = sortedEpisodes.filter { episode in
                let ordStr = formattedOrdinal(episode.ordinal).lowercased()
                if let numericToken {
                    if ordStr == numericToken || ordStr.hasPrefix(numericToken) {
                        return true
                    }
                    if let parsed = Double(numericToken), abs(episode.ordinal - parsed) < 0.001 {
                        return true
                    }
                }
                if episode.title.lowercased().contains(lowered) {
                    return true
                }
                if let name = episode.name?.lowercased(), name.contains(lowered) {
                    return true
                }
                return false
            }
        } else if let range,
                  range.startIndex >= 0,
                  range.endIndex < sortedEpisodes.count,
                  range.startIndex <= range.endIndex {
            base = Array(sortedEpisodes[range.startIndex...range.endIndex])
        } else {
            base = sortedEpisodes
        }

        return sort == .ascending ? base : base.reversed()
    }

    static func jumpTarget(in sortedEpisodes: [Episode], query: String) -> Episode? {
        guard let token = extractNumericToken(from: query.lowercased()),
              let targetNumber = Double(token),
              targetNumber.isFinite,
              targetNumber >= 0 else {
            return nil
        }
        return sortedEpisodes.first { abs($0.ordinal - targetNumber) < 0.001 }
    }

    static func recommendedScrollTarget(
        in sortedEpisodes: [Episode],
        currentEpisodeID: String?,
        progress: [String: PlaybackProgress]
    ) -> String? {
        if let currentEpisodeID, sortedEpisodes.contains(where: { $0.id == currentEpisodeID }) {
            return currentEpisodeID
        }
        if let inProgress = sortedEpisodes.first(where: {
            guard let p = progress[$0.id] else { return false }
            return !p.completed && p.seconds > 0
        }) {
            return inProgress.id
        }
        if let lastCompletedOrdinal = sortedEpisodes
            .filter({ progress[$0.id]?.completed == true })
            .map(\.ordinal)
            .max(),
           let nextAfter = sortedEpisodes.first(where: { $0.ordinal > lastCompletedOrdinal }) {
            return nextAfter.id
        }
        return sortedEpisodes.first?.id
    }

    static func bucketContaining(
        episodeID: String?,
        in sortedEpisodes: [Episode],
        buckets: [EpisodeRangeBucket]
    ) -> EpisodeRangeBucket? {
        guard let episodeID,
              let index = sortedEpisodes.firstIndex(where: { $0.id == episodeID }) else {
            return nil
        }
        return buckets.first { index >= $0.startIndex && index <= $0.endIndex }
    }

    private static func formattedOrdinal(_ ordinal: Double) -> String {
        guard ordinal.isFinite && ordinal >= 0 && ordinal < 100_000 else { return "?" }
        if ordinal.rounded() == ordinal {
            return String(Int(ordinal))
        }
        return ordinal.formatted(.number.precision(.fractionLength(0...1)))
    }

    private static func extractNumericToken(from text: String) -> String? {
        let cleaned = text
            .replacingOccurrences(of: "серия", with: "")
            .replacingOccurrences(of: "ep", with: "")
            .replacingOccurrences(of: "#", with: "")
            .replacingOccurrences(of: ",", with: ".")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty,
              cleaned.allSatisfy({ $0.isNumber || $0 == "." }),
              cleaned.filter({ $0 == "." }).count <= 1 else {
            return nil
        }
        return cleaned
    }
}
