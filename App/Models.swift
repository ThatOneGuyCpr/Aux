import Foundation
import SwiftData

@Model
final class Podcast {
    @Attribute(.unique) var feedURL: String
    var title: String = ""
    var author: String = ""
    var summary: String = ""
    var artworkURL: String?
    var category: String = ""
    var link: String?
    var storeID: Int?
    var isSubscribed: Bool = false
    var subscribedAt: Date?
    var lastRefreshed: Date?
    var latestEpisodeDate: Date?
    var cadence: String = ""
    var episodeCount: Int = 0
    var etag: String?
    var lastModified: String?

    // Per-show settings
    var customSpeed: Float?
    var skipIntro: Int = 0
    var skipOutro: Int = 0
    var oldestFirst: Bool = false
    var hidePlayed: Bool = false

    // Per-show look
    var customTitle: String?
    var customArtworkFile: String?
    var customTintHex: Int?
    var sortIndex: Int = 0

    /// 1 liked, -1 disliked, 0 neither. Feeds recommendations.
    var rating: Int = 0
    var isAudiobook: Bool = false

    // Library rules (0.6)
    var autoDownload: Bool = false
    /// When off, the app-wide archive settings apply.
    var archiveOverride: Bool = false
    var archivePlayedDays: Int = -1
    var archiveUnplayedDays: Int = -1
    var keepLatest: Int = 0

    // Audio effects (0.7). When off, the app-wide effects apply.
    var effectsOverride: Bool = false
    var trimLevel: Int = 0
    var volumeBoost: Bool = false

    /// Feeds this show recommends in its podroll, one per line.
    var podrollURLs: String = ""
    /// AdMode raw value, or -1 to follow the app setting.
    var adMode: Int = -1

    // Audiobooks (0.10).
    var narrator: String = ""
    var seriesName: String = ""
    /// Position in the series; 0 when unknown. A Double so 2.5 novellas fit.
    var seriesIndex: Double = 0
    /// Finish-by goal.
    var goalDate: Date?
    /// Fingerprint of the feed as last read.
    var feedHash: String = ""
    /// Where new episodes go in Up Next on their own: 0 nowhere, 1 the bottom, 2 the top.
    var autoQueue: Int = 0
    /// New episode notifications: 1 on, 0 off, -1 whatever Settings says.
    var notify: Int = -1

    @Relationship(deleteRule: .cascade, inverse: \Episode.podcast)
    var episodes: [Episode] = []

    init(feedURL: String) {
        self.feedURL = feedURL
    }

    var displayTitle: String {
        if let customTitle, !customTitle.trimmingCharacters(in: .whitespaces).isEmpty { return customTitle }
        return title
    }

    /// Your own artwork when you've set one, else the feed's.
    var displayArtwork: String? {
        if let customArtworkFile {
            return ArtworkFiles.directory.appendingPathComponent(customArtworkFile).absoluteString
        }
        // Book covers are saved as full paths, and the app's folder can move when it's reinstalled.
        // Only the file name is trusted.
        if let artworkURL, artworkURL.hasPrefix("file:"), let url = URL(string: artworkURL) {
            return ArtworkFiles.directory.appendingPathComponent(url.lastPathComponent).absoluteString
        }
        return artworkURL
    }

    /// Episodes not yet played that came out in the last 30 days.
    var recentUnplayedCount: Int {
        let cutoff = Date().addingTimeInterval(-30 * 86_400)
        return episodes.reduce(0) { $0 + (!$1.isPlayed && $1.pubDate > cutoff ? 1 : 0) }
    }

    var newCount: Int {
        episodes.reduce(0) { $0 + ($1.isNew && !$1.isPlayed ? 1 : 0) }
    }

    /// "Weekly · 214 episodes"
    var cadenceLine: String {
        let count = "\(episodeCount) episode\(episodeCount == 1 ? "" : "s")"
        return cadence.isEmpty ? count : "\(cadence) · \(count)"
    }
}

@Model
final class Episode {
    @Attribute(.unique) var key: String
    var feedURL: String = ""
    var guid: String = ""
    var title: String = ""
    var summary: String = ""
    var pubDate: Date = Date.distantPast
    var duration: Double = 0
    var audioURL: String = ""
    var artworkURL: String?
    var chaptersURL: String?
    var transcriptURL: String?
    var transcriptType: String?
    var link: String?

