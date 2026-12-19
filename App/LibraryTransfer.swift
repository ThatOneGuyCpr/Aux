import Foundation
import Observation
import SwiftData

// MARK: OPML

enum OPML {
    static func export(_ podcasts: [Podcast]) -> String {
        let outlines = podcasts.map {
            "    <outline type=\"rss\" text=\"\(escape($0.title))\" title=\"\(escape($0.title))\" xmlUrl=\"\(escape($0.feedURL))\"/>"
        }
        return """
        <?xml version="1.0" encoding="UTF-8"?>
        <opml version="2.0">
          <head>
            <title>Aux subscriptions</title>
            <dateCreated>\(Date().formatted(.iso8601))</dateCreated>
          </head>
          <body>
        \(outlines.joined(separator: "\n"))
          </body>
        </opml>
        """
    }

    static func exportFile(_ podcasts: [Podcast]) -> URL? {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Aux Subscriptions.opml")
        do {
            try export(podcasts).write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }

    /// Feed URLs from any OPML file: Pocket Casts, Overcast, Apple Podcasts, Castro and so on.
    /// Nested folders are fine. Falls back to a plain text scan when the XML is malformed,
    /// which happens with exports that leave "&" in URLs unescaped.
    static func feedURLs(in data: Data) -> [String] {
        let reader = OutlineReader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        let parsedCleanly = parser.parse()
        if parsedCleanly, !reader.urls.isEmpty { return reader.urls }

        let text = String(decoding: data, as: UTF8.self)
        guard let regex = try? NSRegularExpression(pattern: "xmlUrl\\s*=\\s*[\"']([^\"']+)[\"']", options: .caseInsensitive) else {
            return reader.urls
        }
        var urls = reader.urls
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range(at: 1), in: text) else { continue }
            let url = unescape(String(text[range]))
            if !urls.contains(url) { urls.append(url) }
        }
        return urls
    }

    static func looksLikeOPML(_ data: Data) -> Bool {
        let head = String(decoding: data.prefix(2048), as: UTF8.self).lowercased()
        return head.contains("<opml")
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func unescape(_ s: String) -> String {
        s.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
    }

    private final class OutlineReader: NSObject, XMLParserDelegate {
        var urls: [String] = []

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            guard name.lowercased() == "outline" else { return }
            let url = attributes.first { $0.key.lowercased() == "xmlurl" }?.value
            if let url = url?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty, !urls.contains(url) {
                urls.append(url)
            }
        }
    }
}

// MARK: Full backup

/// Everything OPML can't carry: listening progress, played episodes, Up next and speed.
struct LibraryBackup: Codable {
    struct Show: Codable {
        var feedURL: String
        var title: String
        var subscribed: Bool
        var subscribedAt: Date?
    }

    struct EpisodeState: Codable {
        var feedURL: String
        var guid: String
        var position: Double
        var isPlayed: Bool
        var isNew: Bool
        var lastPlayedAt: Date?
        var queueOrder: Int?
    }

    var app = "Aux"
    var format = 1
    var created: Date
    var playbackRate: Float
    var shows: [Show]
    var episodes: [EpisodeState]

    static func decode(_ data: Data) -> LibraryBackup? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let backup = try? decoder.decode(LibraryBackup.self, from: data), backup.app == "Aux" else { return nil }
        return backup
    }
}

@MainActor
@Observable
final class LibraryTransfer {
    private(set) var busy = false
    private(set) var status: String?
    private(set) var failures: [String] = []

    func clearStatus() {
        guard !busy else { return }
        status = nil
        failures = []
    }

    // MARK: Export

    func backupFile(context: ModelContext, rate: Float) -> URL? {
        let podcasts = (try? context.fetch(FetchDescriptor<Podcast>())) ?? []
        let touched = (try? context.fetch(FetchDescriptor<Episode>(predicate: #Predicate {
            $0.isPlayed || $0.position > 1 || $0.lastPlayedAt != nil || $0.queueOrder != nil
        }))) ?? []

