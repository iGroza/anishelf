import Foundation

enum ServiceError: LocalizedError {
    case invalidResponse, tooLarge, status(Int)
    var errorDescription: String? {
        switch self {
        case .invalidResponse: return "Источник вернул некорректный ответ."
        case .tooLarge: return "Ответ источника слишком большой."
        case .status(let code): return "Источник недоступен (HTTP \(code)). Попробуйте позже."
        }
    }
}

actor AnimeAPI {
    static let shared = AnimeAPI()
    private let session: URLSession
    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = 60
        config.httpAdditionalHeaders = ["User-Agent": "AniShelf/1.0 (personal iOS client)"]
        session = URLSession(configuration: config)
    }
    func catalog(search: String, page: Int) async throws -> CatalogPage {
        var query = [URLQueryItem(name: "page", value: String(max(1, page))),
                     URLQueryItem(name: "limit", value: "24"),
                     URLQueryItem(name: "f[sorting]", value: "FRESH_AT_DESC")]
        if !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            query.append(URLQueryItem(name: "f[search]", value: String(search.prefix(200))))
        }
        return try await request(path: "anime/catalog/releases", query: query)
    }
    func detail(id: Int) async throws -> Anime {
        try await request(path: "anime/releases/\(id)", query: [])
    }
    private func request<T: Decodable>(path: String, query: [URLQueryItem]) async throws -> T {
        var components = URLComponents(string: "https://aniliberty.top/api/v1/\(path)")!
        components.queryItems = query.isEmpty ? nil : query
        guard let url = components.url else { throw ServiceError.invalidResponse }
        let (bytes, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse else { throw ServiceError.invalidResponse }
        guard (200...299).contains(http.statusCode) else { throw ServiceError.status(http.statusCode) }
        let limit = 12 * 1024 * 1024
        guard response.expectedContentLength <= limit else { throw ServiceError.tooLarge }
        var data = Data()
        for try await byte in bytes {
            if data.count % 8192 == 0 { try Task.checkCancellation() }
            guard data.count < limit else { throw ServiceError.tooLarge }
            data.append(byte)
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(T.self, from: data)
    }
}
