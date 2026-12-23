import Foundation

enum HTTPError: LocalizedError {
    case status(Int), badData
    var errorDescription: String? {
        switch self {
        case .status(let c): return "Сервер відповів кодом \(c)."
        case .badData: return "Сервер повернув незрозумілі дані."
        }
    }
}

/// Спільний клієнт з User-Agent (MusicBrainz без нього відмовляє) і обмеженням частоти запитів.
actor HTTP {
    static let shared = HTTP()
    private let session: URLSession
    private var lastRequest: [String: Date] = [:]
    static let userAgent = "PodDrop/1.0 ( macOS iPod helper )"

    init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 30
        cfg.httpAdditionalHeaders = ["User-Agent": HTTP.userAgent, "Accept": "application/json"]
        session = URLSession(configuration: cfg)
    }

    /// minInterval — пауза між запитами до одного хоста (MusicBrainz: 1 с, AcoustID: 0,34 с).
    func data(_ url: URL, minInterval: TimeInterval = 0) async throws -> Data {
        if minInterval > 0, let host = url.host {
            if let last = lastRequest[host] {
                let wait = minInterval - Date().timeIntervalSince(last)
                if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            }
            lastRequest[host] = Date()
        }
        var attempt = 0
        while true {
            let (data, response) = try await session.data(from: url)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 200
            if code == 503 || code == 429, attempt < 3 {
                attempt += 1
                try await Task.sleep(nanoseconds: UInt64(attempt) * 1_500_000_000)
                continue
            }
            guard (200..<300).contains(code) else { throw HTTPError.status(code) }
            return data
        }
    }

    /// POST з form-urlencoded тілом. Повертає тіло навіть при коді 400 (AcoustID так повідомляє про помилки).
    func post(_ url: URL, form: Data, minInterval: TimeInterval = 0) async throws -> Data {
        if minInterval > 0, let host = url.host {
            if let last = lastRequest[host] {
                let wait = minInterval - Date().timeIntervalSince(last)
                if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            }
            lastRequest[host] = Date()
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = form
        let (data, response) = try await session.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<500).contains(code) else { throw HTTPError.status(code) }
        return data
    }

    func json<T: Decodable>(_ type: T.Type, _ url: URL, minInterval: TimeInterval = 0) async throws -> T {
        let d = try await data(url, minInterval: minInterval)
        do { return try JSONDecoder().decode(T.self, from: d) } catch { throw HTTPError.badData }
    }
}

extension URL {
    static func build(_ base: String, _ query: [String: String]) -> URL {
        var c = URLComponents(string: base)!
        c.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        // «+» у значеннях має бути закодований, інакше сервер прочитає його як пробіл.
        c.percentEncodedQuery = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return c.url!
    }
}
