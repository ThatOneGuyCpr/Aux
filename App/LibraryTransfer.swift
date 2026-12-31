import Foundation
import Observation
import SwiftData
import UIKit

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
struct LibraryBackup: Codable, Sendable {
    struct Show: Codable, Sendable {
        var feedURL: String
        var title: String
        var subscribed: Bool
        var subscribedAt: Date?
        // Added in 0.4. Optional so older backups still restore.
        var customSpeed: Float?
        var skipIntro: Int?
        var skipOutro: Int?
        var oldestFirst: Bool?
        var hidePlayed: Bool?
        // Added in 0.5.
        var customTitle: String?
        var customTintHex: Int?
        var sortIndex: Int?
        // Added with likes.
        var rating: Int?
        // Added in 0.6.
        var autoDownload: Bool?
        var archiveOverride: Bool?
        var archivePlayedDays: Int?
        var archiveUnplayedDays: Int?
        var keepLatest: Int?
        // Added in 0.7.
        var effectsOverride: Bool?
        var trimLevel: Int?
        var volumeBoost: Bool?
        // Added in 0.9.
        var adMode: Int?
        // Added in 0.13.
        var autoQueue: Int?
        // Added in 0.14, so a show whose feed is down (or gone) still comes back.
        var author: String?
        var artworkURL: String?
        var category: String?
        // Added in 1.0.
        var notify: Int?
    }

    struct PlaylistBackup: Codable, Sendable {
        var name: String
        var icon: String
        var isSmart: Bool
        var sortIndex: Int
        var episodeKeys: [String]
        var rulesJSON: String
        // Added in 0.14.
        var colorHex: Int?
        var createdAt: Date?
    }

    struct BookmarkBackup: Codable, Sendable {
        var episodeKey: String
        var time: Double
        var note: String
        var createdAt: Date
        var episodeTitle: String
        var showTitle: String
        // Added in 0.13.
        var quote: String?
        // Added in 0.14.
        var wantsQuote: Bool?
    }

    struct EpisodeState: Codable, Sendable {
        var feedURL: String
        var guid: String
        var position: Double
        var isPlayed: Bool
        var isNew: Bool
        var lastPlayedAt: Date?
        var queueOrder: Int?
        var isStarred: Bool?
        var isArchived: Bool?
        // Added in 0.12.
        var starredAt: Date?
        var skippedChapters: String?
        // Added in 0.14. Enough to put an episode back after its show has dropped it from the feed.
        var title: String?
        var pubDate: Date?
        var duration: Double?
        var audioURL: String?
        var artworkURL: String?
        var link: String?
        var notAds: String?
        var keepOutOfArchive: Bool?
        var skipAutoDownload: Bool?
        var wasDownloaded: Bool?

        var key: String { feedURL + "#" + guid }
    }

    var app = "Aux"
    var format = 1
    var created: Date
    var playbackRate: Float
    var shows: [Show]
    var episodes: [EpisodeState]
    var playlists: [PlaylistBackup]?
    var bookmarks: [BookmarkBackup]?
    // Added in 0.12: settings, listening history, and audiobook progress and notes.
    var settings: Data?
    var stats: StatsData?
    var books: [BookState]?
    /// Added in 0.14: your own show artwork and book covers, by feed.
    var artwork: [String: Data]?

    static func decode(_ data: Data) -> LibraryBackup? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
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

    /// Reads the library on the main thread, then does the slow part (pictures, encoding, writing) off it.
    func backupFile(context: ModelContext, rate: Float) async -> URL? {
        let (backup, pictures) = snapshot(context: context, rate: rate)
        return await Task.detached(priority: .userInitiated) { () -> URL? in
            guard let data = Self.encode(backup, pictures: pictures) else { return nil }
            let day = Date().formatted(.iso8601.year().month().day())
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("Aux Backup \(day).json")
            return (try? data.write(to: url, options: .atomic)) == nil ? nil : url
        }.value
    }

