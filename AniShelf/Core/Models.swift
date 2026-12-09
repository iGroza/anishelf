import Foundation

struct AnimeName: Codable, Hashable {
    var main: String
    var english: String?
}

struct Poster: Codable, Hashable {
    var src: String?
    var preview: String?
    var thumbnail: String?
}

struct PublishDay: Codable, Hashable {
    var value: Int?
    var description: String?
}

struct AnimeGenre: Codable, Hashable, Identifiable {
    var id: Int
    var name: String
}

struct ShikimoriInfo: Codable, Hashable {
    var id: Int?
}

struct MalInfo: Codable, Hashable {
    var id: Int?
}

struct CustomSkipOverride: Codable, Equatable {
    var opening: SkipInterval?
    var ending: SkipInterval?
}

enum SkipTimingsSource: Equatable {
    case manualEpisode
    case manualDub
    case aniSkip
    case source
    case borrowedDub(String)
    case none

    var displayTitle: String {
        switch self {
        case .manualEpisode: return "Вручную (серия)"
        case .manualDub: return "Вручную (озвучка)"
        case .aniSkip: return "AniSkip"
        case .source: return "Источник"
        case .borrowedDub(let name): return "Из \(name) (по длительности)"
        case .none: return "Не определено"
        }
    }
}

struct SiblingSkipCandidate: Equatable {
    var dubTitle: String
    var duration: Double?
    var opening: SkipInterval?
    var ending: SkipInterval?
}

struct ResolvedSkipTimings: Equatable {
    var opening: SkipInterval?
    var ending: SkipInterval?
    var openingSource: SkipTimingsSource
    var endingSource: SkipTimingsSource
}

enum SkipTimingsResolver {
    static func resolve(
        episodeOverride: CustomSkipOverride?,
        dubOverride: CustomSkipOverride?,
        aniSkip: AniSkipResult?,
        sourceOpening: SkipInterval?,
        sourceEnding: SkipInterval?,
        currentDuration: Double = 0,
        siblingCandidates: [SiblingSkipCandidate] = []
    ) -> ResolvedSkipTimings {
        let hasKnownDuration = currentDuration.isFinite && currentDuration > 0

        let opening: SkipInterval?
        let openingSource: SkipTimingsSource
        if let manual = episodeOverride?.opening?.validRange {
            opening = SkipInterval(start: manual.start, stop: manual.stop)
            openingSource = .manualEpisode
        } else if let asOp = aniSkip?.opening?.validRange {
            opening = SkipInterval(start: asOp.start, stop: asOp.stop)
            openingSource = .aniSkip
        } else if let src = sourceOpening?.validRange {
            opening = SkipInterval(start: src.start, stop: src.stop)
            openingSource = .source
        } else if let borrowed = bestSiblingOpening(from: siblingCandidates, currentDuration: hasKnownDuration ? currentDuration : nil) {
            opening = borrowed.interval
            openingSource = .borrowedDub(borrowed.dubTitle)
        } else if let manualDub = dubOverride?.opening?.validRange {
            opening = SkipInterval(start: manualDub.start, stop: manualDub.stop)
            openingSource = .manualDub
        } else {
            opening = nil
            openingSource = .none
        }

        let ending: SkipInterval?
        let endingSource: SkipTimingsSource
        if let manual = episodeOverride?.ending?.validRange {
            ending = SkipInterval(start: manual.start, stop: manual.stop)
            endingSource = .manualEpisode
        } else if let asEd = aniSkip?.ending?.validRange {
            ending = SkipInterval(start: asEd.start, stop: asEd.stop)
            endingSource = .aniSkip
        } else if let src = sourceEnding, let start = src.start, start.isFinite, start >= 0 {
            ending = src
            endingSource = .source
        } else if let borrowed = bestSiblingEnding(from: siblingCandidates, currentDuration: hasKnownDuration ? currentDuration : nil) {
            ending = borrowed.interval
            endingSource = .borrowedDub(borrowed.dubTitle)
        } else if let manualDub = dubOverride?.ending?.validRange {
            ending = SkipInterval(start: manualDub.start, stop: manualDub.stop)
            endingSource = .manualDub
        } else {
            ending = nil
            endingSource = .none
        }

        return ResolvedSkipTimings(
            opening: opening,
            ending: ending,
            openingSource: openingSource,
            endingSource: endingSource
        )
    }

