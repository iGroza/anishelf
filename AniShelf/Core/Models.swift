import Foundation

struct AnimeName: Codable, Hashable { var main: String; var english: String? }
struct Poster: Codable, Hashable { var src: String?; var preview: String? }
struct Anime: Codable, Identifiable, Hashable {
    let id: Int
    var name: AnimeName
    var poster: Poster?
    var description: String?
    var year: Int?
    var episodes: [Episode]?
    var isOngoing: Bool?
    var title: String { name.main }
    var posterURL: URL? {
        guard let path = poster?.preview ?? poster?.src else { return nil }
        return URLPolicy.remote(path.hasPrefix("/") ? "https://aniliberty.top" + path : path)
    }
    var sortedEpisodes: [Episode] {
        var ids = Set<String>()
        return (episodes ?? []).filter { $0.ordinal.isFinite && $0.ordinal >= 0 && $0.ordinal < 100_000 && ids.insert($0.id).inserted }
            .sorted { $0.ordinal == $1.ordinal ? $0.id < $1.id : $0.ordinal < $1.ordinal }
    }
}
struct SkipInterval: Codable, Hashable { var start: Double?; var stop: Double? }
struct Episode: Codable, Identifiable, Hashable {
    let id: String
    var name: String?
    var ordinal: Double
    var hls480: String?
    var hls720: String?
    var hls1080: String?
    var opening: SkipInterval?
    var ending: SkipInterval?
    var duration: Int?
    var title: String {
        let number = ordinal.isFinite ? ordinal.formatted(.number.precision(.fractionLength(0...1))) : "?"
        return "Серия \(number)" + ((name?.isEmpty == false) ? " · \(name!)" : "")
    }
    func streamURL(quality: VideoQuality) -> URL? {
        let choices: [String?]
        switch quality {
        case .p480: choices = [hls480, hls720, hls1080]
        case .p720: choices = [hls720, hls480, hls1080]
        case .p1080: choices = [hls1080, hls720, hls480]
        }
        return choices.compactMap(URLPolicy.remote).first
    }
}
enum VideoQuality: String, Codable, CaseIterable, Identifiable {
    case p480, p720, p1080
    var id: String { rawValue }
    var title: String { String(rawValue.dropFirst()) + "p" }
}
enum URLPolicy {
    static func remote(_ string: String?) -> URL? {
        guard let string, let url = URL(string: string), url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), !host.isEmpty, url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, host.contains("."), !host.hasSuffix(".local"),
              !host.hasSuffix(".localhost"), !host.contains(":"),
              !host.allSatisfy({ $0.isNumber || $0 == "." }) else { return nil }
        return url
    }
}
struct CatalogPage: Decodable { var data: [Anime]; var meta: CatalogMeta }
struct CatalogMeta: Decodable { var pagination: CatalogPagination }
struct CatalogPagination: Decodable { var totalPages: Int }
struct PlaybackProgress: Codable {
    var seconds: Double
    var duration: Double
    var completed: Bool
    var updatedAt: Date
}
struct Subscription: Codable, Identifiable { var id: Int { anime.id }; var anime: Anime }
struct Preferences: Codable {
    var quality: VideoQuality = .p720
    var allowsCellular = true
    var lookAhead = 50
    var autoPlayNext = true
}
struct PlaybackSelection: Identifiable { var id: String { episode.id }; var anime: Anime; var episode: Episode }

enum DownloadPlanner {
    /// Count actual playable episodes, not ordinal arithmetic (specials and gaps are valid).
    static func window(anime: Anime, progress: [String: PlaybackProgress], limit: Int) -> [Episode] {
        let episodes = anime.sortedEpisodes
        let last = episodes.filter { progress[$0.id]?.completed == true }.map(\.ordinal).max()
        return Array(episodes.filter {
            (last == nil || $0.ordinal > last!) && $0.streamURL(quality: .p720) != nil
        }.prefix(max(1, min(limit, 200))))
    }
}
