import Foundation
import SwiftUI

struct StoreShow: Hashable, Identifiable, Sendable {
    let id: Int
    let name: String
    let artist: String
    let feedURL: String?
    let artworkURL: String?
    let genre: String?
    let episodeCount: Int?
}

struct StoreCategory: Hashable, Identifiable, Sendable {
    let id: Int
    let name: String
    let hue: Double

    var color: Color { Color(hue: hue, saturation: 0.6, brightness: 0.42) }

    static let all: [StoreCategory] = {
        let list: [(Int, String)] = [
            (1489, "News"), (1545, "Sports"), (1303, "Comedy"), (1310, "Music"),
            (1488, "True Crime"), (1487, "History"), (1324, "Society & Culture"), (1321, "Business"),
            (1318, "Technology"), (1309, "TV & Film"), (1533, "Science"), (1301, "Arts"),
            (1304, "Education"), (1512, "Health & Fitness"), (1483, "Fiction"), (1502, "Leisure"),
            (1314, "Religion & Spirituality"), (1305, "Kids & Family"), (1511, "Government"),
        ]
        return list.enumerated().map { index, entry in
            StoreCategory(id: entry.0, name: entry.1, hue: Double((index * 7) % 19) / 19.0)
        }
    }()
}

/// Apple's free iTunes Search API and podcast charts. No key needed.
enum StoreAPI {
    static var country: String {
        Locale.current.region?.identifier.lowercased() ?? "us"
    }

    private struct Response: Decodable { let results: [Item] }

    private struct Item: Decodable {
        let collectionId: Int?
        let collectionName: String?
        let artistName: String?
        let feedUrl: String?
        let artworkUrl600: String?
        let artworkUrl100: String?
        let primaryGenreName: String?
        let trackCount: Int?

        var show: StoreShow? {
            guard let collectionId, let collectionName else { return nil }
            return StoreShow(id: collectionId, name: collectionName, artist: artistName ?? "",
                             feedURL: feedUrl, artworkURL: artworkUrl600 ?? artworkUrl100,
                             genre: primaryGenreName, episodeCount: trackCount)
        }
    }

    static func search(_ term: String, genreID: Int? = nil, limit: Int = 40) async throws -> [StoreShow] {
        var components = URLComponents(string: "https://itunes.apple.com/search")!
        var items = [URLQueryItem(name: "term", value: term),
                     URLQueryItem(name: "media", value: "podcast"),
                     URLQueryItem(name: "entity", value: "podcast"),
                     URLQueryItem(name: "limit", value: String(limit)),
                     URLQueryItem(name: "country", value: country)]
        if let genreID { items.append(URLQueryItem(name: "genreId", value: String(genreID))) }
        components.queryItems = items
        return try await shows(from: components.url!)
    }

    static func lookup(_ ids: [Int]) async throws -> [StoreShow] {
        guard !ids.isEmpty else { return [] }
        var components = URLComponents(string: "https://itunes.apple.com/lookup")!
        components.queryItems = [URLQueryItem(name: "id", value: ids.map(String.init).joined(separator: ",")),
                                 URLQueryItem(name: "entity", value: "podcast"),
                                 URLQueryItem(name: "country", value: country)]
        let found = try await shows(from: components.url!)
        let byID = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return ids.compactMap { byID[$0] }
    }

    /// Overall top shows, in chart order.
    static func topShows(limit: Int = 50) async throws -> [StoreShow] {
        let url = URL(string: "https://rss.marketingtools.apple.com/api/v2/\(country)/podcasts/top/\(limit)/podcasts.json")!
        let json = try await jsonObject(from: url)
        let results = ((json as? [String: Any])?["feed"] as? [String: Any])?["results"] as? [[String: Any]] ?? []
        let ids = results.compactMap { ($0["id"] as? String).flatMap(Int.init) }
        return try await lookup(ids)
    }

    /// Top shows in one category. Falls back to a genre search if the chart is unavailable.
    static func topShows(in category: StoreCategory) async throws -> [StoreShow] {
        let url = URL(string: "https://itunes.apple.com/\(country)/rss/toppodcasts/limit=50/genre=\(category.id)/json")!
        if let json = try? await jsonObject(from: url) {
            let entries = ((json as? [String: Any])?["feed"] as? [String: Any])?["entry"] as? [[String: Any]] ?? []
            let ids = entries.compactMap { entry -> Int? in
                let attributes = (entry["id"] as? [String: Any])?["attributes"] as? [String: Any]
                return (attributes?["im:id"] as? String).flatMap(Int.init)
            }
            if !ids.isEmpty, let shows = try? await lookup(ids), !shows.isEmpty { return shows }
        }
        return try await search(category.name, genreID: category.id, limit: 50)
    }

    // MARK: Plumbing

    private static func data(from url: URL) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue(FeedFetcher.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw FeedError.http(http.statusCode)
        }
        return data
    }

    private static func shows(from url: URL) async throws -> [StoreShow] {
        let response = try JSONDecoder().decode(Response.self, from: try await data(from: url))
        return response.results.compactMap(\.show)
    }

    private static func jsonObject(from url: URL) async throws -> Any {
        try JSONSerialization.jsonObject(with: try await data(from: url))
    }
}
