import Foundation

struct ParsedFeed: Sendable {
    var title = ""
    var author = ""
    var summary = ""
    var artworkURL: String?
    var category = ""
    var link: String?
    var items: [ParsedItem] = []
    /// Podcasting 2.0 podroll: other shows this show recommends.
    var podroll: [String] = []
    /// Fingerprint of the raw feed, to skip unchanged copies next time.
    var contentHash = ""
}

struct ParsedItem: Sendable {
    var guid: String
    var title: String
    var summary: String
    var pubDate: Date?
    var duration: Double?
    var audioURL: String
    var artworkURL: String?
    var chaptersURL: String?
    var transcriptURL: String?
    var transcriptType: String?
    var link: String?
    var notesHTML: String
}

/// RSS 2.0 reader with the iTunes and Podcasting 2.0 tags Aux uses.
final class FeedParser: NSObject, XMLParserDelegate {
    private var feed = ParsedFeed()
    private(set) var endedEarly = false
    private var text = ""
    private var inItem = false
    private var inChannelImage = false
    private var inPodroll = false
    private var categoryDepth = 0
    private var topCategory = ""
    private var subCategory = ""

    private var fields: [String: String] = [:]
    private var enclosure: String?
    private var itemArtwork: String?
    private var chapters: String?
    private var transcripts: [(url: String, type: String)] = []