        let neededFeeds = Set(touched.map(\.feedURL))
        let shows = podcasts
            .filter { $0.isSubscribed || neededFeeds.contains($0.feedURL) }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            .map { LibraryBackup.Show(feedURL: $0.feedURL, title: $0.title, subscribed: $0.isSubscribed, subscribedAt: $0.subscribedAt) }
        let states = touched.map {
            LibraryBackup.EpisodeState(feedURL: $0.feedURL, guid: $0.guid, position: $0.position, isPlayed: $0.isPlayed,
                                       isNew: $0.isNew, lastPlayedAt: $0.lastPlayedAt, queueOrder: $0.queueOrder)
        }
        let backup = LibraryBackup(created: .now, playbackRate: rate, shows: shows, episodes: states)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let day = Date().formatted(.iso8601.year().month().day())
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Aux Backup \(day).json")
        do {
            try encoder.encode(backup).write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    // MARK: Import

    /// Takes an Aux backup or any OPML file and works out which it is.
    func importFile(_ url: URL, context: ModelContext, engine: PlayerEngine) async {
        guard !busy else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        let data = try? Data(contentsOf: url)
        if scoped { url.stopAccessingSecurityScopedResource() }

        guard let data else {
            status = "Couldn't read that file."
            return
        }
        if let backup = LibraryBackup.decode(data) {
            await restore(backup, context: context, engine: engine)
        } else if OPML.looksLikeOPML(data) {
            await importFeeds(OPML.feedURLs(in: data), context: context)
        } else {
            status = "That isn't an OPML file or an Aux backup."
        }
    }

    func importFeeds(_ feeds: [String], context: ModelContext) async {
        guard !feeds.isEmpty else {
            status = "No podcast feeds found in that file."
            return
        }
        busy = true
        failures = []
        status = "Importing 0 of \(feeds.count)…"
        let result = await FeedService.importFeeds(feeds, subscribe: true, context: context) { done, total in
            self.status = "Importing \(done) of \(total)…"
        }
        failures = result.failed
        status = "Added \(result.added) show\(result.added == 1 ? "" : "s")" +
            (result.failed.isEmpty ? "." : ". \(result.failed.count) couldn't be loaded.")
        busy = false
    }

    private func restore(_ backup: LibraryBackup, context: ModelContext, engine: PlayerEngine) async {
        busy = true
        failures = []
        status = "Restoring \(backup.shows.count) shows…"

        let followed = backup.shows.filter(\.subscribed).map(\.feedURL)
        let others = backup.shows.filter { !$0.subscribed }.map(\.feedURL)
        let total = backup.shows.count
        let first = await FeedService.importFeeds(followed, subscribe: true, context: context) { done, _ in
            self.status = "Restoring \(done) of \(total) shows…"
        }
        let second = await FeedService.importFeeds(others, subscribe: false, context: context) { done, _ in
            self.status = "Restoring \(followed.count + done) of \(total) shows…"
        }

        var restored = 0
        for state in backup.episodes {
            let key = state.feedURL + "#" + state.guid
            var descriptor = FetchDescriptor<Episode>(predicate: #Predicate { $0.key == key })
            descriptor.fetchLimit = 1
            guard let episode = try? context.fetch(descriptor).first else { continue }
            // Keep whichever side was listened to more recently.
            let localIsNewer = (episode.lastPlayedAt ?? .distantPast) > (state.lastPlayedAt ?? .distantPast)
            if !localIsNewer {
                episode.position = state.position
                episode.isPlayed = state.isPlayed
                episode.lastPlayedAt = state.lastPlayedAt
                episode.isNew = state.isNew
            }
            if episode.queueOrder == nil, let order = state.queueOrder { episode.queueOrder = order }
            restored += 1
        }
        for show in backup.shows {
            if let date = show.subscribedAt, let podcast = FeedService.existing(show.feedURL, in: context) {
                podcast.subscribedAt = date
            }
        }
        try? context.save()
        if backup.playbackRate > 0 { engine.setRate(backup.playbackRate) }
        engine.restoreIfIdle()

        failures = first.failed + second.failed
        status = "Restored \(first.added) show\(first.added == 1 ? "" : "s") and progress on \(restored) episode\(restored == 1 ? "" : "s")" +
            (failures.isEmpty ? "." : ". \(failures.count) feed\(failures.count == 1 ? "" : "s") couldn't be loaded.")
        busy = false
    }
}
