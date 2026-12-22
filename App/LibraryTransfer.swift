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
    }

    struct PlaylistBackup: Codable {
        var name: String
        var icon: String
        var isSmart: Bool
        var sortIndex: Int
        var episodeKeys: [String]
        var rulesJSON: String
    }

    struct BookmarkBackup: Codable {
        var episodeKey: String
        var time: Double
        var note: String
        var createdAt: Date
        var episodeTitle: String
        var showTitle: String
        // Added in 0.13.
        var quote: String?
    }

    struct EpisodeState: Codable {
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
        guard let data = backupData(context: context, rate: rate) else { return nil }
        let day = Date().formatted(.iso8601.year().month().day())
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Aux Backup \(day).json")
        do {
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }

    func backupData(context: ModelContext, rate: Float) -> Data? {
        let podcasts = (try? context.fetch(FetchDescriptor<Podcast>())) ?? []
        let touched = (try? context.fetch(FetchDescriptor<Episode>(predicate: #Predicate {
            $0.isPlayed || $0.position > 1 || $0.lastPlayedAt != nil || $0.queueOrder != nil || $0.isStarred || $0.isArchived
        }))) ?? []

        let neededFeeds = Set(touched.map(\.feedURL))
        let shows = podcasts
            .filter { !$0.isAudiobook && ($0.isSubscribed || neededFeeds.contains($0.feedURL) || $0.rating != 0) }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            .map { LibraryBackup.Show(feedURL: $0.feedURL, title: $0.title, subscribed: $0.isSubscribed, subscribedAt: $0.subscribedAt,
                                      customSpeed: $0.customSpeed, skipIntro: $0.skipIntro, skipOutro: $0.skipOutro,
                                      oldestFirst: $0.oldestFirst, hidePlayed: $0.hidePlayed,
                                      customTitle: $0.customTitle, customTintHex: $0.customTintHex, sortIndex: $0.sortIndex,
                                      rating: $0.rating, autoDownload: $0.autoDownload, archiveOverride: $0.archiveOverride,
                                      archivePlayedDays: $0.archivePlayedDays, archiveUnplayedDays: $0.archiveUnplayedDays,
                                      keepLatest: $0.keepLatest, effectsOverride: $0.effectsOverride,
                                      trimLevel: $0.trimLevel, volumeBoost: $0.volumeBoost, adMode: $0.adMode,
                                      autoQueue: $0.autoQueue) }
        let states = touched.filter { !$0.isBook }.map {
            LibraryBackup.EpisodeState(feedURL: $0.feedURL, guid: $0.guid, position: $0.position, isPlayed: $0.isPlayed,
                                       isNew: $0.isNew, lastPlayedAt: $0.lastPlayedAt, queueOrder: $0.queueOrder,
                                       isStarred: $0.isStarred, isArchived: $0.isArchived, starredAt: $0.starredAt,
                                       skippedChapters: $0.skippedChapters.isEmpty ? nil : $0.skippedChapters)
        }
        var backup = LibraryBackup(created: .now, playbackRate: rate, shows: shows, episodes: states)
        let lists = (try? context.fetch(FetchDescriptor<Playlist>())) ?? []
        backup.playlists = lists.map {
            LibraryBackup.PlaylistBackup(name: $0.name, icon: $0.icon, isSmart: $0.isSmart, sortIndex: $0.sortIndex,
                                         episodeKeys: $0.episodeKeys, rulesJSON: $0.rulesJSON)
        }
        let marks = (try? context.fetch(FetchDescriptor<Bookmark>())) ?? []
        backup.bookmarks = marks.filter { !$0.episodeKey.hasPrefix("aux-book://") }.map {
            LibraryBackup.BookmarkBackup(episodeKey: $0.episodeKey, time: $0.time, note: $0.note, createdAt: $0.createdAt,
                                         episodeTitle: $0.episodeTitle, showTitle: $0.showTitle, quote: $0.quote)
        }
        backup.settings = SettingsBackup.export()
        backup.stats = ListeningStats.shared.data
        backup.books = BookMemory.export(context: context)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(backup)
    }

    // MARK: Automatic backups

    private static let folderKey = "auxAutoBackupFolder"
    private static let lastAutoKey = "auxLastAutoBackup"
    private static let autoPrefix = "Aux Auto Backup "
    private static let keepCount = 10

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

    func backUpNow(context: ModelContext, rate: Float) {
        guard let folder = Self.resolveFolder() else {
            autoBackupError = "The backup folder can't be found. Choose it again."
            return
        }
        guard let data = backupData(context: context, rate: rate) else {
            autoBackupError = "The backup couldn't be created."
            return
        }
        let scoped = folder.startAccessingSecurityScopedResource()
        defer { if scoped { folder.stopAccessingSecurityScopedResource() } }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HHmm"
        let stamp = formatter.string(from: Date())
        let target = folder.appendingPathComponent("\(Self.autoPrefix)\(stamp).json")

        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: target, options: .forReplacing, error: &coordinationError) { url in
            do { try data.write(to: url, options: .atomic) } catch { writeError = error }
        }
        if let problem = writeError ?? coordinationError {
            autoBackupError = "Backup failed: \(problem.localizedDescription)"
            AuxLog.error("Automatic backup failed", problem)
            return
        }

        // Keep the newest few automatic backups. Backups saved by hand are never touched.
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let autos = names.filter { $0.hasPrefix(Self.autoPrefix) && $0.hasSuffix(".json") }.sorted(by: >)
        for name in autos.dropFirst(Self.keepCount) {
            let old = folder.appendingPathComponent(name)
            NSFileCoordinator().coordinate(writingItemAt: old, options: .forDeleting, error: nil) { url in
                try? FileManager.default.removeItem(at: url)
            }
        }

        let now = Date()
        UserDefaults.standard.set(now, forKey: Self.lastAutoKey)
        lastAutoBackup = now
        autoFolderName = folder.lastPathComponent
        autoBackupError = nil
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
            if state.isStarred == true, !episode.isStarred {
                episode.isStarred = true
                episode.starredAt = state.starredAt ?? .now
            }
            if let skipped = state.skippedChapters, episode.skippedChapters.isEmpty { episode.skippedChapters = skipped }
            if state.isArchived == true, !episode.isArchived, episode.queueOrder == nil {
                episode.isArchived = true
                episode.archivedAt = .now
            }
            restored += 1
        }
        for show in backup.shows {
            guard let podcast = FeedService.existing(show.feedURL, in: context) else { continue }
            if let date = show.subscribedAt { podcast.subscribedAt = date }
            if let speed = show.customSpeed { podcast.customSpeed = speed }
            if let intro = show.skipIntro { podcast.skipIntro = intro }
            if let outro = show.skipOutro { podcast.skipOutro = outro }
            if let oldest = show.oldestFirst { podcast.oldestFirst = oldest }
            if let hide = show.hidePlayed { podcast.hidePlayed = hide }
            if let title = show.customTitle { podcast.customTitle = title }
            if let tint = show.customTintHex { podcast.customTintHex = tint }
            if let index = show.sortIndex { podcast.sortIndex = index }
            if let rating = show.rating { podcast.rating = rating }
            if let auto = show.autoDownload { podcast.autoDownload = auto }
            if let override = show.archiveOverride { podcast.archiveOverride = override }
            if let days = show.archivePlayedDays { podcast.archivePlayedDays = days }
            if let days = show.archiveUnplayedDays { podcast.archiveUnplayedDays = days }
            if let keep = show.keepLatest { podcast.keepLatest = keep }
            if let own = show.effectsOverride { podcast.effectsOverride = own }
            if let trim = show.trimLevel { podcast.trimLevel = trim }
            if let boost = show.volumeBoost { podcast.volumeBoost = boost }
            if let ads = show.adMode { podcast.adMode = ads }
            if let queue = show.autoQueue { podcast.autoQueue = queue }
        }
        // Playlists and bookmarks: add what isn't already here, matched by name and by spot.
        let existingLists = (try? context.fetch(FetchDescriptor<Playlist>())) ?? []
        for saved in backup.playlists ?? [] where !existingLists.contains(where: { $0.name == saved.name }) {
            let list = Playlist(name: saved.name, isSmart: saved.isSmart)
            list.icon = saved.icon
            list.sortIndex = saved.sortIndex
            list.episodeKeys = saved.episodeKeys
            list.rulesJSON = saved.rulesJSON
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
            context.insert(mark)
        }
        let books = BookMemory.restore(backup.books ?? [], context: context)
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

        failures = first.failed + second.failed
        status = "Restored \(first.added) show\(first.added == 1 ? "" : "s") and progress on \(restored) episode\(restored == 1 ? "" : "s")" +
            (failures.isEmpty ? "." : ". \(failures.count) feed\(failures.count == 1 ? "" : "s") couldn't be loaded.")
        if books.waiting > 0 {
            status? += " Add your \(books.waiting == 1 ? "audiobook" : "\(books.waiting) audiobooks") again from Files to pick up where you left off."
        }
        busy = false
    }
}