    private static func bestSiblingOpening(
        from candidates: [SiblingSkipCandidate],
        currentDuration: Double?
    ) -> (interval: SkipInterval, dubTitle: String)? {
        let valid: [(interval: SkipInterval, dubTitle: String, duration: Double?)] = candidates.compactMap { candidate in
            guard let range = candidate.opening?.validRange else { return nil }
            if let currentDuration {
                guard range.start < currentDuration else { return nil }
                let clampedStop = min(range.stop, currentDuration)
                guard clampedStop > range.start else { return nil }
                return (SkipInterval(start: range.start, stop: clampedStop), candidate.dubTitle, candidate.duration)
            }
            return (SkipInterval(start: range.start, stop: range.stop), candidate.dubTitle, candidate.duration)
        }
        guard let best = pickClosestDuration(valid, currentDuration: currentDuration) else { return nil }
        return (best.interval, best.dubTitle)
    }

    private static func bestSiblingEnding(
        from candidates: [SiblingSkipCandidate],
        currentDuration: Double?
    ) -> (interval: SkipInterval, dubTitle: String)? {
        let valid: [(interval: SkipInterval, dubTitle: String, duration: Double?)] = candidates.compactMap { candidate in
            guard let ed = candidate.ending, let start = ed.start, start.isFinite, start >= 0 else { return nil }
            if let currentDuration, start >= currentDuration { return nil }
            let clampedStop: Double?
            if let stop = ed.stop, stop.isFinite, stop > start {
                clampedStop = currentDuration.map { min(stop, $0) } ?? stop
            } else {
                clampedStop = nil
            }
            return (SkipInterval(start: start, stop: clampedStop), candidate.dubTitle, candidate.duration)
        }
        guard let best = pickClosestDuration(valid, currentDuration: currentDuration) else { return nil }
        return (best.interval, best.dubTitle)
    }

    private static func pickClosestDuration(
        _ items: [(interval: SkipInterval, dubTitle: String, duration: Double?)],
        currentDuration: Double?
    ) -> (interval: SkipInterval, dubTitle: String, duration: Double?)? {
        guard !items.isEmpty else { return nil }
        guard let currentDuration, currentDuration > 0 else {
            return items.first(where: { ($0.duration ?? 0) > 0 }) ?? items.first
        }
        return items.min { lhs, rhs in
            let lDiff = (lhs.duration.flatMap { $0 > 0 ? abs($0 - currentDuration) : nil }) ?? Double.greatestFiniteMagnitude
            let rDiff = (rhs.duration.flatMap { $0 > 0 ? abs($0 - currentDuration) : nil }) ?? Double.greatestFiniteMagnitude
            return lDiff < rDiff
        }
    }
}

enum WatchTimestampFormatter {
    static func label(for progress: PlaybackProgress, now: Date = Date(), calendar: Calendar = .current) -> String {
        if progress.completed {
            let date = progress.completedAt ?? progress.updatedAt
            return "Просмотрено · \(shortDateTime(date, now: now, calendar: calendar))"
        }
        return "Смотрели · \(shortDateTime(progress.updatedAt, now: now, calendar: calendar))"
    }

    static func shortDateTime(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let timeFormatter = DateFormatter()
        timeFormatter.locale = Locale(identifier: "ru_RU")
        timeFormatter.calendar = calendar
        timeFormatter.timeZone = calendar.timeZone
        timeFormatter.dateFormat = "HH:mm"
        let timePart = timeFormatter.string(from: date)

        if calendar.isDate(date, inSameDayAs: now) {
            return "сегодня, \(timePart)"
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "вчера, \(timePart)"
        }
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "ru_RU")
        dateFormatter.calendar = calendar
        dateFormatter.timeZone = calendar.timeZone
        dateFormatter.dateFormat = "d MMM"
        let dayPart = dateFormatter.string(from: date).replacingOccurrences(of: ".", with: "")
        return "\(dayPart), \(timePart)"
    }
}

