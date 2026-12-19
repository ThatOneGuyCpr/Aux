import Foundation

struct Feed {
    var title: String
    var artworkURL: URL?
    var episodes: [Episode]
}

struct Episode: Identifiable, Hashable {
    let id: String
    let title: String
    let audioURL: URL
    let pubDate: Date?
    let duration: Double?
    let artworkURL: URL?
}

/// Minimal RSS reader for the audio test: channel title and artwork, plus each
/// item's title, enclosure, date, duration and artwork.
final class FeedParser: NSObject, XMLParserDelegate {
    static func fetch(_ url: URL) async throws -> Feed {
        var request = URLRequest(url: url)
        request.setValue("Aux/0.1 (iPhone podcast app)", forHTTPHeaderField: "User-Agent")
        let (data, _) = try await URLSession.shared.data(for: request)
        return try FeedParser().parse(data)
    }

    private var feed = Feed(title: "", artworkURL: nil, episodes: [])
    private var text = ""
    private var inItem = false
    private var inChannelImage = false
    private var fields: [String: String] = [:]
    private var enclosure: URL?
    private var itemArtwork: URL?

    func parse(_ data: Data) throws -> Feed {
        let parser = XMLParser(data: data)
        parser.delegate = self
        guard parser.parse() else {
            throw parser.parserError ?? URLError(.cannotParseResponse)
        }
        guard !feed.episodes.isEmpty else {
            throw URLError(.cannotParseResponse, userInfo: [NSLocalizedDescriptionKey: "No playable episodes in this feed."])
        }
        return feed
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String] = [:]) {
        text = ""
        switch name {
        case "item":
            inItem = true
            fields = [:]
            enclosure = nil
            itemArtwork = nil
        case "image" where !inItem:
            inChannelImage = true
        case "enclosure" where inItem:
            let type = attributes["type"] ?? "audio"
            if enclosure == nil, type.hasPrefix("audio") || type.hasPrefix("video"),
               let raw = attributes["url"], let url = URL(string: raw) {
                enclosure = url
            }
        case "itunes:image":
            if let raw = attributes["href"], let url = URL(string: raw) {
                if inItem { itemArtwork = url } else if feed.artworkURL == nil { feed.artworkURL = url }
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser, foundCDATA block: Data) {
        text += String(data: block, encoding: .utf8) ?? ""
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        defer { text = "" }

        if inItem {
            switch name {
            case "title", "guid", "pubDate", "itunes:duration":
                if fields[name] == nil { fields[name] = value }
            case "item":
                inItem = false
                guard let audio = enclosure else { return }
                feed.episodes.append(Episode(
                    id: fields["guid"].flatMap { $0.isEmpty ? nil : $0 } ?? audio.absoluteString,
                    title: fields["title"] ?? "Untitled episode",
                    audioURL: audio,
                    pubDate: fields["pubDate"].flatMap(Self.parseDate),
                    duration: fields["itunes:duration"].flatMap(Self.parseDuration),
                    artworkURL: itemArtwork
                ))
            default:
                break
            }
            return
        }

        switch name {
        case "title" where !inChannelImage && feed.title.isEmpty:
            feed.title = value
        case "url" where inChannelImage && feed.artworkURL == nil:
            feed.artworkURL = URL(string: value)
        case "image":
            inChannelImage = false
        default:
            break
        }
    }

    // MARK: Helpers

    private static let dateFormats = ["EEE, dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm:ss zzz",
                                      "dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm Z"]

    static func parseDate(_ raw: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in dateFormats {
            formatter.dateFormat = format
            if let date = formatter.date(from: raw) { return date }
        }
        return nil
    }

    /// Accepts "3600", "59:12" or "1:02:03".
    static func parseDuration(_ raw: String) -> Double? {
        let parts = raw.split(separator: ":").compactMap { Double($0) }
        guard !parts.isEmpty, parts.count <= 3 else { return nil }
        return parts.reduce(0) { $0 * 60 + $1 }
    }
}
