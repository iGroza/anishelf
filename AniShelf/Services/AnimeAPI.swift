import Foundation

enum ServiceError: LocalizedError {
    case invalidResponse
    case tooLarge
    case disallowedURL
    case status(Int)

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "Источник вернул некорректный ответ."
        case .tooLarge:
            return "Ответ источника слишком большой."
        case .disallowedURL:
            return "Запрос к неразрешённому адресу заблокирован."
        case .status(let code):
            return "Источник недоступен (HTTP \(code)). Попробуйте позже."
        }
    }
}

actor AnimeAPI {
    static let shared = AnimeAPI()
    private let session: URLSession
    private let maxPayloadBytes = 12 * 1024 * 1024

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 60
        config.httpAdditionalHeaders = ["User-Agent": "AniShelf/1.0 (personal Apple client)"]
        session = URLSession(configuration: config)
    }

    func catalog(search: String, page: Int, ongoingOnly: Bool = false) async throws -> CatalogPage {
        var query = [
            URLQueryItem(name: "page", value: String(max(1, min(page, 10_000)))),
            URLQueryItem(name: "limit", value: "24"),
            URLQueryItem(name: "f[sorting]", value: "FRESH_AT_DESC")
        ]
        if ongoingOnly {
            query.append(URLQueryItem(name: "f[publish_statuses]", value: "IS_ONGOING"))
        }
        let trimmed = search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            query.append(URLQueryItem(name: "f[search]", value: String(trimmed.prefix(200))))
        }
        return try await request(path: "anime/catalog/releases", query: query)
    }

    func schedule() async throws -> [ScheduleEntry] {
        try await request(path: "anime/schedule/week", query: [])
    }

    func detail(id: Int) async throws -> Anime {
        guard id > 0 else { throw ServiceError.invalidResponse }
        return try await request(path: "anime/releases/\(id)", query: [])
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(type, from: data)
    }

    private func request<T: Decodable>(path: String, query: [URLQueryItem]) async throws -> T {
        var components = URLComponents(string: "https://aniliberty.top/api/v1/\(path)")!
        components.queryItems = query.isEmpty ? nil : query
        guard let rawURL = components.url,
              let url = URLPolicy.remote(rawURL.absoluteString, kind: .api) else {
            throw ServiceError.disallowedURL
        }
        let (bytes, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse else { throw ServiceError.invalidResponse }
        guard (200...299).contains(http.statusCode) else { throw ServiceError.status(http.statusCode) }
        guard response.expectedContentLength <= Int64(maxPayloadBytes) else { throw ServiceError.tooLarge }
        var data = Data()
        for try await byte in bytes {
            if data.count % 8192 == 0 { try Task.checkCancellation() }
            guard data.count < maxPayloadBytes else { throw ServiceError.tooLarge }
            data.append(byte)
        }
        return try Self.decode(T.self, from: data)
    }
}