    func backupData(context: ModelContext, rate: Float) -> Data? {
        let (backup, pictures) = snapshot(context: context, rate: rate)
        return Self.encode(backup, pictures: pictures)
    }

    /// The library as plain values, plus the names of the picture files that go with it.
    private func snapshot(context: ModelContext, rate: Float) -> (LibraryBackup, pictures: [String: String]) {
        let podcasts = (try? context.fetch(FetchDescriptor<Podcast>())) ?? []
        let lists = (try? context.fetch(FetchDescriptor<Playlist>())) ?? []
        let marks = (try? context.fetch(FetchDescriptor<Bookmark>())) ?? []
        var touched = (try? context.fetch(FetchDescriptor<Episode>(predicate: #Predicate {
            $0.isPlayed || $0.position > 1 || $0.lastPlayedAt != nil || $0.queueOrder != nil || $0.isStarred || $0.isArchived
        }))) ?? []
        // Anything a playlist or bookmark points to, and anything downloaded or corrected.
        let named = Array(Set(lists.flatMap(\.episodeKeys) + marks.map(\.episodeKey)))
        var have = Set(touched.map(\.key))
        for start in stride(from: 0, to: named.count, by: 200) {
            let keys = Array(named[start..<min(start + 200, named.count)])
            touched += ((try? context.fetch(FetchDescriptor<Episode>(predicate: #Predicate { keys.contains($0.key) }))) ?? [])
                .filter { have.insert($0.key).inserted }
        }
        touched += ((try? context.fetch(FetchDescriptor<Episode>(predicate: #Predicate {
            $0.localFileName != nil || $0.notAds != "" || $0.keepOutOfArchive || $0.skipAutoDownload
        }))) ?? []).filter { have.insert($0.key).inserted }

        let neededFeeds = Set(touched.map(\.feedURL))
        let kept = podcasts.filter { !$0.isAudiobook && ($0.isSubscribed || neededFeeds.contains($0.feedURL) || $0.rating != 0) }
        let shows = kept
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            .map(LibraryBackup.Show.init)
        let states = touched.filter { !$0.isBook }.map {
            LibraryBackup.EpisodeState(feedURL: $0.feedURL, guid: $0.guid, position: $0.position, isPlayed: $0.isPlayed,
                                       isNew: $0.isNew, lastPlayedAt: $0.lastPlayedAt, queueOrder: $0.queueOrder,
                                       isStarred: $0.isStarred, isArchived: $0.isArchived, starredAt: $0.starredAt,
                                       skippedChapters: $0.skippedChapters.isEmpty ? nil : $0.skippedChapters,
                                       title: $0.title, pubDate: $0.pubDate, duration: $0.duration, audioURL: $0.audioURL,
                                       artworkURL: $0.artworkURL, link: $0.link, notAds: $0.notAds.isEmpty ? nil : $0.notAds,
                                       keepOutOfArchive: $0.keepOutOfArchive ? true : nil,
                                       skipAutoDownload: $0.skipAutoDownload ? true : nil,
                                       wasDownloaded: $0.isDownloaded ? true : nil)
        }
        var backup = LibraryBackup(created: .now, playbackRate: rate, shows: shows, episodes: states)
        backup.playlists = lists.map {
            LibraryBackup.PlaylistBackup(name: $0.name, icon: $0.icon, isSmart: $0.isSmart, sortIndex: $0.sortIndex,
                                         episodeKeys: $0.episodeKeys, rulesJSON: $0.rulesJSON, colorHex: $0.colorHex,
                                         createdAt: $0.createdAt)
        }
        backup.bookmarks = marks.filter { !$0.episodeKey.hasPrefix("aux-book://") }.map {
            LibraryBackup.BookmarkBackup(episodeKey: $0.episodeKey, time: $0.time, note: $0.note, createdAt: $0.createdAt,
                                         episodeTitle: $0.episodeTitle, showTitle: $0.showTitle, quote: $0.quote,
                                         wantsQuote: $0.wantsQuote)
        }
        backup.settings = SettingsBackup.export()
        backup.stats = ListeningStats.shared.data
        backup.books = BookMemory.export(context: context)
        // Covers of books still waiting for their audio have to travel again too.
        backup.artwork = BookMemory.waitingCovers()

        var pictures: [String: String] = [:]
        for podcast in podcasts where podcast.isAudiobook || podcast.customArtworkFile != nil {
            if let file = podcast.customArtworkFile ?? podcast.displayArtwork.flatMap({ URL(string: $0) })?.lastPathComponent {
                pictures[podcast.feedURL] = file
            }
        }
        return (backup, pictures)
    }

    nonisolated private static func encode(_ snapshot: LibraryBackup, pictures: [String: String]) -> Data? {
        var backup = snapshot
        var artwork = backup.artwork ?? [:]
        for (feed, file) in pictures { artwork[feed] = BackupPicture.read(file) }
        backup.artwork = artwork.isEmpty ? nil : artwork

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        // One broken length anywhere must not cost you the whole backup.
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        do {
            return try encoder.encode(backup)
        } catch {
            AuxLog.error("Couldn't make a backup", error)
            return nil
        }
    }

    // MARK: Automatic backups

    private static let folderKey = "auxAutoBackupFolder"
    private static let lastAutoKey = "auxLastAutoBackup"
    nonisolated private static let autoPrefix = "Aux Auto Backup "
    nonisolated private static let keepCount = 10

    private(set) var autoBackupError: String?
    private(set) var lastAutoBackup: Date? = UserDefaults.standard.object(forKey: LibraryTransfer.lastAutoKey) as? Date
    private(set) var autoFolderName: String? = LibraryTransfer.resolveFolder()?.lastPathComponent

    var autoBackupOn: Bool { UserDefaults.standard.data(forKey: Self.folderKey) != nil }

    /// Remembers a folder the person picked in Files, so Aux can keep writing to it.
    func chooseAutoBackupFolder(_ url: URL, context: ModelContext, rate: Float) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            UserDefaults.standard.set(bookmark, forKey: Self.folderKey)
            autoFolderName = url.lastPathComponent
            autoBackupError = nil
        } catch {
            autoBackupError = "Aux couldn't keep access to that folder. Try another one."
            AuxLog.error("Backup folder access failed", error)
            return
        }
        backUpNow(context: context, rate: rate)
    }