struct KodikEpisodeRef: Codable, Hashable {
    var mediaID: String
    var mediaHash: String
    var mediaType: String
    var episodeNumber: Int
    var translationID: String
}

struct DubTrack: Codable, Identifiable, Hashable {
    let id: String
    var title: String
    var source: String
    var episodes: [Episode]

    var sortedEpisodes: [Episode] {
        var ids = Set<String>()
        return episodes
            .filter { $0.ordinal.isFinite && $0.ordinal >= 0 && $0.ordinal < 100_000 && ids.insert($0.id).inserted }
            .sorted { $0.ordinal == $1.ordinal ? $0.id < $1.id : $0.ordinal < $1.ordinal }
    }
}

struct Anime: Codable, Identifiable, Hashable {
    let id: Int
    var name: AnimeName
    var poster: Poster?
    var description: String?
    var year: Int?
    var episodes: [Episode]?
    var dubs: [DubTrack]?
    var episodesTotal: Int?
    var isOngoing: Bool?
    var publishDay: PublishDay?
    var genres: [AnimeGenre]?
    var shikimori: ShikimoriInfo?
    var mal: MalInfo?

    var effectiveMalID: Int? {
        mal?.id ?? shikimori?.id
    }

    var title: String { name.main }

    var posterURL: URL? {
        guard let path = poster?.preview ?? poster?.src ?? poster?.thumbnail else { return nil }
        let absolute = path.hasPrefix("/") ? "https://aniliberty.top" + path : path
        return URLPolicy.remote(absolute, kind: .poster)
    }

    var sortedEpisodes: [Episode] {
        var ids = Set<String>()
        return (episodes ?? [])
            .filter { $0.ordinal.isFinite && $0.ordinal >= 0 && $0.ordinal < 100_000 && ids.insert($0.id).inserted }
            .sorted { $0.ordinal == $1.ordinal ? $0.id < $1.id : $0.ordinal < $1.ordinal }
    }

    var availableDubs: [DubTrack] {
        if let dubs, !dubs.isEmpty {
            return dubs
        }
        return [
            DubTrack(
                id: "aniliberty-default",
                title: "AniLibria",
                source: "AniLiberty",
                episodes: sortedEpisodes
            )
        ]
    }

    func resolvedDub(preferredID: String?) -> DubTrack {
        let tracks = availableDubs
        if let preferredID, let matched = tracks.first(where: { $0.id == preferredID }) {
            return matched
        }
        return tracks[0]
    }

    /// Merges freshly fetched AniLiberty metadata (`dubs == nil`) with previously cached
    /// non-AniLiberty dub tracks (e.g. Kodik), refreshing the AniLibria track's episodes
    /// while preserving any previously enriched episode names and durations.
    func mergingDubs(from existing: Anime?) -> Anime {
        var copy = self
        if copy.episodesTotal == nil {
            copy.episodesTotal = existing?.episodesTotal
        }
        if (copy.description?.isEmpty ?? true), let existingDesc = existing?.description, !existingDesc.isEmpty {
            copy.description = existingDesc
        }
        if copy.year == nil {
            copy.year = existing?.year
        }

        // Preserve enriched name/duration on base AniLiberty episodes if incoming fields are nil/empty.
        if let existingBaseEps = existing?.episodes, let incomingEps = copy.episodes {
            let existingByOrd: [Int: Episode] = Dictionary(
                existingBaseEps.compactMap { ep -> (Int, Episode)? in
                    guard ep.ordinal.isFinite && ep.ordinal >= 0 else { return nil }
                    return (Int(ep.ordinal.rounded()), ep)
                },
                uniquingKeysWith: { first, _ in first }
            )
            copy.episodes = incomingEps.map { ep in
                var mergedEp = ep
                if let prev = existingByOrd[Int(ep.ordinal.rounded())] {
                    if mergedEp.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
                        mergedEp.name = prev.name
                    }
                    if mergedEp.safeDuration == nil {
                        mergedEp.duration = prev.duration
                    }
                }
                return mergedEp
            }
        }

