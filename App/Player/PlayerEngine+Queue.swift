import Foundation
import SwiftData
import SwiftUI

/// Up Next, playing a whole list, and bookmarks.
extension PlayerEngine {
    func queue() -> [Episode] {
        let items = (try? context.fetch(FetchDescriptor<Episode>(predicate: #Predicate { $0.queueOrder != nil }))) ?? []
        return items.sorted { ($0.queueOrder ?? 0) < ($1.queueOrder ?? 0) }
    }

    func addToQueue(_ episode: Episode) {
        guard !isCurrent(episode) else { return }
        let last = queue().last?.queueOrder ?? 0
        episode.queueOrder = last + 1
    }

    func playNext(_ episode: Episode) {
        guard !isCurrent(episode) else { return }
        let first = queue().first?.queueOrder ?? 1
        episode.queueOrder = first - 1
    }

    func removeFromQueue(_ episode: Episode) {
        episode.queueOrder = nil
    }

    func moveQueue(_ items: [Episode], from source: IndexSet, to destination: Int) {
        var reordered = items
        reordered.move(fromOffsets: source, toOffset: destination)
        for (index, episode) in reordered.enumerated() { episode.queueOrder = index + 1 }
    }

    func clearQueue() {
        for episode in queue() { episode.queueOrder = nil }
    }

    /// Plays the first episode and lines up the rest, either replacing Up Next or after it.
    func playAll(_ episodes: [Episode], replacingQueue: Bool) {
        guard let first = episodes.first else { return }
        if replacingQueue { clearQueue() }
        var order = (replacingQueue ? 0 : queue().last?.queueOrder) ?? 0
        for episode in episodes.dropFirst() where !isCurrent(episode) && episode.key != first.key {
            order += 1
            episode.queueOrder = order
        }
        play(first)
    }

    /// Smart shuffle: unplayed episodes only, each once, in random order.
    func shuffle(_ episodes: [Episode]) {
        let pool = episodes.filter { !$0.isPlayed }.shuffled()
        playAll(pool.isEmpty ? episodes.shuffled() : pool, replacingQueue: true)
    }

    @discardableResult
    func addBookmark(note: String, quote: String = "", at time: Double? = nil) -> Bookmark? {
        guard let current else { return nil }
        let mark = Bookmark(episodeKey: current.key, time: time ?? currentTime)
        mark.quote = quote
        mark.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        mark.episodeTitle = current.title
        mark.showTitle = current.showTitle
        context.insert(mark)
        try? context.save()
        return mark
    }

    /// Opens a bookmark: loads its episode if needed and jumps to the spot.
    func open(_ bookmark: Bookmark) {
        let key = bookmark.episodeKey
        var descriptor = FetchDescriptor<Episode>(predicate: #Predicate { $0.key == key })
        descriptor.fetchLimit = 1
        guard let episode = try? context.fetch(descriptor).first else { return }
        play(episode, at: bookmark.time)
    }
}
