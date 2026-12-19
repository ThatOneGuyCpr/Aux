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

    var podcast: Podcast?

    init(key: String) {
        self.key = key
    }
}

extension Episode {
    /// Custom show artwork wins over episode artwork, so a show you restyled looks the same everywhere.
    var artwork: String? {
        if podcast?.customArtworkFile != nil { return podcast?.displayArtwork }
        return artworkURL ?? podcast?.artworkURL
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