        if let incomingDubs = dubs, !incomingDubs.isEmpty {
            return MetadataMerger.enrich(anime: copy, external: nil)
        }
        guard let existingDubs = existing?.dubs, !existingDubs.isEmpty else {
            return MetadataMerger.enrich(anime: copy, external: nil)
        }
        let externalDubs = existingDubs.filter { $0.id != "aniliberty-default" }
        guard !externalDubs.isEmpty else {
            return MetadataMerger.enrich(anime: copy, external: nil)
        }
        let refreshedBase = DubTrack(
            id: "aniliberty-default",
            title: "AniLibria",
            source: "AniLiberty",
            episodes: copy.sortedEpisodes
        )
        copy.dubs = [refreshedBase] + externalDubs
        return MetadataMerger.enrich(anime: copy, external: nil)
    }
}

enum MetadataMerger {
    /// Enriches missing episode titles & durations across all dubs of an anime
    /// with strict priority: current episode > sibling dubs > external (AniZip).
    static func enrich(anime: Anime, external: ExternalAnimeMeta?) -> Anime {
        var copy = anime

        if copy.episodesTotal == nil, let count = external?.episodeCount {
            copy.episodesTotal = count
        }

        // Collect best available sibling metadata keyed by rounded integer ordinal.
        var siblingName: [Int: String] = [:]
        var siblingDuration: [Int: Int] = [:]

        func absorb(_ episodes: [Episode]) {
            for ep in episodes {
                guard ep.ordinal.isFinite && ep.ordinal >= 0 && ep.ordinal < 100_000 else { continue }
                let key = Int(ep.ordinal.rounded())
                if siblingName[key] == nil,
                   let name = ep.name?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !name.isEmpty {
                    siblingName[key] = name
                }
                if siblingDuration[key] == nil, let dur = ep.safeDuration {
                    siblingDuration[key] = dur
                }
            }
        }

        // Prefer AniLiberty's base episodes first when building sibling lookup.
        absorb(copy.sortedEpisodes)
        for dub in copy.dubs ?? [] {
            absorb(dub.episodes)
        }

        func enrichEpisode(_ ep: Episode) -> Episode {
            guard ep.ordinal.isFinite && ep.ordinal >= 0 && ep.ordinal < 100_000 else { return ep }
            let key = Int(ep.ordinal.rounded())
            var out = ep

            let hasOwnName = !(out.name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            if !hasOwnName {
                if let sib = siblingName[key] {
                    out.name = sib
                } else if let ext = external?.episodes[key]?.title {
                    out.name = ext
                }
            }

            if out.safeDuration == nil {
                if let sibDur = siblingDuration[key] {
                    out.duration = sibDur
                } else if let extDur = external?.episodes[key]?.durationSeconds {
                    out.duration = extDur
                }
            }

            return out
        }

        if let base = copy.episodes {
            copy.episodes = base.map(enrichEpisode)
        }
        if let dubs = copy.dubs {
            copy.dubs = dubs.map { dub in
                var updated = dub
                updated.episodes = dub.episodes.map(enrichEpisode)
                return updated
            }
        }

        return copy
    }
}

struct ScheduleEntry: Decodable, Identifiable, Hashable {
    var id: Int { release.id }
    var release: Anime
    var nextReleaseEpisodeNumber: Int?
}

struct SkipInterval: Codable, Hashable {
    var start: Double?
    var stop: Double?

    var validRange: (start: Double, stop: Double)? {
        guard let start, let stop,
              start.isFinite, stop.isFinite,
              start >= 0, stop > start, stop <= 86_400 else { return nil }
        return (start, stop)
    }
}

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
    var kodik: KodikEpisodeRef?

    var isStreamable: Bool {
        kodik != nil || streamURL(quality: .p720) != nil
    }

