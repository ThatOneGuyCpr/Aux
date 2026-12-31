import Foundation
import SwiftData
import SwiftUI

/// One short "Undo" offer at a time, shown above the tab bar. Taking another action, waiting or
/// dismissing it makes the last one final.
@MainActor
@Observable
final class UndoCenter {
    static let shared = UndoCenter()

    struct Offer: Identifiable {
        let id = UUID()
        let message: String
        /// nil for a plain note with nothing to take back.
        let undo: (() -> Void)?
        /// Runs once the offer is gone without being used (for example, actually deleting a file).
        let commit: (() -> Void)?
    }

    private(set) var offer: Offer?
    @ObservationIgnored private var timer: Task<Void, Never>?

    func offer(_ message: String, undo: @escaping () -> Void, commit: (() -> Void)? = nil) {
        finish()
        let new = Offer(message: message, undo: undo, commit: commit)
        withAnimation(.snappy) { offer = new }
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, let self, self.offer?.id == new.id else { return }
            self.finish()
        }
    }

    /// A short message in the same spot, with no Undo.
    func notify(_ message: String) {
        finish()
        let new = Offer(message: message, undo: nil, commit: nil)
        withAnimation(.snappy) { offer = new }
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self, self.offer?.id == new.id else { return }
            self.finish()
        }
    }

    func undo() {
        guard let current = offer, let undo = current.undo else { return }
        timer?.cancel()
        withAnimation(.snappy) { offer = nil }
        undo()
    }

    /// Lets the current offer go: what was done stays done.
    func finish() {
        timer?.cancel()
        guard let current = offer else { return }
        withAnimation(.snappy) { offer = nil }
        current.commit?()
    }
}

/// The undo bar. Sits above the mini player.
struct UndoBar: View {
    var edge: Edge = .bottom
    private var center: UndoCenter { .shared }

    var body: some View {
        if let offer = center.offer {
            HStack(spacing: 12) {
                Text(offer.message).font(.subheadline.weight(.medium)).lineLimit(2)
                Spacer(minLength: 8)
                if offer.undo != nil {
                    Button("Undo") { center.undo() }
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Color.auxRed)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
            .padding(.horizontal, 16)
            .transition(.move(edge: edge).combined(with: .opacity))
            .gesture(DragGesture(minimumDistance: 10).onEnded { drag in
                if edge == .top ? drag.translation.height < -10 : drag.translation.height > 10 { center.finish() }
            })
            .accessibilityElement(children: .contain)
        }
    }
}

// MARK: Undoable actions

/// What an episode looked like before an action, so it can be put back.
struct EpisodeSnapshot {
    let episode: Episode
    let isPlayed: Bool
    let isNew: Bool
    let position: Double
    let queueOrder: Int?
    let isArchived: Bool
    let archivedAt: Date?
    let keepOutOfArchive: Bool

    init(_ episode: Episode) {
        self.episode = episode
        isPlayed = episode.isPlayed
        isNew = episode.isNew
        position = episode.position
        queueOrder = episode.queueOrder
        isArchived = episode.isArchived
        archivedAt = episode.archivedAt
        keepOutOfArchive = episode.keepOutOfArchive
    }

    func restore() {
        episode.isPlayed = isPlayed
        episode.isNew = isNew
        episode.position = position
        episode.queueOrder = queueOrder
        episode.isArchived = isArchived
        episode.archivedAt = archivedAt
        episode.keepOutOfArchive = keepOutOfArchive
    }
}

/// Files waiting to be deleted until their undo offer is gone. Emptied at launch, in case Aux closed first.
enum PendingDeletes {
    static var directory: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PendingDelete", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Moves an episode's download aside. Returns a way to put it back.
    @MainActor
    static func set(aside episode: Episode) -> (restore: () -> Void, delete: () -> Void)? {
        guard !episode.isBook, let url = episode.localURL, let name = episode.localFileName else { return nil }
        let parked = directory.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: parked)
        guard (try? FileManager.default.moveItem(at: url, to: parked)) != nil else { return nil }
        episode.localFileName = nil
        return (
            restore: {
                guard (try? FileManager.default.moveItem(at: parked, to: url)) != nil else { return }
                episode.localFileName = name
            },
            delete: { try? FileManager.default.removeItem(at: parked) }
        )
    }

    static func purge() {
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor
enum Undoable {
    static func markPlayed(episodes: [Episode], engine: PlayerEngine, message: String) {
        let targets = episodes.filter { !$0.isPlayed }
        guard !targets.isEmpty else { return }
        let snapshots = targets.map(EpisodeSnapshot.init)
        for episode in targets { engine.markPlayed(episode) }
        UndoCenter.shared.offer(message) {
            for snapshot in snapshots { snapshot.restore() }
            // The player was sent back to the start, so put it back where it was too.
            if let playing = snapshots.first(where: { engine.isCurrent($0.episode) }) { engine.seek(to: playing.position) }
        }
    }

    static func markPlayed(_ episode: Episode, engine: PlayerEngine) {
        markPlayed(episodes: [episode], engine: engine, message: "Marked as played")
    }

    static func markAllPlayed(_ episodes: [Episode], engine: PlayerEngine) {
        let count = episodes.filter { !$0.isPlayed }.count
        markPlayed(episodes: episodes, engine: engine, message: "Marked \(count) episode\(count == 1 ? "" : "s") as played")
    }

    static func removeDownload(_ episode: Episode) {
        guard let aside = PendingDeletes.set(aside: episode) else { return }
        // You took it off the phone, so auto-download leaves it alone from here.
        episode.skipAutoDownload = true
        UndoCenter.shared.offer("Download removed", undo: {
            aside.restore()
            episode.skipAutoDownload = false
        }, commit: aside.delete)
    }

    static func archive(_ episode: Episode) {
        let snapshot = EpisodeSnapshot(episode)
        let aside = PendingDeletes.set(aside: episode)
        Library.archive(episode)
        UndoCenter.shared.offer("Archived", undo: {
            snapshot.restore()
            aside?.restore()
        }, commit: aside?.delete)
    }

    static func removeFromQueue(_ episode: Episode, engine: PlayerEngine) {
        guard let order = episode.queueOrder else { return }
        engine.removeFromQueue(episode)
        UndoCenter.shared.offer("Removed from Up Next") { episode.queueOrder = order }
    }

    static func clearQueue(engine: PlayerEngine) {
        let saved = engine.queue().map { ($0, $0.queueOrder) }
        guard !saved.isEmpty else { return }
        engine.clearQueue()
        UndoCenter.shared.offer("Cleared Up Next") {
            for (episode, order) in saved { episode.queueOrder = order }
        }
    }

    static func unfollow(_ podcast: Podcast) {
        let rating = podcast.rating
        let newKeys = Set(podcast.episodes.filter(\.isNew).map(\.key))
        FeedService.unfollow(podcast)
        UndoCenter.shared.offer("Unfollowed \(podcast.displayTitle)") {
            podcast.isSubscribed = true
            podcast.rating = rating
            for episode in podcast.episodes where newKeys.contains(episode.key) { episode.isNew = true }
        }
    }
}
