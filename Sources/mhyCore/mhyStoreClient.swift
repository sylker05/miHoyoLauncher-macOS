import Foundation

/// One App Store search result (decoded from the public iTunes Search API).
public struct mhyStoreApp: Codable, Equatable, Sendable, Identifiable {
    public let trackId: Int64
    public let bundleId: String?
    public let trackName: String?
    public let version: String?
    public let price: Double?
    public let formattedPrice: String?
    public let sellerName: String?
    public let artworkUrl100: String?

    public var artworkURL: URL? {
        guard let artworkUrl100, let url = URL(string: artworkUrl100), url.scheme == "https",
              url.host?.lowercased().hasSuffix(".mzstatic.com") == true else { return nil }
        return url
    }

    public var id: Int64 { trackId }
    public var displayName: String { trackName ?? bundleId ?? "App \(trackId)" }
}

/// Public App Store search via `https://itunes.apple.com/search` with an explicit storefront region.
public enum mhyStoreClient {
    // Public metadata is transient. Do not populate the system URL cache or cookie jar.
    package static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        return URLSession(configuration: configuration)
    }()

    public struct Region: Equatable, Hashable, Identifiable, Sendable {
        public let code: String
        public let name: String
        public var id: String { code }
    }

    /// Storefronts offered by the region picker (ISO country code + display name).
    public static let regions: [Region] = [
        Region(code: "cn", name: "中国大陆"),
        Region(code: "hk", name: "中国香港"),
        Region(code: "tw", name: "中国台湾"),
        Region(code: "us", name: "美国"),
        Region(code: "jp", name: "日本"),
        Region(code: "kr", name: "韩国"),
        Region(code: "sg", name: "新加坡"),
        Region(code: "gb", name: "英国"),
        Region(code: "de", name: "德国"),
        Region(code: "fr", name: "法国"),
        Region(code: "ca", name: "加拿大"),
        Region(code: "au", name: "澳大利亚")
    ]

    public static func regionName(for code: String) -> String {
        regions.first(where: { $0.code == code })?.name ?? code
    }

    public enum SearchError: Error, LocalizedError, Equatable {
        case http(Int)
        case invalidResponse

        public var errorDescription: String? {
            switch self {
            case .http(let code): return "App Store 搜索失败（HTTP \(code)）"
            case .invalidResponse: return "App Store 搜索返回了无法解析的数据"
            }
        }
    }

    private struct Response: Codable {
        let resultCount: Int?
        let results: [mhyStoreApp]?
    }

    /// Search one storefront (`country` = ISO storefront code, e.g. `cn`, `us`).
    public static func search(term: String, country: String, limit: Int = 25) async throws -> [mhyStoreApp] {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var comps = URLComponents(string: "https://itunes.apple.com/search")!
        comps.queryItems = [
            URLQueryItem(name: "term", value: trimmed),
            URLQueryItem(name: "country", value: country.lowercased()),
            URLQueryItem(name: "media", value: "software"),
            URLQueryItem(name: "entity", value: "software"),
            URLQueryItem(name: "limit", value: String(max(1, min(limit, 50))))
        ]
        guard let url = comps.url else { throw SearchError.invalidResponse }
        return try await results(at: url)
    }

    /// Resolve an exact identifier in the requested storefront, never a fuzzy title match.
    public static func lookup(bundleID: String, country: String) async throws -> [mhyStoreApp] {
        var components = URLComponents(string: "https://itunes.apple.com/lookup")!
        components.queryItems = [URLQueryItem(name: "bundleId", value: bundleID),
                                 URLQueryItem(name: "country", value: country),
                                 URLQueryItem(name: "entity", value: "software")]
        guard let url = components.url else { throw SearchError.invalidResponse }
        return try await results(at: url)
    }

    private static func results(at url: URL) async throws -> [mhyStoreApp] {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw SearchError.invalidResponse }
        guard http.statusCode == 200 else { throw SearchError.http(http.statusCode) }
        return try parse(data)
    }

    /// Decode an iTunes Search API payload.
    public static func parse(_ data: Data) throws -> [mhyStoreApp] {
        do {
            return try JSONDecoder().decode(Response.self, from: data).results ?? []
        } catch {
            throw SearchError.invalidResponse
        }
    }
}