    var safeDuration: Int? {
        guard let duration, duration > 0, duration <= 86_400 else { return nil }
        return duration
    }

    static func formatOrdinal(_ ordinal: Double) -> String {
        if ordinal.isFinite && ordinal >= 0 && ordinal < 100_000 {
            return ordinal.formatted(.number.precision(.fractionLength(0...1)))
        }
        return "?"
    }

    var title: String {
        let number = Self.formatOrdinal(ordinal)
        let prefix = L10n.t("Серия", "Episode")
        if let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "\(prefix) \(number) · \(name)"
        }
        return "\(prefix) \(number)"
    }

    var availableQualities: [VideoQuality] {
        VideoQuality.allCases.filter { exactStreamURL(quality: $0) != nil }
    }

    func exactStreamURL(quality: VideoQuality) -> URL? {
        switch quality {
        case .p480: return URLPolicy.remote(hls480, kind: .stream)
        case .p720: return URLPolicy.remote(hls720, kind: .stream)
        case .p1080: return URLPolicy.remote(hls1080, kind: .stream)
        }
    }

    func streamURL(quality: VideoQuality) -> URL? {
        let choices: [String?]
        switch quality {
        case .p480: choices = [hls480, hls720, hls1080]
        case .p720: choices = [hls720, hls1080, hls480]
        case .p1080: choices = [hls1080, hls720, hls480]
        }
        return choices.compactMap { URLPolicy.remote($0, kind: .stream) }.first
    }
}

enum VideoQuality: String, Codable, CaseIterable, Identifiable {
    case p480, p720, p1080
    var id: String { rawValue }
    var title: String { String(rawValue.dropFirst()) + "p" }
}

enum URLPolicy {
    enum ResourceKind {
        case api
        case poster
        case stream
    }

    private static let apiExactHosts: Set<String> = [
        "aniliberty.top",
        "api.aniliberty.top",
        "api.aniskip.com",
        "api.ani.zip",
        "graphql.anilist.co",
        "kodik-add.com",
        "kodik-api.com",
        "kodikplayer.com",
        "kodik.info"
    ]

    private static let posterExactHosts: Set<String> = [
        "aniliberty.top",
        "anilibria.top",
        "anilibria.tv",
        "anilibria.wtf",
        "static-libria.weekstorm.one"
    ]

    private static let posterAllowedSuffixes: [String] = [
        ".aniliberty.top",
        ".anilibria.top",
        ".anilibria.tv",
        ".anilibria.wtf",
        ".libria.fun"
    ]

    private static let streamExactHosts: Set<String> = [
        "aniliberty.top",
        "anilibria.top",
        "anilibria.tv",
        "anilibria.wtf",
        "libria.fun",
        "kodik-storage.com",
        "solodcdn.com",
        "kodik-cdn.com",
        "kodikplayer.com"
    ]

    private static let streamAllowedSuffixes: [String] = [
        ".libria.fun",
        ".aniliberty.top",
        ".anilibria.top",
        ".anilibria.tv",
        ".anilibria.wtf",
        ".kodik-storage.com",
        ".solodcdn.com",
        ".kodik-cdn.com",
        ".kodikplayer.com"
    ]

    static func remote(_ string: String?, kind: ResourceKind = .stream) -> URL? {
        guard let raw = string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              raw.count <= 4096,
              let url = URL(string: raw),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              !host.isEmpty,
              url.user == nil,
              url.password == nil,
              url.port == nil || url.port == 443,
              host.contains("."),
              !host.hasSuffix("."),
              !host.hasPrefix("."),
              !host.contains(".."),
              !host.hasSuffix(".local"),
              !host.hasSuffix(".localhost"),
              !host.contains(":"),
              !host.allSatisfy({ $0.isNumber || $0 == "." }) else {
            return nil
        }

        guard isHostAllowed(host, kind: kind) else { return nil }
        return url
    }

