import Foundation
import SwiftData

// MARK: Settings

/// Every Aux setting, as one block for a backup.
enum SettingsBackup {
    /// Tied to this phone or this install, or private: never backed up.
    private static let skipped: Set<String> = [
        "auxAutoBackupFolder", "auxLastAutoBackup", "auxCategoryArt", "auxLastRefreshAll", "auxFeedBackfillVersion",
        "auxNotesBackfilled", "auxFollowedLiked", "aux.speechAuthAsked", "aux.pendingDownloads", "aux.crashedLastTime", "aux.pausedAt",
        "auxSyncOn", "auxSyncDeviceID",
    ]

    static func export(from defaults: UserDefaults = .standard) -> Data? {
        let values = defaults.dictionaryRepresentation().filter { key, _ in isPortable(key) }
        return try? PropertyListSerialization.data(fromPropertyList: values, format: .binary, options: 0)
    }

    static func restore(_ data: Data, to defaults: UserDefaults = .standard) {
        guard let values = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return }
        for (key, value) in values where isPortable(key) { defaults.set(value, forKey: key) }
    }

    static func isPortable(_ key: String) -> Bool {
        // The Podcast Index key belongs to your account with them, so it stays out of a file you might share.
        key.hasPrefix("aux") && !skipped.contains(key) && !key.hasPrefix("aux.podcastindex")
    }
}

// MARK: Audiobooks

/// Everything about a book except its audio.
struct BookState: Codable, Sendable {
    struct Mark: Codable, Sendable {
        var time: Double
        var note: String
        var createdAt: Date
        // Added in 0.14.
        var quote: String?
        var wantsQuote: Bool?
    }

    var feedURL: String
    var title: String
    var author: String
    var narrator: String
    var summary: String
    var seriesName: String
    var seriesIndex: Double
    var goalDate: Date?
    var customTitle: String?
    var customSpeed: Float?
    var customTintHex: Int?
    var duration: Double
    var fileNames: [String]
    var position: Double
    var isPlayed: Bool
    var isStarred: Bool
    var lastPlayedAt: Date?
    var skippedChapters: String
    var marks: [Mark]
    // Added in 0.14.
    var effectsOverride: Bool?
    var trimLevel: Int?
    var volumeBoost: Bool?
    var customArtwork: Bool?
    /// Only while a book waits for its audio: its cover.
    var cover: Data?

    /// The same book added again: same files, or same title and length.
    func matches(title other: String, duration length: Double, fileNames names: [String]) -> Bool {
        let sameLength = abs(duration - length) < 3
        if sameLength, fileNames.count == names.count, fileNames == names { return true }
        return sameLength && title.localizedCaseInsensitiveCompare(other) == .orderedSame
    }
}

