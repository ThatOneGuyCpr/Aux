import SwiftData
import SwiftUI
import UIKit

/// The pieces of the running app that things outside its window need: CarPlay, Siri, widgets, background work and the watch.
/// iOS can start Aux for any of those without ever showing a screen, so none of them can count on RootView.
@MainActor
enum AuxCore {
    private(set) static var container: ModelContainer!
    private(set) static var engine: PlayerEngine!
    private(set) static var downloads: DownloadManager!

    static var context: ModelContext { container.mainContext }

    static func set(container: ModelContainer, engine: PlayerEngine, downloads: DownloadManager) {
        self.container = container
        self.engine = engine
        self.downloads = downloads
    }

    /// Plays a set of episodes in order, ahead of whatever is in Up Next. There's no asking "replace or add?" by voice or
    /// while driving, so nothing gets thrown away.
    static func play(_ episodes: [Episode]) {
        guard let first = episodes.first else { return }
        for episode in episodes.dropFirst().reversed() { engine.playNext(episode) }
        engine.play(first)
    }

    /// What "play this show" means: the one you're partway through, else the next one for its order.
    static func next(in show: Podcast) -> Episode? {
        if show.isAudiobook { return show.episodes.first }
        let open = show.episodes.filter { !$0.isArchived && !$0.isPlayed }
        if let started = open.filter(\.hasProgress).max(by: { ($0.lastPlayedAt ?? .distantPast) < ($1.lastPlayedAt ?? .distantPast) }),
           (started.lastPlayedAt ?? .distantPast).timeIntervalSinceNow > -14 * 86_400 { return started }
        if show.oldestFirst { return open.min { $0.pubDate < $1.pubDate } }
        return open.max { $0.pubDate < $1.pubDate } ?? show.episodes.max { $0.pubDate < $1.pubDate }
    }
}