    static func isHostAllowed(_ host: String, kind: ResourceKind) -> Bool {
        let normalized = host.lowercased()
        switch kind {
        case .api:
            return apiExactHosts.contains(normalized)
        case .poster:
            return posterExactHosts.contains(normalized)
                || posterAllowedSuffixes.contains(where: { normalized.hasSuffix($0) })
        case .stream:
            return streamExactHosts.contains(normalized)
                || streamAllowedSuffixes.contains(where: { normalized.hasSuffix($0) })
        }
    }
}

struct CatalogPage: Decodable {
    var data: [Anime]
    var meta: CatalogMeta
}

struct CatalogMeta: Decodable {
    var pagination: CatalogPagination
}

struct CatalogPagination: Decodable {
    var totalPages: Int
}

struct PlaybackProgress: Codable, Equatable {
    var seconds: Double
    var duration: Double
    var completed: Bool
    var completedAt: Date?
    var updatedAt: Date

    init(seconds: Double, duration: Double, completed: Bool, completedAt: Date? = nil, updatedAt: Date = Date()) {
        self.seconds = seconds.isFinite ? max(0, seconds) : 0
        self.duration = duration.isFinite ? max(0, duration) : 0
        self.completed = completed
        self.completedAt = completed ? (completedAt ?? updatedAt) : nil
        self.updatedAt = updatedAt
    }

    var sanitized: PlaybackProgress {
        let safeDuration = duration.isFinite && duration > 0 ? min(duration, 86_400) : 0
        let safeSeconds = seconds.isFinite && seconds >= 0 ? (safeDuration > 0 ? min(seconds, safeDuration) : min(seconds, 86_400)) : 0
        return PlaybackProgress(
            seconds: safeSeconds,
            duration: safeDuration,
            completed: completed,
            completedAt: completed ? (completedAt ?? updatedAt) : nil,
            updatedAt: updatedAt
        )
    }
}

struct Subscription: Codable, Identifiable {
    var id: Int { anime.id }
    var anime: Anime
}

struct Preferences: Codable, Equatable {
    var quality: VideoQuality = .p720
    var allowsCellular: Bool = true
    var lookAhead: Int = 50
    var autoPlayNext: Bool = true
    var autoSkipIntro: Bool = true
    var autoSkipOutro: Bool = true
    var autoCleanupWatched: Bool = false
    var notifyNewEpisodes: Bool = true
    var notifyAiringSchedule: Bool = true
    var language: AppLanguage = .system
    var accentTheme: AppAccentTheme = .teal

    init(
        quality: VideoQuality = .p720,
        allowsCellular: Bool = true,
        lookAhead: Int = 50,
        autoPlayNext: Bool = true,
        autoSkipIntro: Bool = true,
        autoSkipOutro: Bool = true,
        autoCleanupWatched: Bool = false,
        notifyNewEpisodes: Bool = true,
        notifyAiringSchedule: Bool = true,
        language: AppLanguage = .system,
        accentTheme: AppAccentTheme = .teal
    ) {
        self.quality = quality
        self.allowsCellular = allowsCellular
        self.lookAhead = min(max(lookAhead, 1), 200)
        self.autoPlayNext = autoPlayNext
        self.autoSkipIntro = autoSkipIntro
        self.autoSkipOutro = autoSkipOutro
        self.autoCleanupWatched = autoCleanupWatched
        self.notifyNewEpisodes = notifyNewEpisodes
        self.notifyAiringSchedule = notifyAiringSchedule
        self.language = language
        self.accentTheme = accentTheme
    }