enum BookMemory {
    private static var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("waitingbooks.json")
    }

    /// Books from a backup whose audio hasn't been added back yet.
    static func waiting() -> [BookState] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([BookState].self, from: data)) ?? []
    }

    private static func save(_ books: [BookState]) {
        guard !books.isEmpty else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try? encoder.encode(books).write(to: url, options: .atomic)
    }

    static func export(context: ModelContext) -> [BookState] {
        let books = (try? context.fetch(FetchDescriptor<Podcast>(predicate: #Predicate { $0.isAudiobook }))) ?? []
        let states = books.compactMap { state(of: $0, context: context) }
        // Still waiting for their audio, so the next backup has to carry them too.
        return states + waiting().filter { old in !states.contains { $0.feedURL == old.feedURL } }.map {
            var state = $0
            state.cover = nil
            return state
        }
    }

    static func waitingCovers() -> [String: Data] {
        Dictionary(waiting().compactMap { state in state.cover.map { (state.feedURL, $0) } }, uniquingKeysWith: { a, _ in a })
    }

    private static func names(_ episode: Episode) -> [String] {
        episode.bookFiles.split(separator: "\n").map { String($0.split(separator: "/").last ?? "") }
    }

    private static func state(of book: Podcast, context: ModelContext) -> BookState? {
        guard let episode = book.episodes.first else { return nil }
        let key = episode.key
        let marks = (try? context.fetch(FetchDescriptor<Bookmark>(predicate: #Predicate { $0.episodeKey == key }))) ?? []
        return BookState(feedURL: book.feedURL, title: book.title, author: book.author, narrator: book.narrator, summary: book.summary,
                         seriesName: book.seriesName, seriesIndex: book.seriesIndex, goalDate: book.goalDate,
                         customTitle: book.customTitle, customSpeed: book.customSpeed, customTintHex: book.customTintHex,
                         duration: episode.duration, fileNames: names(episode), position: episode.position,
                         isPlayed: episode.isPlayed, isStarred: episode.isStarred, lastPlayedAt: episode.lastPlayedAt,
                         skippedChapters: episode.skippedChapters,
                         marks: marks.map { .init(time: $0.time, note: $0.note, createdAt: $0.createdAt, quote: $0.quote,
                                                  wantsQuote: $0.wantsQuote) },
                         effectsOverride: book.effectsOverride, trimLevel: book.trimLevel, volumeBoost: book.volumeBoost,
                         customArtwork: book.customArtworkFile != nil)
    }

    /// Puts progress and notes back on books already here, and keeps the rest until their audio is added.
    @MainActor static func restore(_ saved: [BookState], covers: [String: Data] = [:], context: ModelContext) -> (restored: Int, waiting: Int) {
        let books = (try? context.fetch(FetchDescriptor<Podcast>(predicate: #Predicate { $0.isAudiobook }))) ?? []
        var left: [BookState] = []
        let states = saved.map { state in
            var state = state
            state.cover = covers[state.feedURL]
            return state
        }
        for state in states {
            let match = books.first { $0.feedURL == state.feedURL } ?? books.first { book in
                guard let episode = book.episodes.first else { return false }
                return state.matches(title: book.title, duration: episode.duration, fileNames: names(episode))
            }
            if let match { apply(state, to: match, context: context) } else { left.append(state) }
        }
        let others = waiting().filter { old in !states.contains { $0.feedURL == old.feedURL } }
        save(others + left)
        return (states.count - left.count, left.count)
    }

    /// Called when a book is added: picks up where a backup left off, if this is one of the books it remembers.
    @MainActor static func claim(_ book: Podcast, context: ModelContext) {
        guard let episode = book.episodes.first else { return }
        var states = waiting()
        guard let index = states.firstIndex(where: {
            $0.matches(title: book.title, duration: episode.duration, fileNames: names(episode))
        }) else { return }
        let state = states.remove(at: index)
        apply(state, to: book, context: context)
        save(states)
    }

    @MainActor private static func apply(_ state: BookState, to book: Podcast, context: ModelContext) {
        guard let episode = book.episodes.first else { return }
        if book.author.isEmpty { book.author = state.author }
        if book.narrator.isEmpty { book.narrator = state.narrator }
        if book.summary.isEmpty { book.summary = state.summary }
        if book.seriesName.isEmpty {
            book.seriesName = state.seriesName
            book.seriesIndex = state.seriesIndex
        }
        book.goalDate = book.goalDate ?? state.goalDate
        book.customTitle = book.customTitle ?? state.customTitle
        book.customSpeed = book.customSpeed ?? state.customSpeed
        book.customTintHex = book.customTintHex ?? state.customTintHex
        if state.effectsOverride == true, !book.effectsOverride {
            book.effectsOverride = true
            book.trimLevel = state.trimLevel ?? 0
            book.volumeBoost = state.volumeBoost ?? false
        }
        if let cover = state.cover, book.customArtworkFile == nil {
            // Your own picture goes back as yours. A looked-up cover only fills in for a book whose files have none.
            if state.customArtwork == true {
                book.customArtworkFile = BackupPicture.save(cover)
            } else if book.artworkURL == nil, let name = BackupPicture.save(cover) {
                book.artworkURL = ArtworkFiles.directory.appendingPathComponent(name).absoluteString
            }
        }
        // Whichever side was listened to more recently.
        if (episode.lastPlayedAt ?? .distantPast) <= (state.lastPlayedAt ?? .distantPast) {
            episode.position = state.position
            episode.isPlayed = state.isPlayed
            episode.lastPlayedAt = state.lastPlayedAt
        }
        if state.isStarred { episode.isStarred = true }
        if episode.skippedChapters.isEmpty { episode.skippedChapters = state.skippedChapters }
        let key = episode.key
        let existing = (try? context.fetch(FetchDescriptor<Bookmark>(predicate: #Predicate { $0.episodeKey == key }))) ?? []
        for mark in state.marks where !existing.contains(where: { abs($0.time - mark.time) < 1 }) {
            let bookmark = Bookmark(episodeKey: key, time: mark.time)
            bookmark.note = mark.note
            bookmark.createdAt = mark.createdAt
            bookmark.quote = mark.quote ?? ""
            bookmark.wantsQuote = mark.wantsQuote ?? true
            bookmark.episodeTitle = episode.title
            bookmark.showTitle = book.displayTitle
            context.insert(bookmark)
        }
    }
}