    var position: Double = 0
    var isPlayed: Bool = false
    var isNew: Bool = false
    var lastPlayedAt: Date?
    var queueOrder: Int?
    var localFileName: String?
    var isStarred: Bool = false
    var starredAt: Date?
    var notesHTML: String = ""
    /// Audiobooks: the book's audio files, relative to the Books folder, one per line.
    var bookFiles: String = ""
    var isArchived: Bool = false
    var archivedAt: Date?
    /// Start times (whole seconds) of chapters to skip, comma separated.
    var skippedChapters: String = ""
    /// A transcript (the feed's or one made on the phone) is saved for search, chapters and ads.
    var hasLocalTranscript: Bool = false
    /// You removed this download (or the storage limit did), so auto-download doesn't fetch it again.
    var skipAutoDownload: Bool = false
    /// You brought this back from the archive, so the archive rules leave it alone.
    var keepOutOfArchive: Bool = false
    /// Stretches you said aren't ads, as "start-end" in seconds, comma separated.
    var notAds: String = ""

    var podcast: Podcast?

    init(key: String) {
        self.key = key
    }
}

@Model
final class Playlist {
    @Attribute(.unique) var id: String
    var name: String = ""
    var icon: String = "music.note.list"
    var colorHex: Int = 0xFA2D48
    var isSmart: Bool = false
    var createdAt: Date = Date()
    var sortIndex: Int = 0
    /// Manual playlists: episode keys in play order.
    var episodeKeys: [String] = []
    /// Smart playlists: the rules, as JSON.
    var rulesJSON: String = ""

    init(name: String, isSmart: Bool) {
        id = UUID().uuidString
        self.name = name
        self.isSmart = isSmart
    }

    var rules: PlaylistRules {
        get {
            guard let data = rulesJSON.data(using: .utf8), let decoded = try? JSONDecoder().decode(PlaylistRules.self, from: data) else {
                return PlaylistRules()
            }
            return decoded
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) { rulesJSON = String(decoding: data, as: UTF8.self) }
        }
    }
}

struct PlaylistRules: Codable, Equatable {
    enum Status: String, Codable, CaseIterable, Identifiable {
        case unplayed, inProgress, played, any
        var id: Self { self }
        var label: String {
            switch self {
            case .unplayed: "Unplayed"
            case .inProgress: "In Progress"
            case .played: "Played"
            case .any: "Any"
            }
        }
    }

    enum Sort: String, Codable, CaseIterable, Identifiable {
        case newest, oldest, shortest, longest
        var id: Self { self }
        var label: String { rawValue.capitalized + " First" }
    }

    /// Empty means every followed show.
    var feedURLs: [String] = []
    var status: Status = .unplayed
    var downloadedOnly = false
    var starredOnly = false
    /// 0 means any time.
    var releasedWithinDays = 0
    var minMinutes = 0
    /// 0 means no limit.
    var maxMinutes = 0
    var sort: Sort = .newest
    var limit = 100
}

@Model
final class Bookmark {
    @Attribute(.unique) var id: String
    var episodeKey: String = ""
    var time: Double = 0
    var note: String = ""
    /// The words being said, from the transcript.
    var quote: String = ""
    /// Fill the quote in when a transcript turns up. Off once you've cleared it yourself.
    var wantsQuote: Bool = true
    var createdAt: Date = Date()
    var episodeTitle: String = ""
    var showTitle: String = ""

    init(episodeKey: String, time: Double) {
        id = UUID().uuidString
        self.episodeKey = episodeKey
        self.time = time
    }
}

extension Episode {
    /// Custom show artwork wins over episode artwork, so a show you restyled looks the same everywhere.
    var artwork: String? {
        if podcast?.customArtworkFile != nil { return podcast?.displayArtwork }
        return artworkURL ?? podcast?.displayArtwork
    }
    var showTitle: String { podcast?.displayTitle ?? "" }
    var isBook: Bool { !bookFiles.isEmpty }
    var bookFileURLs: [URL] {
        bookFiles.split(separator: "\n").map { BookFiles.directory.appendingPathComponent(String($0)) }
    }
    var localURL: URL? {
        if isBook { return bookFileURLs.first }
        return localFileName.map { DownloadPaths.directory.appendingPathComponent($0) }
    }
    var isDownloaded: Bool { localFileName != nil && !isBook }
    var inQueue: Bool { queueOrder != nil }
    var hasProgress: Bool { position > 1 && !isPlayed }
    var remaining: Double { max(duration - position, 0) }
    var streamURL: URL? { localURL ?? URL(string: audioURL) }
}

enum ArtworkFiles {
    static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Artwork", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }
}

enum BookFiles {
    static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Books", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }
}

enum DownloadPaths {
    static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Downloads", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }
}