    enum CodingKeys: String, CodingKey {
        case quality, allowsCellular, lookAhead, autoPlayNext, autoSkipIntro, autoSkipOutro, autoCleanupWatched
        case notifyNewEpisodes, notifyAiringSchedule
        case language, accentTheme
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        quality = (try? c.decode(VideoQuality.self, forKey: .quality)) ?? .p720
        allowsCellular = (try? c.decode(Bool.self, forKey: .allowsCellular)) ?? true
        let rawLookAhead = (try? c.decode(Int.self, forKey: .lookAhead)) ?? 50
        lookAhead = min(max(rawLookAhead, 1), 200)
        autoPlayNext = (try? c.decode(Bool.self, forKey: .autoPlayNext)) ?? true
        autoSkipIntro = (try? c.decode(Bool.self, forKey: .autoSkipIntro)) ?? true
        autoSkipOutro = (try? c.decode(Bool.self, forKey: .autoSkipOutro)) ?? true
        autoCleanupWatched = (try? c.decode(Bool.self, forKey: .autoCleanupWatched)) ?? false
        notifyNewEpisodes = (try? c.decodeIfPresent(Bool.self, forKey: .notifyNewEpisodes)) ?? true
        notifyAiringSchedule = (try? c.decodeIfPresent(Bool.self, forKey: .notifyAiringSchedule)) ?? true
        language = (try? c.decodeIfPresent(AppLanguage.self, forKey: .language)) ?? .system
        accentTheme = (try? c.decodeIfPresent(AppAccentTheme.self, forKey: .accentTheme)) ?? .teal
    }
}

struct PlaybackSelection: Identifiable {
    var id: String { episode.id }
    var anime: Anime
    var episode: Episode
}

enum DownloadPlanner {
    /// Count actual playable episodes, not ordinal arithmetic (specials and gaps are valid).
    static func window(
        anime: Anime,
        progress: [String: PlaybackProgress],
        limit: Int,
        preferredDubID: String? = nil
    ) -> [Episode] {
        let episodes = preferredDubID != nil
            ? anime.resolvedDub(preferredID: preferredDubID).sortedEpisodes
            : anime.sortedEpisodes
        let lastCompletedOrdinal = episodes
            .filter { progress[$0.id]?.completed == true }
            .map(\.ordinal)
            .max()
        let clampedLimit = max(1, min(limit, 200))
        return Array(
            episodes.filter { episode in
                let isAfterLast = lastCompletedOrdinal == nil || episode.ordinal > lastCompletedOrdinal!
                return isAfterLast && episode.isStreamable
            }
            .prefix(clampedLimit)
        )
    }
}

enum CleanupPlanner {
    static let defaultRetentionInterval: TimeInterval = 24 * 60 * 60

    static func expiredEpisodeIDs(
        records: [DownloadRecord],
        progress: [String: PlaybackProgress],
        now: Date = Date(),
        retentionInterval: TimeInterval = defaultRetentionInterval,
        enabled: Bool
    ) -> Set<String> {
        guard enabled, retentionInterval >= 0 else { return [] }
        let cutoff = now.addingTimeInterval(-retentionInterval)
        var expired = Set<String>()
        for record in records where record.status == .completed {
            guard let entry = progress[record.id], entry.completed else { continue }
            let watchedAt = entry.completedAt ?? entry.updatedAt
            if watchedAt <= cutoff {
                expired.insert(record.id)
            }
        }
        return expired
    }
}

enum ProgressSyncMerger {
    static func merge(
        local: [String: PlaybackProgress],
        remote: [String: PlaybackProgress]
    ) -> [String: PlaybackProgress] {
        var merged: [String: PlaybackProgress] = [:]
        let allKeys = Set(local.keys).union(remote.keys)
        for key in allKeys {
            let l = local[key]?.sanitized
            let r = remote[key]?.sanitized
            switch (l, r) {
            case let (lhs?, nil):
                merged[key] = lhs
            case let (nil, rhs?):
                merged[key] = rhs
            case let (lhs?, rhs?):
                merged[key] = pickNewer(lhs, rhs)
            case (nil, nil):
                break
            }
        }
        return merged
    }

    private static func pickNewer(_ lhs: PlaybackProgress, _ rhs: PlaybackProgress) -> PlaybackProgress {
        if lhs.updatedAt > rhs.updatedAt { return lhs }
        if rhs.updatedAt > lhs.updatedAt { return rhs }
        if lhs.completed != rhs.completed { return lhs.completed ? lhs : rhs }
        return lhs.seconds >= rhs.seconds ? lhs : rhs
    }
}