    func parse(_ data: Data) throws -> ParsedFeed {
        let parser = XMLParser(data: data)
        parser.delegate = self
        if !parser.parse() {
            // One stray character near the end shouldn't cost you the whole show.
            guard !feed.items.isEmpty else { throw parser.parserError ?? FeedError.notAFeed }
            endedEarly = true
        }
        guard !feed.title.isEmpty || !feed.items.isEmpty else { throw FeedError.notAFeed }
        feed.category = subCategory.isEmpty ? topCategory : "\(topCategory) · \(subCategory)"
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
            chapters = nil
            transcripts = []
        case "image" where !inItem:
            inChannelImage = true
        case "enclosure" where inItem:
            let type = attributes["type"] ?? "audio"
            if enclosure == nil, type.hasPrefix("audio") || type.hasPrefix("video"), let url = attributes["url"] {
                enclosure = url.trimmingCharacters(in: .whitespaces)
            }
        case "itunes:image":
            if let href = attributes["href"], !href.isEmpty {
                if inItem { itemArtwork = href } else if feed.artworkURL == nil { feed.artworkURL = href }
            }
        case "itunes:category" where !inItem:
            if let label = attributes["text"] {
                if categoryDepth == 0, topCategory.isEmpty {
                    topCategory = label
                } else if categoryDepth == 1, subCategory.isEmpty, !topCategory.isEmpty {
                    subCategory = label
                }
            }
            categoryDepth += 1
        case "podcast:podroll" where !inItem:
            inPodroll = true
        case "podcast:remoteItem" where inPodroll:
            let medium = attributes["medium"] ?? "podcast"
            if medium == "podcast", let url = attributes["feedUrl"], !url.isEmpty, !feed.podroll.contains(url) {
                feed.podroll.append(url)
            }
        case "podcast:chapters" where inItem:
            chapters = attributes["url"]
        case "podcast:transcript" where inItem:
            if let url = attributes["url"] {
                transcripts.append((url, attributes["type"] ?? ""))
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

        if name == "podcast:podroll" {
            inPodroll = false
            return
        }

        if name == "itunes:category", !inItem {
            categoryDepth = max(categoryDepth - 1, 0)
            return
        }

        if inItem {
            switch name {
            case "title", "guid", "pubDate", "itunes:duration", "description", "itunes:summary", "content:encoded", "link":
                if fields[name] == nil, !value.isEmpty { fields[name] = value }
            case "item":
                inItem = false
                finishItem()
            default:
                break
            }
            return
        }

        switch name {
        case "title" where !inChannelImage && feed.title.isEmpty:
            feed.title = value.strippingHTML
        case "url" where inChannelImage && feed.artworkURL == nil:
            feed.artworkURL = value
        case "image":
            inChannelImage = false
        case "itunes:author" where feed.author.isEmpty:
            feed.author = value
        case "description", "itunes:summary":
            if feed.summary.isEmpty { feed.summary = value.strippingHTML }
        case "link" where feed.link == nil && !inChannelImage:
            feed.link = value
        default:
            break
        }
    }

    private func finishItem() {
        guard let audio = enclosure, !audio.isEmpty else { return }
        let summary = (fields["itunes:summary"] ?? fields["description"] ?? fields["content:encoded"] ?? "").strippingHTML
        let guid = fields["guid"] ?? audio
        feed.items.append(ParsedItem(
            guid: guid,
            title: (fields["title"] ?? "Untitled episode").strippingHTML,
            summary: summary,
            pubDate: fields["pubDate"].flatMap(Self.parseDate),
            duration: fields["itunes:duration"].flatMap(Self.parseDuration),
            audioURL: audio,
            artworkURL: itemArtwork,
            chaptersURL: chapters,
            transcriptURL: bestTranscript()?.url,
            transcriptType: bestTranscript()?.type,
            link: fields["link"],
            notesHTML: fields["content:encoded"] ?? fields["description"] ?? fields["itunes:summary"] ?? ""
        ))
    }

    private func bestTranscript() -> (url: String, type: String)? {
        let ranking = ["text/vtt", "application/x-subrip", "application/srt", "text/srt", "application/json", "text/html", "text/plain"]
        return transcripts.min { a, b in
            (ranking.firstIndex(of: a.type) ?? 99) < (ranking.firstIndex(of: b.type) ?? 99)
        }
    }

    // MARK: Helpers

    private static let months = ["jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6,
                                 "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12]
    /// Zone names feeds use, as minutes from GMT.
    private static let zones = ["gmt": 0, "utc": 0, "ut": 0, "z": 0, "est": -300, "edt": -240, "cst": -360, "cdt": -300,
                                "mst": -420, "mdt": -360, "pst": -480, "pdt": -420, "bst": 60, "cet": 60, "cest": 120]

    /// Reads "Tue, 03 Dec 2026 05:00:00 -0500" and its many near misses. Written out by hand because feeds are read
    /// several at once, and a DateFormatter shared between them mixes up their formats.
    static func parseDate(_ raw: String) -> Date? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count >= 10, text.prefix(4).allSatisfy(\.isNumber), text.dropFirst(4).first == "-" { return isoDate(text) }

        var parts = text.replacingOccurrences(of: ",", with: " ").split(whereSeparator: \.isWhitespace).map(String.init)
        if let first = parts.first, first.first?.isNumber == false { parts.removeFirst() }
        guard parts.count >= 3, let day = Int(parts[0]), let month = months[String(parts[1].lowercased().prefix(3))],
              var year = Int(parts[2]), (1...31).contains(day) else { return nil }
        if year < 100 { year += year < 70 ? 2000 : 1900 }

        var seconds = 0
        if parts.count > 3 {
            let clock = parts[3].split(separator: ":").compactMap { Double($0) }
            guard clock.count >= 2 else { return nil }
            seconds = Int(clock[0]) * 3600 + Int(clock[1]) * 60 + (clock.count > 2 ? Int(clock[2]) : 0)
        }
        let offset = parts.count > 4 ? zoneMinutes(parts[4]) : 0
        return Date(timeIntervalSince1970: Double(daysSince1970(year, month, day) * 86_400 + seconds - offset * 60))
    }

    private static func zoneMinutes(_ raw: String) -> Int {
        if let named = zones[raw.lowercased()] { return named }
        let digits = raw.filter(\.isNumber)
        guard raw.first == "+" || raw.first == "-", digits.count >= 3, let value = Int(digits) else { return 0 }
        let minutes = value / 100 * 60 + value % 100
        return raw.first == "-" ? -minutes : minutes
    }

    /// Days from 1 January 1970, by the usual civil calendar arithmetic.
    private static func daysSince1970(_ year: Int, _ month: Int, _ day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        return era * 146_097 + yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear - 719_468
    }

    private static func isoDate(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        for options: ISO8601DateFormatter.Options in [[.withInternetDateTime], [.withInternetDateTime, .withFractionalSeconds],
                                                      [.withFullDate]] {
            formatter.formatOptions = options
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }

    /// Accepts "3600", "59:12" or "1:02:03".
    static func parseDuration(_ raw: String) -> Double? {
        let parts = raw.split(separator: ":").compactMap { Double($0) }
        guard !parts.isEmpty, parts.count <= 3 else { return nil }
        let seconds = parts.reduce(0) { $0 * 60 + $1 }
        return seconds > 0 ? seconds : nil
    }
}

enum FeedError: LocalizedError {
    case badURL, notAFeed, http(Int), noFeedURL

    var errorDescription: String? {
        switch self {
        case .badURL: "That link doesn't look right."
        case .notAFeed: "That link isn't a podcast feed."
        case .http(let code): "The feed couldn't be loaded (error \(code))."
        case .noFeedURL: "Apple doesn't list a feed for this show."
        }
    }
}

extension String {
    /// Plain text from the HTML that feeds stuff into descriptions.
    var strippingHTML: String {
        guard contains("<") || contains("&") else { return self }
        return plainFromHTML(trim: true)
    }

    /// True when the text holds real tags rather than plain text with a stray "<".
    var looksLikeHTML: Bool {
        range(of: "<[a-zA-Z/][^>]*>", options: .regularExpression) != nil
    }

    func plainFromHTML(trim: Bool) -> String {
        var s = self
        if s.looksLikeHTML {
            // In HTML, source line breaks are just spaces.
            s = s.replacingOccurrences(of: "\\s*\\n\\s*", with: " ", options: .regularExpression)
        }
        s = s.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "</p>|</li>|</div>", with: "\n\n", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "<li[^>]*>", with: "• ", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let entities = ["&nbsp;": " ", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'",
                        "&apos;": "'", "&rsquo;": "\u{2019}", "&lsquo;": "\u{2018}", "&rdquo;": "\u{201D}",
                        "&ldquo;": "\u{201C}", "&mdash;": "\u{2014}", "&ndash;": "\u{2013}", "&hellip;": "\u{2026}"]
        for (entity, char) in entities { s = s.replacingOccurrences(of: entity, with: char) }
        s = s.decodingNumericEntities
        // Last, so "&amp;lt;" always comes out as "&lt;". Any other order gives a different answer from one launch to the
        // next, and every episode looks edited.
        s = s.replacingOccurrences(of: "&amp;", with: "&")
        s = s.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\n[ \\t]+", with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: "\\n\\s*\\n\\s*\\n+", with: "\n\n", options: .regularExpression)
        return trim ? s.trimmingCharacters(in: .whitespacesAndNewlines) : s
    }

    private var decodingNumericEntities: String {
        guard let regex = try? NSRegularExpression(pattern: "&#(x?)([0-9a-fA-F]+);") else { return self }
        var result = self
        let matches = regex.matches(in: self, range: NSRange(startIndex..., in: self)).reversed()
        for match in matches {
            guard let whole = Range(match.range, in: result),
                  let hexFlag = Range(match.range(at: 1), in: result),
                  let digits = Range(match.range(at: 2), in: result) else { continue }
            let radix = result[hexFlag].isEmpty ? 10 : 16
            if let code = UInt32(result[digits], radix: radix), let scalar = Unicode.Scalar(code) {
                result.replaceSubrange(whole, with: String(Character(scalar)))
            }
        }
        return result
    }
}
