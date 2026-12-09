import Foundation

struct ResolvedKodikStream {
    let url: URL
    let opening: SkipInterval?
    let ending: SkipInterval?
}

enum KodikError: LocalizedError {
    case tokenUnavailable
    case notFound
    case parseFailed
    case disallowedStreamURL

    var errorDescription: String? {
        switch self {
        case .tokenUnavailable: return "Не удалось получить публичный токен Kodik."
        case .notFound: return "Серия не найдена в базе Kodik."
        case .parseFailed: return "Не удалось разобрать поток Kodik."
        case .disallowedStreamURL: return "Адрес видеопотока Kodik не прошёл проверку безопасности."
        }
    }
}

actor KodikService {
    static let shared = KodikService()

    private let session: URLSession
    private var cachedToken: String?
    private var cachedPostPath: String?
    private var cachedDubsByShikimori: [Int: [DubTrack]] = [:]
    private let maxBytes = 4 * 1024 * 1024

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 40
        config.httpCookieAcceptPolicy = .always
        config.httpShouldSetCookies = true
        config.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
            "Accept-Language": "ru-RU,ru;q=0.9,en-US;q=0.8,en;q=0.7"
        ]
        session = URLSession(configuration: config)
    }

    func fetchDubTracks(shikimoriID: Int, forceRefresh: Bool = false) async -> [DubTrack] {
        (try? await fetchDubTracksThrowing(shikimoriID: shikimoriID, forceRefresh: forceRefresh)) ?? []
    }

    func fetchDubTracksThrowing(shikimoriID: Int, forceRefresh: Bool = false) async throws -> [DubTrack] {
        guard shikimoriID > 0 else { return [] }
        if !forceRefresh, let cached = cachedDubsByShikimori[shikimoriID] {
            return cached
        }
        if forceRefresh {
            cachedToken = nil
            cachedDubsByShikimori.removeValue(forKey: shikimoriID)
        }
        let token = try await publicToken()
        guard let embedURL = try await fetchEmbedURL(shikimoriID: shikimoriID, token: token) else {
            return []
        }
        let html = try await fetchText(url: embedURL)
        let tracks = Self.parseTranslations(from: html, shikimoriID: shikimoriID)
        if !tracks.isEmpty {
            cachedDubsByShikimori[shikimoriID] = tracks
        }
        return tracks
    }

    func resolveStream(for ref: KodikEpisodeRef, preferredQuality: VideoQuality) async throws -> ResolvedKodikStream {
        let pageURLString: String
        if ref.mediaType == "video" {
            pageURLString = "https://kodikplayer.com/video/\(ref.mediaID)/\(ref.mediaHash)/720p?min_age=16&first_url=false"
        } else {
            pageURLString = "https://kodikplayer.com/serial/\(ref.mediaID)/\(ref.mediaHash)/720p?min_age=16&first_url=false&season=1&episode=\(ref.episodeNumber)"
        }
        guard let pageURL = URLPolicy.remote(pageURLString, kind: .api) else {
            throw KodikError.disallowedStreamURL
        }

        let html = try await fetchText(url: pageURL)

        guard let urlParamsJSON = Self.firstMatch(#"urlParams\s*=\s*'([^']+)'"#, in: html),
              let paramsData = urlParamsJSON.data(using: .utf8),
              let urlParams = try? JSONSerialization.jsonObject(with: paramsData) as? [String: Any],
              let videoType = Self.firstMatch(#"\.type\s*=\s*'([^']+)'"#, in: html),
              let videoHash = Self.firstMatch(#"\.hash\s*=\s*'([^']+)'"#, in: html),
              let videoID = Self.firstMatch(#"\.id\s*=\s*'([^']+)'"#, in: html) else {
            throw KodikError.parseFailed
        }

        let postPath: String
        if let cached = cachedPostPath {
            postPath = cached
        } else {
            guard let scriptPath = Self.firstMatch(#"src="(/assets/js/app\.[^"]+)""#, in: html),
                  let scriptURL = URLPolicy.remote("https://kodikplayer.com" + scriptPath, kind: .api) else {
                throw KodikError.parseFailed
            }
            let scriptText = try await fetchText(url: scriptURL)
            guard let resolvedPath = Self.extractPostPath(from: scriptText) else {
                throw KodikError.parseFailed
            }
            cachedPostPath = resolvedPath
            postPath = resolvedPath
        }

        guard let postURL = URLPolicy.remote("https://kodikplayer.com" + postPath, kind: .api) else {
            throw KodikError.disallowedStreamURL
        }

        let formItems: [(String, String)] = [
            ("hash", videoHash),
            ("id", videoID),
            ("type", videoType),
            ("d", String(describing: urlParams["d"] ?? "")),
            ("d_sign", String(describing: urlParams["d_sign"] ?? "")),
            ("pd", String(describing: urlParams["pd"] ?? "")),
            ("pd_sign", String(describing: urlParams["pd_sign"] ?? "")),
            ("ref", ""),
            ("ref_sign", String(describing: urlParams["ref_sign"] ?? "")),
            ("bad_user", "true"),
            ("cdn_is_working", "true")
        ]

        var request = URLRequest(url: postURL)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = formItems
            .map { key, value in
                let k = key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? key
                let v = value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value
                return "\(k)=\(v)"
            }
            .joined(separator: "&")
            .data(using: .utf8)

        let data = try await fetchBoundedData(for: request)
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let links = json["links"] as? [String: [[String: Any]]] else {
            throw KodikError.parseFailed
        }

        let preferredKeys: [String]
        switch preferredQuality {
        case .p480: preferredKeys = ["480", "720", "360"]
        case .p720: preferredKeys = ["720", "480", "360"]
        case .p1080: preferredKeys = ["1080", "720", "480", "360"]
        }

        var selectedRaw: String?
        for key in preferredKeys {
            if let src = links[key]?.first?["src"] as? String, !src.isEmpty {
                selectedRaw = src
                break
            }
        }
        guard let rawSrc = selectedRaw else { throw KodikError.parseFailed }

        let decoded: String
        if rawSrc.contains("mp4:hls:manifest") {
            decoded = rawSrc
        } else if let decrypted = Self.decodeKodikURL(rawSrc) {
            decoded = decrypted
        } else {
            throw KodikError.parseFailed
        }

        let normalized = decoded.hasPrefix("//") ? "https:" + decoded : decoded
        guard let streamURL = URLPolicy.remote(normalized, kind: .stream) else {
            throw KodikError.disallowedStreamURL
        }

        let skips = Self.parseSkipIntervals(from: html)
        return ResolvedKodikStream(
            url: streamURL,
            opening: skips.first,
            ending: skips.count > 1 ? skips[1] : nil
        )
    }

    // MARK: - Network Helpers

    private func publicToken() async throws -> String {
        if let cachedToken { return cachedToken }
        guard let url = URLPolicy.remote("https://kodik-add.com/add-players.min.js?v=2", kind: .api) else {
            throw KodikError.tokenUnavailable
        }
        let js = try await fetchText(url: url)
        guard let token = Self.firstMatch(#"token="([^"]+)""#, in: js), !token.isEmpty else {
            throw KodikError.tokenUnavailable
        }
        cachedToken = token
        return token
    }

    private func fetchEmbedURL(shikimoriID: Int, token: String) async throws -> URL? {
        var components = URLComponents(string: "https://kodik-api.com/get-player")!
        components.queryItems = [
            URLQueryItem(name: "title", value: "Player"),
            URLQueryItem(name: "hasPlayer", value: "false"),
            URLQueryItem(name: "url", value: "https://kodikdb.com/find-player?shikimoriID=\(shikimoriID)"),
            URLQueryItem(name: "token", value: token),
            URLQueryItem(name: "shikimoriID", value: String(shikimoriID))
        ]
        guard let url = components.url,
              let allowed = URLPolicy.remote(url.absoluteString, kind: .api) else {
            throw KodikError.disallowedStreamURL
        }
        let data = try await fetchBoundedData(for: URLRequest(url: allowed))
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (json["found"] as? Bool) == true,
              let rawLink = json["link"] as? String else {
            return nil
        }
        let full = rawLink.hasPrefix("//") ? "https:" + rawLink : rawLink
        return URLPolicy.remote(full, kind: .api)
    }

    private func fetchText(url: URL) async throws -> String {
        let data = try await fetchBoundedData(for: URLRequest(url: url))
        return String(decoding: data, as: UTF8.self)
    }

    private func fetchBoundedData(for request: URLRequest) async throws -> Data {
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else {
            throw KodikError.notFound
        }
        guard response.expectedContentLength <= Int64(maxBytes) else {
            throw ServiceError.tooLarge
        }
        var data = Data()
        for try await byte in bytes {
            if data.count % 8192 == 0 { try Task.checkCancellation() }
            guard data.count < maxBytes else { throw ServiceError.tooLarge }
            data.append(byte)
        }
        return data
    }

    // MARK: - Pure Testable Parsers

    nonisolated static func parseTranslations(from html: String, shikimoriID: Int) -> [DubTrack] {
        let isSerial = html.contains("serial-translations-box")
        let boxPattern = isSerial
            ? #"class="serial-translations-box"[\s\S]*?</select>"#
            : #"class="movie-translations-box"[\s\S]*?</select>"#

        guard let boxRange = html.range(of: boxPattern, options: .regularExpression) else {
            return []
        }
        let boxHTML = String(html[boxRange])

        let optionRegex = try? NSRegularExpression(pattern: #"<option([^>]*)>([\s\S]*?)</option>"#, options: [])
        let matches = optionRegex?.matches(in: boxHTML, range: NSRange(boxHTML.startIndex..., in: boxHTML)) ?? []

        var tracks: [DubTrack] = []
        var seenIDs = Set<String>()

        for match in matches {
            guard match.numberOfRanges >= 3,
                  let attrRange = Range(match.range(at: 1), in: boxHTML),
                  let textRange = Range(match.range(at: 2), in: boxHTML) else { continue }
            let attrs = String(boxHTML[attrRange])
            let rawText = String(boxHTML[textRange]).trimmingCharacters(in: .whitespacesAndNewlines)

            guard let translationID = firstMatch(#"data-id="([^"]+)""#, in: attrs)
                    ?? firstMatch(#"value="([^"]+)""#, in: attrs),
                  let mediaID = firstMatch(#"data-media-id="([^"]+)""#, in: attrs),
                  let mediaHash = firstMatch(#"data-media-hash="([^"]+)""#, in: attrs),
                  seenIDs.insert(translationID).inserted else {
                continue
            }

            let mediaType = firstMatch(#"data-media-type="([^"]+)""#, in: attrs) ?? (isSerial ? "serial" : "video")
            let cleanTitle = (firstMatch(#"data-title="([^"]+)""#, in: attrs) ?? rawText)
                .replacingOccurrences(of: "&amp;", with: "&")
                .replacingOccurrences(of: "&quot;", with: "\"")
            let countAttr = firstMatch(#"data-episode-count="([^"]+)""#, in: attrs) ?? ""

            let range = parseEpisodeRange(countAttr: countAttr, labelText: rawText, isSerial: mediaType == "serial")
            let episodes: [Episode] = range.map { epNum in
                Episode(
                    id: "kodik-\(shikimoriID)-\(translationID)-\(epNum)",
                    name: nil,
                    ordinal: Double(epNum),
                    hls480: nil,
                    hls720: nil,
                    hls1080: nil,
                    opening: nil,
                    ending: nil,
                    duration: nil,
                    kodik: KodikEpisodeRef(
                        mediaID: mediaID,
                        mediaHash: mediaHash,
                        mediaType: mediaType,
                        episodeNumber: epNum,
                        translationID: translationID
                    )
                )
            }

            guard !episodes.isEmpty else { continue }
            tracks.append(
                DubTrack(
                    id: "kodik-\(translationID)",
                    title: cleanTitle,
                    source: "Kodik",
                    episodes: episodes
                )
            )
        }

        // Prioritize Shachiburi and larger episode catalogs at the top.
        return tracks.sorted { lhs, rhs in
            let lShachi = lhs.title.localizedCaseInsensitiveContains("shachiburi")
            let rShachi = rhs.title.localizedCaseInsensitiveContains("shachiburi")
            if lShachi != rShachi { return lShachi }
            return lhs.episodes.count > rhs.episodes.count
        }
    }

    nonisolated static func parseEpisodeRange(countAttr: String, labelText: String, isSerial: Bool) -> ClosedRange<Int> {
        guard isSerial else { return 1...1 }
        let candidate = !countAttr.isEmpty ? countAttr : (firstMatch(#"\(([^)]+)\s*эп\.\)"#, in: labelText) ?? "")
        let cleaned = candidate
            .replacingOccurrences(of: "~", with: "-")
            .replacingOccurrences(of: " ", with: "")
        let parts = cleaned.split(separator: "-")
        if parts.count == 2,
           let start = Int(parts[0]),
           let end = Int(parts[1]),
           start >= 1, end >= start, end <= 10_000 {
            return start...end
        }
        if let single = Int(cleaned), single >= 1, single <= 10_000 {
            return 1...single
        }
        return 1...1
    }

    nonisolated static func decodeKodikURL(_ encoded: String) -> String? {
        for shift in 0..<26 {
            var rotated = ""
            rotated.reserveCapacity(encoded.count)
            for scalar in encoded.unicodeScalars {
                let v = scalar.value
                if v >= 65 && v <= 90 {
                    let shifted = ((Int(v) - 65 + shift) % 26) + 65
                    rotated.unicodeScalars.append(UnicodeScalar(shifted)!)
                } else if v >= 97 && v <= 122 {
                    let shifted = ((Int(v) - 97 + shift) % 26) + 97
                    rotated.unicodeScalars.append(UnicodeScalar(shifted)!)
                } else {
                    rotated.unicodeScalars.append(scalar)
                }
            }
            let padding = (4 - (rotated.count % 4)) % 4
            let padded = rotated + String(repeating: "=", count: padding)
            if let data = Data(base64Encoded: padded),
               let decoded = String(data: data, encoding: .utf8),
               decoded.contains("mp4:hls:manifest") {
                return decoded
            }
        }
        return nil
    }

    nonisolated static func extractPostPath(from scriptText: String) -> String? {
        guard let ajaxRange = scriptText.range(of: "$.ajax") else { return nil }
        let tail = String(scriptText[ajaxRange.lowerBound...].prefix(180))
        guard let b64 = firstMatch(#"atob\("([^"]+)"\)"#, in: tail),
              let data = Data(base64Encoded: b64),
              let decoded = String(data: data, encoding: .utf8),
              decoded.hasPrefix("/") else {
            return nil
        }
        return decoded
    }

    nonisolated static func parseSkipIntervals(from html: String) -> [SkipInterval] {
        guard let raw = firstMatch(#"parseSkipButton\(["']([^"']+)["']\)"#, in: html) else {
            return []
        }
        return raw.split(separator: ",").compactMap { segment in
            let bounds = segment.split(separator: "-")
            guard bounds.count == 2,
                  let start = parseMinuteSecond(String(bounds[0])),
                  let stop = parseMinuteSecond(String(bounds[1])),
                  stop > start else {
                return nil
            }
            return SkipInterval(start: start, stop: stop)
        }
    }

    private nonisolated static func parseMinuteSecond(_ value: String) -> Double? {
        let parts = value.trimmingCharacters(in: .whitespaces).split(separator: ":")
        guard parts.count == 2, let m = Double(parts[0]), let s = Double(parts[1]) else { return nil }
        return m * 60 + s
    }

    private nonisolated static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges >= 2,
              let range = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[range])
    }
}