    func turnOffAutoBackup() {
        UserDefaults.standard.removeObject(forKey: Self.folderKey)
        autoFolderName = nil
        autoBackupError = nil
    }

    /// Runs when Aux opens. At most once an hour, so a busy day doesn't push out older backups.
    func autoBackupIfDue(context: ModelContext, rate: Float) {
        guard autoBackupOn else { return }
        if let last = lastAutoBackup, Date().timeIntervalSince(last) < 3600 { return }
        backUpNow(context: context, rate: rate)
    }

    @ObservationIgnored private var backingUp = false

    func backUpNow(context: ModelContext, rate: Float) {
        guard !backingUp else { return }
        guard let folder = Self.resolveFolder() else {
            autoBackupError = "The backup folder can't be found. Choose it again."
            return
        }
        backingUp = true
        let (backup, pictures) = snapshot(context: context, rate: rate)
        Task {
            // Waiting on iCloud Drive can take seconds, so none of this happens on the main thread.
            let problem = await Task.detached(priority: .utility) { () -> String? in
                guard let data = Self.encode(backup, pictures: pictures) else { return "The backup couldn't be created." }
                return Self.write(data, to: folder)
            }.value
            backingUp = false
            autoBackupError = problem
            guard problem == nil else { return }
            let now = Date()
            UserDefaults.standard.set(now, forKey: Self.lastAutoKey)
            lastAutoBackup = now
            autoFolderName = folder.lastPathComponent
        }
    }

