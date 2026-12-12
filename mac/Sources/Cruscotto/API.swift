import Foundation

enum APIError: LocalizedError {
    case invalidURL(String)
    case status(Int)
    case decoding(String)
    case transport(String)

    var errorDescription: String? {
        switch self {
        case .invalidURL(let text): return "Invalid server address: \(text)"
        case .status(let code): return "Server replied with HTTP \(code)"
        case .decoding(let text): return "Unexpected response: \(text)"
        case .transport(let text): return text
        }
    }
}

struct APIClient {
    let baseURL: URL
    private let session: URLSession

    init(baseURL: URL) {
        self.baseURL = baseURL
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        configuration.waitsForConnectivity = false
        configuration.httpShouldUsePipelining = true
        self.session = URLSession(configuration: configuration)
    }

    func url(path: String, query: [String: String] = [:]) throws -> URL {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        guard components != nil else { throw APIError.invalidURL(baseURL.absoluteString) }
        let trimmed = path.hasPrefix("/") ? String(path.dropFirst()) : path
        var basePath = components?.path ?? ""
        if basePath.hasSuffix("/") { basePath = String(basePath.dropLast()) }
        components?.path = basePath + "/" + trimmed
        if !query.isEmpty {
            components?.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        guard let url = components?.url else { throw APIError.invalidURL(baseURL.absoluteString) }
        return url
    }

    func get<T: Decodable>(_ path: String, query: [String: String] = [:], timeout: TimeInterval = 15) async throws -> T {
        let requestURL = try url(path: path, query: query)
        var request = URLRequest(url: requestURL)
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw APIError.status(http.statusCode)
            }
            do {
                let decoder = JSONDecoder()
                decoder.keyDecodingStrategy = .convertFromSnakeCase
                return try decoder.decode(T.self, from: data)
            } catch {
                throw APIError.decoding(String(describing: error))
            }
        } catch let error as APIError {
            throw error
        } catch {
            throw APIError.transport(error.localizedDescription)
        }
    }
}
