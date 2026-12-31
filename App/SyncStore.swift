import CryptoKit
import Foundation
import SwiftData
import UIKit

/// One thing that syncs: a show, an episode's place, a playlist and so on.
struct SyncItem: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable, CaseIterable {
        case show, art, episode, queue, playlist, bookmark, book, stats, settings, device
    }

    var id: String
    var kind: Kind
    var payload: Data
    var modified: Date
    /// For `art`: the picture's file name in the Artwork folder.
    var file: String?

    var fingerprint: String {
        SHA256.hash(data: payload + Data((file ?? "").utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
    }

    /// CloudKit names can't be long or odd, so they're the kind plus a hash.
    static func id(_ kind: Kind, _ name: String) -> String {
        kind.rawValue + "-" + SHA256.hash(data: Data(name.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

/// What to sync, from the switches in Settings.
struct SyncGroups: Equatable, Sendable {
    var library = true, position = true, upNext = true, bookmarks = true, extras = true

    static let keys = (library: "auxSyncLibrary", position: "auxSyncPosition", upNext: "auxSyncUpNext", bookmarks: "auxSyncBookmarks", extras: "auxSyncExtras")

    static var current: SyncGroups {
        func on(_ key: String) -> Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        return SyncGroups(library: on(keys.library), position: on(keys.position), upNext: on(keys.upNext), bookmarks: on(keys.bookmarks), extras: on(keys.extras))
    }

    func includes(_ kind: SyncItem.Kind) -> Bool {
        switch kind {
        case .show, .art, .playlist: library
        case .episode, .book: position
        case .queue: upNext
        case .bookmark: bookmarks
        case .stats, .settings: extras
        case .device: true
        }
    }
}

/// What this device last agreed on with iCloud. Comparing the library with it shows what changed here,
/// so nothing in the app has to remember to report a change.
struct SyncLedger: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        var fingerprint: String
        var modified: Date
    }

    var entries: [String: Entry] = [:]

    struct Changes: Equatable {
        var save: [String] = []
        var delete: [String] = []
        var isEmpty: Bool { save.isEmpty && delete.isEmpty }
    }

    /// Compares what's here now with the ledger, and brings the ledger up to date.
    /// `holding` are left for later, like the episode that's playing.
    mutating func update(with items: [String: SyncItem], groups: SyncGroups, holding: Set<String> = [], now: Date = Date()) -> Changes {
        var changes = Changes()
        for (id, item) in items where !holding.contains(id) && groups.includes(item.kind) {
            let print = item.fingerprint
            if entries[id]?.fingerprint != print {
                entries[id] = Entry(fingerprint: print, modified: now)
                changes.save.append(id)
            }
        }
        // Only things you can delete on purpose get deleted elsewhere. An episode that's merely missing here isn't.
        let deletable: [SyncItem.Kind] = [.playlist, .bookmark]
        let gone = entries.keys.filter { id in
            guard items[id] == nil, let kind = SyncItem.Kind(rawValue: String(id.prefix { $0 != "-" })) else { return false }
            return deletable.contains(kind) && groups.includes(kind)
        }
        for id in gone { entries[id] = nil }
        changes.delete = gone.sorted()
        changes.save.sort()
        return changes
    }
}

/// Reads the library into items, off the main thread.
@ModelActor
actor SyncReader {
    struct Queue: Codable { var keys: [String] }
    struct Stats: Codable { var device: String; var days: [String: DayStats]; var titles: [String: String] }

    /// Episodes already in the ledger stay in, so clearing a star or a position travels too.
    func read(known: Set<String>, device: String, stats: StatsData, settings: Data?) -> [String: SyncItem] {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        var items: [String: SyncItem] = [:]
        func add(_ kind: SyncItem.Kind, _ name: String, _ value: some Encodable, file: String? = nil) {
            guard let payload = try? encoder.encode(value) else { return }
            let id = SyncItem.id(kind, name)
            items[id] = SyncItem(id: id, kind: kind, payload: payload, modified: .now, file: file)
        }

        let podcasts = (try? modelContext.fetch(FetchDescriptor<Podcast>())) ?? []
        let lists = (try? modelContext.fetch(FetchDescriptor<Playlist>())) ?? []
        let marks = (try? modelContext.fetch(FetchDescriptor<Bookmark>())) ?? []
        var episodes = (try? modelContext.fetch(FetchDescriptor<Episode>(predicate: #Predicate {
            $0.isPlayed || $0.position > 1 || $0.lastPlayedAt != nil || $0.queueOrder != nil || $0.isStarred || $0.isArchived
        }))) ?? []
        var have = Set(episodes.map(\.key))
        let named = Array(Set(lists.flatMap(\.episodeKeys) + marks.map(\.episodeKey)).subtracting(have))
        for start in stride(from: 0, to: named.count, by: 200) {
            let keys = Array(named[start..<min(start + 200, named.count)])
            episodes += ((try? modelContext.fetch(FetchDescriptor<Episode>(predicate: #Predicate { keys.contains($0.key) }))) ?? [])
                .filter { have.insert($0.key).inserted }
        }
        // Untouched now, but touched before.
        let missing = known.filter { $0.hasPrefix("episode-") }.subtracting(episodes.map { SyncItem.id(.episode, $0.key) })
        if !missing.isEmpty {
            let everything = (try? modelContext.fetch(FetchDescriptor<Episode>())) ?? []
            for episode in everything where !have.contains(episode.key) && missing.contains(SyncItem.id(.episode, episode.key)) {
                have.insert(episode.key)
                episodes.append(episode)
            }
        }

        let used = Set(episodes.map(\.feedURL))
        for show in podcasts where !show.isAudiobook {
            guard show.isSubscribed || show.rating != 0 || used.contains(show.feedURL) || known.contains(SyncItem.id(.show, show.feedURL)) else { continue }
            add(.show, show.feedURL, LibraryBackup.Show(show))
            if let file = show.customArtworkFile { add(.art, show.feedURL, show.feedURL, file: file) }
        }
        for episode in episodes where !episode.isBook { add(.episode, episode.key, LibraryBackup.EpisodeState(syncing: episode)) }
        add(.queue, "queue", Queue(keys: episodes.filter { $0.queueOrder != nil && !$0.isBook }
            .sorted { ($0.queueOrder ?? 0) < ($1.queueOrder ?? 0) }.map(\.key)))
        for list in lists { add(.playlist, list.id, PlaylistState(list)) }
        for mark in marks where !mark.episodeKey.hasPrefix("aux-book://") { add(.bookmark, mark.id, BookmarkState(mark)) }
        for state in BookMemory.export(context: modelContext) { add(.book, state.syncName, state) }
        if !stats.days.isEmpty { add(.stats, device, Stats(device: device, days: stats.days, titles: stats.titles)) }
        if let settings { add(.settings, "settings", settings) }
        return items
    }
}

struct PlaylistState: Codable {
    var id: String
    var list: LibraryBackup.PlaylistBackup
    init(_ playlist: Playlist) {
        id = playlist.id
        list = .init(name: playlist.name, icon: playlist.icon, isSmart: playlist.isSmart, sortIndex: playlist.sortIndex,
                     episodeKeys: playlist.episodeKeys, rulesJSON: playlist.rulesJSON, colorHex: playlist.colorHex, createdAt: playlist.createdAt)
    }
}

struct BookmarkState: Codable {
    var id: String
    var mark: LibraryBackup.BookmarkBackup
    init(_ bookmark: Bookmark) {
        id = bookmark.id
        mark = .init(episodeKey: bookmark.episodeKey, time: bookmark.time, note: bookmark.note, createdAt: bookmark.createdAt,
                     episodeTitle: bookmark.episodeTitle, showTitle: bookmark.showTitle, quote: bookmark.quote, wantsQuote: bookmark.wantsQuote)
    }
}

extension BookState {
    /// The same on every device: books are added from files, so they have no shared address.
    var syncName: String { title.lowercased() + "|\(Int(duration.isFinite ? duration / 5 : 0))" }
}

extension LibraryBackup.EpisodeState {
    /// Only what should be the same everywhere. What's downloaded, and what counts as new, is up to each device.
    init(syncing episode: Episode) {
        self.init(feedURL: episode.feedURL, guid: episode.guid, position: episode.position.rounded(), isPlayed: episode.isPlayed, isNew: false,
                  lastPlayedAt: episode.lastPlayedAt, queueOrder: nil, isStarred: episode.isStarred, isArchived: episode.isArchived,
                  starredAt: episode.starredAt, skippedChapters: episode.skippedChapters, title: episode.title, pubDate: episode.pubDate,
                  duration: nil, audioURL: episode.audioURL, artworkURL: episode.artworkURL, link: episode.link, notAds: episode.notAds,
                  keepOutOfArchive: episode.keepOutOfArchive, skipAutoDownload: nil, wasDownloaded: nil)
    }
}

// MARK: Taking in changes from elsewhere

@MainActor
enum SyncApplier {
    /// Puts items from another device into the library. Shows come first so their episodes have somewhere to go.
    /// Returns followed shows whose feeds still have to be read.
    static func apply(_ items: [SyncItem], deleted: [String] = [], context: ModelContext, engine: PlayerEngine?, groups: SyncGroups) -> [String] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        decoder.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        func values<T: Decodable>(_ kind: SyncItem.Kind, _ type: T.Type) -> [T] {
            items.filter { $0.kind == kind && groups.includes(kind) }.compactMap { try? decoder.decode(T.self, from: $0.payload) }
        }
        var unread: [String] = []

        for state in values(.show, LibraryBackup.Show.self) {
            let show = FeedService.existing(state.feedURL, in: context) ?? {
                let new = Podcast(feedURL: state.feedURL)
                context.insert(new)
                new.title = state.title
                new.author = state.author ?? ""
                new.artworkURL = state.artworkURL
                new.category = state.category ?? ""
                return new
            }()
            state.write(to: show)
            if show.isSubscribed, show.lastRefreshed == nil { unread.append(show.feedURL) }
        }
        for item in items where item.kind == .art && groups.includes(.art) {
            guard let feed = try? decoder.decode(String.self, from: item.payload), let file = item.file,
                  let show = FeedService.existing(feed, in: context) else { continue }
            if let old = show.customArtworkFile, old != file { try? FileManager.default.removeItem(at: ArtworkFiles.directory.appendingPathComponent(old)) }
            show.customArtworkFile = file
        }

        let episodes = values(.episode, LibraryBackup.EpisodeState.self)
        for start in stride(from: 0, to: episodes.count, by: 200) {
            let states = episodes[start..<min(start + 200, episodes.count)]
            let keys = states.map(\.key)
            let found = Dictionary(((try? context.fetch(FetchDescriptor<Episode>(predicate: #Predicate { keys.contains($0.key) }))) ?? []).map { ($0.key, $0) },
                                   uniquingKeysWith: { a, _ in a })
            for state in states {
                guard let episode = found[state.key] ?? FeedService.existing(state.feedURL, in: context)
                    .flatMap({ LibraryTransfer.revive(state, in: $0, context: context) }) else { continue }
                write(state, to: episode, engine: engine)
            }
        }

        if let queue = values(.queue, SyncReader.Queue.self).last {
            for episode in AuxLibrary.upNext(in: context) where !episode.isBook { episode.queueOrder = nil }
            for (index, key) in queue.keys.enumerated() where engine?.current?.key != key {
                AuxLibrary.episode(key, in: context)?.queueOrder = index + 1
            }
        }

        let lists = (try? context.fetch(FetchDescriptor<Playlist>())) ?? []
        for state in values(.playlist, PlaylistState.self) {
            let list = lists.first { $0.id == state.id } ?? {
                let new = Playlist(name: state.list.name, isSmart: state.list.isSmart)
                new.id = state.id
                context.insert(new)
                return new
            }()
            list.name = state.list.name
            list.icon = state.list.icon
            list.isSmart = state.list.isSmart
            list.sortIndex = state.list.sortIndex
            list.episodeKeys = state.list.episodeKeys
            list.rulesJSON = state.list.rulesJSON
            if let color = state.list.colorHex { list.colorHex = color }
            if let date = state.list.createdAt { list.createdAt = date }
        }
        let marks = (try? context.fetch(FetchDescriptor<Bookmark>())) ?? []
        for state in values(.bookmark, BookmarkState.self) {
            let mark = marks.first { $0.id == state.id } ?? {
                let new = Bookmark(episodeKey: state.mark.episodeKey, time: state.mark.time)
                new.id = state.id
                context.insert(new)
                return new
            }()
            mark.note = state.mark.note
            mark.quote = state.mark.quote ?? ""
            mark.wantsQuote = state.mark.wantsQuote ?? true
            mark.time = state.mark.time
            mark.createdAt = state.mark.createdAt
            mark.episodeTitle = state.mark.episodeTitle
            mark.showTitle = state.mark.showTitle
        }
        let books = values(.book, BookState.self)
        if !books.isEmpty { _ = BookMemory.restore(books, context: context) }
        for stats in values(.stats, SyncReader.Stats.self) { ListeningStats.shared.receive(stats.days, titles: stats.titles, from: stats.device) }
        if let settings = values(.settings, Data.self).last {
            SettingsBackup.restore(settings)
            Appearance.shared.reload()
            engine?.applySkipSettings()
            engine?.applyRemoteSettings()
            engine?.applyEffects()
        }

        let goneLists = Set(deleted.filter { $0.hasPrefix("playlist-") }), goneMarks = Set(deleted.filter { $0.hasPrefix("bookmark-") })
        if groups.library { for list in lists where goneLists.contains(SyncItem.id(.playlist, list.id)) { context.delete(list) } }
        if groups.bookmarks { for mark in marks where goneMarks.contains(SyncItem.id(.bookmark, mark.id)) { context.delete(mark) } }
        try? context.save()
        return unread
    }

    private static func write(_ state: LibraryBackup.EpisodeState, to episode: Episode, engine: PlayerEngine?) {
        let current = engine?.isCurrent(episode) == true
        // Never move the place in something you're listening to right now.
        if !(current && engine?.isPlaying == true) {
            let position = state.position.isFinite ? state.position : 0
            episode.isPlayed = state.isPlayed
            episode.lastPlayedAt = state.lastPlayedAt
            if current, abs(episode.position - position) > 2 { engine?.seek(to: position) }
            episode.position = position
            if state.isPlayed { episode.isNew = false }
        }
        episode.isStarred = state.isStarred ?? false
        episode.starredAt = state.starredAt
        episode.skippedChapters = state.skippedChapters ?? ""
        episode.keepOutOfArchive = state.keepOutOfArchive ?? false
        episode.notAds = state.notAds ?? ""
        let archived = state.isArchived ?? false
        if archived != episode.isArchived {
            episode.isArchived = archived
            episode.archivedAt = archived ? .now : nil
        }
    }
}