    /// Saves one automatic backup and lets go of old ones. Returns what went wrong, if anything.
    nonisolated private static func write(_ data: Data, to folder: URL) -> String? {
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HHmm"
        let stamp = formatter.string(from: Date())
        let target = folder.appendingPathComponent("\(autoPrefix)\(stamp).json")

        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: target, options: .forReplacing, error: &coordinationError) { url in
            do { try data.write(to: url, options: .atomic) } catch { writeError = error }
        }
        if let problem = writeError ?? coordinationError {
            AuxLog.error("Automatic backup failed", problem)
            return "Backup failed: \(problem.localizedDescription)"
        }

        // Keep the newest few automatic backups. Backups saved by hand are never touched.
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let autos = names.filter { $0.hasPrefix(autoPrefix) && $0.hasSuffix(".json") }.sorted(by: >)
        for name in autos.dropFirst(keepCount) {
            let old = folder.appendingPathComponent(name)
            NSFileCoordinator().coordinate(writingItemAt: old, options: .forDeleting, error: nil) { url in
                try? FileManager.default.removeItem(at: url)
            }
        }
        return nil
    }

    private static func resolveFolder() -> URL? {
        guard let bookmark = UserDefaults.standard.data(forKey: folderKey) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else {
            return nil
        }
        if stale {
            let scoped = url.startAccessingSecurityScopedResource()
            if let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
                UserDefaults.standard.set(fresh, forKey: folderKey)
            }
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        return url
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
            await restore(backup, context: context, engine: engine, downloads: DownloadManager.current)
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

    func restore(_ backup: LibraryBackup, context: ModelContext, engine: PlayerEngine, downloads: DownloadManager? = nil) async {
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
        // A feed that's down, or gone for good, still gets its show back. The next refresh tries it again.
        for show in backup.shows where FeedService.existing(show.feedURL, in: context) == nil {
            let podcast = Podcast(feedURL: show.feedURL)
            context.insert(podcast)
            podcast.title = show.title
            podcast.author = show.author ?? ""
            podcast.artworkURL = show.artworkURL
            podcast.category = show.category ?? ""
            podcast.isSubscribed = show.subscribed
        }

        status = "Restoring progress…"
        var restored = 0
        var wanted: [Episode] = []
        for start in stride(from: 0, to: backup.episodes.count, by: 200) {
            let states = backup.episodes[start..<min(start + 200, backup.episodes.count)]
            let keys = states.map(\.key)
            let found = (try? context.fetch(FetchDescriptor<Episode>(predicate: #Predicate { keys.contains($0.key) }))) ?? []
            let byKey = Dictionary(found.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
            var shows: [String: Podcast] = [:]
            for state in states {
                var episode = byKey[state.key]
                if episode == nil {
                    if shows[state.feedURL] == nil { shows[state.feedURL] = FeedService.existing(state.feedURL, in: context) }
                    if let show = shows[state.feedURL] { episode = Self.revive(state, in: show, context: context) }
                }
                guard let episode else { continue }
                Self.apply(state, to: episode)
                if state.wasDownloaded == true, !episode.isPlayed, !episode.isDownloaded { wanted.append(episode) }
                restored += 1
            }
            // A big library is thousands of these, so let the screen keep up.
            await Task.yield()
        }
        for show in backup.shows {
            guard let podcast = FeedService.existing(show.feedURL, in: context) else { continue }
            show.write(to: podcast, following: false)
            if podcast.customArtworkFile == nil, let picture = backup.artwork?[show.feedURL] {
                podcast.customArtworkFile = BackupPicture.save(picture)
            }
        }
        // Playlists and bookmarks: add what isn't already here, matched by name and by spot.
        let existingLists = (try? context.fetch(FetchDescriptor<Playlist>())) ?? []
        for saved in backup.playlists ?? [] where !existingLists.contains(where: { $0.name == saved.name }) {
            let list = Playlist(name: saved.name, isSmart: saved.isSmart)
            list.icon = saved.icon
            list.sortIndex = saved.sortIndex
            list.episodeKeys = saved.episodeKeys
            list.rulesJSON = saved.rulesJSON
            if let color = saved.colorHex { list.colorHex = color }
            if let date = saved.createdAt { list.createdAt = date }
            context.insert(list)
        }
        let existingMarks = (try? context.fetch(FetchDescriptor<Bookmark>())) ?? []
        for saved in backup.bookmarks ?? [] where !existingMarks.contains(where: {
            $0.episodeKey == saved.episodeKey && abs($0.time - saved.time) < 1
        }) {
            let mark = Bookmark(episodeKey: saved.episodeKey, time: saved.time)
            mark.note = saved.note
            mark.createdAt = saved.createdAt
            mark.episodeTitle = saved.episodeTitle
            mark.showTitle = saved.showTitle
            mark.quote = saved.quote ?? ""
            mark.wantsQuote = saved.wantsQuote ?? true
            context.insert(mark)
        }
        let books = BookMemory.restore(backup.books ?? [], covers: backup.artwork ?? [:], context: context)
        try? context.save()
        if let settings = backup.settings {
            SettingsBackup.restore(settings)
            Appearance.shared.reload()
            engine.applySkipSettings()
            engine.applyRemoteSettings()
            engine.applyEffects()
        }
        if let stats = backup.stats { ListeningStats.shared.merge(stats) }
        if backup.playbackRate > 0 { engine.setGlobalRate(backup.playbackRate) }
        engine.restoreIfIdle()
        // What was on the old phone comes down again, following the Wi-Fi setting.
        for episode in wanted { downloads?.download(episode, automatic: true) }

        failures = first.failed + second.failed
        status = "Restored \(first.added) show\(first.added == 1 ? "" : "s") and progress on \(restored) episode\(restored == 1 ? "" : "s")" +
            (failures.isEmpty ? "." : ". \(failures.count) feed\(failures.count == 1 ? "" : "s") couldn't be loaded; your place is kept and Aux will try again.")
        if downloads != nil, !wanted.isEmpty { status? += " Downloading \(wanted.count) episode\(wanted.count == 1 ? "" : "s") again." }
        if books.waiting > 0 {
            status? += " Add your \(books.waiting == 1 ? "audiobook" : "\(books.waiting) audiobooks") again from Files to pick up where you left off."
        }
        busy = false
    }

    /// Puts back an episode its show no longer lists.
    static func revive(_ state: LibraryBackup.EpisodeState, in podcast: Podcast, context: ModelContext) -> Episode? {
        guard let title = state.title, let audio = state.audioURL, !audio.isEmpty else { return nil }
        let episode = Episode(key: state.key)
        context.insert(episode)
        episode.feedURL = state.feedURL
        episode.guid = state.guid
        episode.title = title
        episode.audioURL = audio
        episode.pubDate = state.pubDate ?? .distantPast
        episode.duration = state.duration ?? 0
        episode.artworkURL = state.artworkURL
        episode.link = state.link
        episode.podcast = podcast
        return episode
    }

    private static func apply(_ state: LibraryBackup.EpisodeState, to episode: Episode) {
        // Keep whichever side was listened to more recently.
        let localIsNewer = (episode.lastPlayedAt ?? .distantPast) > (state.lastPlayedAt ?? .distantPast)
        if !localIsNewer {
            episode.position = state.position.isFinite ? state.position : 0
            episode.isPlayed = state.isPlayed
            episode.lastPlayedAt = state.lastPlayedAt
            episode.isNew = state.isNew
        }
        if episode.queueOrder == nil, let order = state.queueOrder { episode.queueOrder = order }
        if state.isStarred == true, !episode.isStarred {
            episode.isStarred = true
            episode.starredAt = state.starredAt ?? .now
        }
        if let skipped = state.skippedChapters, episode.skippedChapters.isEmpty { episode.skippedChapters = skipped }
        if let refused = state.notAds, episode.notAds.isEmpty { episode.notAds = refused }
        if state.keepOutOfArchive == true { episode.keepOutOfArchive = true }
        if state.skipAutoDownload == true { episode.skipAutoDownload = true }
        if state.isArchived == true, !episode.isArchived, episode.queueOrder == nil {
            episode.isArchived = true
            episode.archivedAt = .now
        }
    }
}

extension LibraryBackup.Show {
    init(_ show: Podcast) {
        self.init(feedURL: show.feedURL, title: show.title, subscribed: show.isSubscribed, subscribedAt: show.subscribedAt,
                  customSpeed: show.customSpeed, skipIntro: show.skipIntro, skipOutro: show.skipOutro,
                  oldestFirst: show.oldestFirst, hidePlayed: show.hidePlayed,
                  customTitle: show.customTitle, customTintHex: show.customTintHex, sortIndex: show.sortIndex,
                  rating: show.rating, autoDownload: show.autoDownload, archiveOverride: show.archiveOverride,
                  archivePlayedDays: show.archivePlayedDays, archiveUnplayedDays: show.archiveUnplayedDays,
                  keepLatest: show.keepLatest, effectsOverride: show.effectsOverride,
                  trimLevel: show.trimLevel, volumeBoost: show.volumeBoost, adMode: show.adMode,
                  autoQueue: show.autoQueue, author: show.author, artworkURL: show.artworkURL, category: show.category, notify: show.notify)
    }

    /// Puts these settings on a show. A backup only adds; syncing (`following`) also takes away, so turning off a
    /// show's own speed on one device turns it off on the rest.
    func write(to show: Podcast, following: Bool = true) {
        if following {
            show.isSubscribed = subscribed
            show.customSpeed = customSpeed
            show.customTitle = customTitle
            show.customTintHex = customTintHex
        } else {
            if let customSpeed { show.customSpeed = customSpeed }
            if let customTitle { show.customTitle = customTitle }
            if let customTintHex { show.customTintHex = customTintHex }
        }
        if let subscribedAt { show.subscribedAt = subscribedAt }
        if let skipIntro { show.skipIntro = skipIntro }
        if let skipOutro { show.skipOutro = skipOutro }
        if let oldestFirst { show.oldestFirst = oldestFirst }
        if let hidePlayed { show.hidePlayed = hidePlayed }
        if let sortIndex { show.sortIndex = sortIndex }
        if let rating { show.rating = rating }
        if let autoDownload { show.autoDownload = autoDownload }
        if let archiveOverride { show.archiveOverride = archiveOverride }
        if let archivePlayedDays { show.archivePlayedDays = archivePlayedDays }
        if let archiveUnplayedDays { show.archiveUnplayedDays = archiveUnplayedDays }
        if let keepLatest { show.keepLatest = keepLatest }
        if let effectsOverride { show.effectsOverride = effectsOverride }
        if let trimLevel { show.trimLevel = trimLevel }
        if let volumeBoost { show.volumeBoost = volumeBoost }
        if let adMode { show.adMode = adMode }
        if let autoQueue { show.autoQueue = autoQueue }
        if let notify { show.notify = notify }
    }
}

/// Your own pictures, small enough to travel in a backup.
enum BackupPicture {
    static func read(_ name: String) -> Data? {
        guard let data = try? Data(contentsOf: ArtworkFiles.directory.appendingPathComponent(name)) else { return nil }
        guard data.count > 400_000, let image = UIImage(data: data) else { return data }
        let scale = min(1, 1000 / max(image.size.width, image.size.height, 1))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.82) { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    /// Saves a picture under a new name and returns that name.
    static func save(_ data: Data) -> String? {
        guard UIImage(data: data) != nil else { return nil }
        let name = "\(UUID().uuidString).jpg"
        return (try? data.write(to: ArtworkFiles.directory.appendingPathComponent(name), options: .atomic)) == nil ? nil : name
    }
}
