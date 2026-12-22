import SwiftData
import SwiftUI

/// Which episodes are ticked in a list.
@MainActor
@Observable
final class EpisodeSelection {
    private(set) var active = false
    private(set) var keys: Set<String> = []
    /// The last one tapped, for Select Everything Above or Below.
    private(set) var lastKey: String?

    func begin(with episode: Episode? = nil) {
        keys = episode.map { [$0.key] } ?? []
        lastKey = episode?.key
        withAnimation(.snappy) { active = true }
    }

    func end() {
        withAnimation(.snappy) { active = false }
        keys = []
        lastKey = nil
    }

    func contains(_ episode: Episode) -> Bool { keys.contains(episode.key) }

    func toggle(_ episode: Episode) {
        if keys.remove(episode.key) == nil { keys.insert(episode.key) }
        lastKey = episode.key
    }

    func set(_ episodes: some Sequence<Episode>) { keys = Set(episodes.map(\.key)) }
    func add(_ episodes: some Sequence<Episode>) { keys.formUnion(episodes.map(\.key)) }
}

private struct EpisodeSelectionKey: EnvironmentKey {
    static let defaultValue: EpisodeSelection? = nil
}

extension EnvironmentValues {
    var episodeSelection: EpisodeSelection? {
        get { self[EpisodeSelectionKey.self] }
        set { self[EpisodeSelectionKey.self] = newValue }
    }
}

extension View {
    /// Lets a list tick several episodes and act on them together.
    func episodeSelection(_ selection: EpisodeSelection, all: [Episode]) -> some View {
        environment(\.episodeSelection, selection)
            .toolbarVisibility(selection.active ? .hidden : .automatic, for: .tabBar)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if selection.active {
                    SelectionBar(selection: selection, all: all)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .onDisappear { if selection.active { selection.end() } }
    }
}

private struct SelectionBar: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(DownloadManager.self) private var downloads
    @Query(filter: #Predicate<Playlist> { !$0.isSmart }, sort: \Playlist.sortIndex) private var playlists: [Playlist]
    let selection: EpisodeSelection
    let all: [Episode]

    /// In list order.
    private var chosen: [Episode] { all.filter { selection.contains($0) } }

    var body: some View {
        let count = selection.keys.count
        VStack(spacing: 14) {
            HStack {
                Button(count == all.count ? "Select None" : "Select All") {
                    count == all.count ? selection.set([]) : selection.set(all)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(count == 0 ? "Tap episodes" : "\(count) selected").fontWeight(.semibold).monospacedDigit()
                    .foregroundStyle(Color.primary)
                Button("Done") { selection.end() }
                    .fontWeight(.bold)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .font(.subheadline)
            .lineLimit(1)
            .minimumScaleFactor(0.8)

            HStack(alignment: .top) {
                action("Played", "checkmark.circle") { Undoable.markAllPlayed(chosen, engine: engine) }
                action("Up Next", "text.badge.plus") { Undoable.addToQueue(chosen, engine: engine, atTop: false) }
                action("Download", "arrow.down.circle") {
                    for episode in chosen where !episode.isDownloaded { downloads.download(episode) }
                }
                action("Archive", "archivebox") { Undoable.archive(chosen) }
                Menu {
                    more
                } label: {
                    label("More", "ellipsis.circle")
                }
            }
            .disabled(count == 0)
            .opacity(count == 0 ? 0.4 : 1)
        }
        .foregroundStyle(Color.auxRed)
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background(.regularMaterial, in: .rect(cornerRadius: 24))
        .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
        .padding(.horizontal, 12)
        .padding(.bottom, 6)
        // Five buttons in a row, so very large text stops growing here.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    @ViewBuilder private var more: some View {
        Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") {
            Undoable.addToQueue(chosen, engine: engine, atTop: true)
            selection.end()
        }
        Button("Mark as Unplayed", systemImage: "circle") {
            for episode in chosen where episode.isPlayed { engine.markUnplayed(episode) }
            selection.end()
        }
        let allStarred = chosen.allSatisfy(\.isStarred)
        Button(allStarred ? "Unstar" : "Star", systemImage: allStarred ? "star.slash" : "star") {
            for episode in chosen where episode.isStarred == allStarred { engine.toggleStar(episode) }
            selection.end()
        }
        if !playlists.isEmpty {
            Menu("Add to Playlist", systemImage: "music.note.list") {
                ForEach(playlists) { playlist in
                    Button(playlist.name, systemImage: playlist.icon) {
                        playlist.episodeKeys += chosen.map(\.key).filter { !playlist.episodeKeys.contains($0) }
                        selection.end()
                    }
                }
            }
        }
        if chosen.contains(where: \.isDownloaded) {
            Button("Remove Downloads", systemImage: "trash", role: .destructive) {
                Undoable.removeDownloads(chosen)
                selection.end()
            }
        }
        if let index = all.firstIndex(where: { $0.key == selection.lastKey }) {
            Divider()
            Button("Select Everything Above", systemImage: "arrow.up.to.line") { selection.add(all[...index]) }
            Button("Select Everything Below", systemImage: "arrow.down.to.line") { selection.add(all[index...]) }
        }
    }

    private func action(_ title: String, _ icon: String, _ run: @escaping () -> Void) -> some View {
        Button {
            run()
            selection.end()
        } label: {
            label(title, icon)
        }
    }

    private func label(_ title: String, _ icon: String) -> some View {
        VStack(spacing: 5) {
            Image(systemName: icon).font(.title3).frame(height: 26)
            Text(title).font(.caption2.weight(.semibold)).foregroundStyle(Color.primary).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }
}

// MARK: Acting on several at once

extension Undoable {
    static func archive(_ episodes: [Episode]) {
        let targets = episodes.filter { !$0.isArchived && !$0.isBook }
        guard !targets.isEmpty else { return }
        let undo = targets.map { ($0, EpisodeSnapshot($0), PendingDeletes.set(aside: $0)) }
        for episode in targets { Library.archive(episode) }
        UndoCenter.shared.offer("Archived \(targets.count) episode\(targets.count == 1 ? "" : "s")", undo: {
            for (_, snapshot, aside) in undo {
                snapshot.restore()
                aside?.restore()
            }
        }, commit: { for (_, _, aside) in undo { aside?.delete() } })
    }

    static func removeDownloads(_ episodes: [Episode]) {
        let removed = episodes.compactMap { episode in PendingDeletes.set(aside: episode).map { (episode, $0) } }
        guard !removed.isEmpty else { return }
        for (episode, _) in removed { episode.skipAutoDownload = true }
        UndoCenter.shared.offer("Removed \(removed.count) download\(removed.count == 1 ? "" : "s")", undo: {
            for (episode, aside) in removed {
                aside.restore()
                episode.skipAutoDownload = false
            }
        }, commit: { for (_, aside) in removed { aside.delete() } })
    }

    /// Adds episodes to Up Next in the order given, skipping what's playing or already there.
    static func addToQueue(_ episodes: [Episode], engine: PlayerEngine, atTop: Bool) {
        let targets = episodes.filter { !engine.isCurrent($0) && !$0.isPlayed && (atTop || !$0.inQueue) }
        guard !targets.isEmpty else {
            UndoCenter.shared.notify("Nothing to add. Those are played or already in Up Next.")
            return
        }
        let before = targets.map { ($0, $0.queueOrder) }
        for episode in atTop ? targets.reversed() : targets { atTop ? engine.playNext(episode) : engine.addToQueue(episode) }
        UndoCenter.shared.offer("Added \(targets.count) to Up Next") {
            for (episode, order) in before { episode.queueOrder = order }
        }
    }
}

// MARK: Up Next length

enum QueueTime {
    /// "5 episodes · 3 hr 20 min", at the speed each one will play.
    @MainActor
    static func line(_ episodes: [Episode], engine: PlayerEngine) -> String? {
        guard !episodes.isEmpty else { return nil }
        let seconds = episodes.reduce(0.0) { total, episode in
            let usual = episode.podcast?.isAudiobook == true ? engine.bookRate : engine.globalRate
            return total + episode.remaining / Double(max(episode.podcast?.customSpeed ?? usual, 0.5))
        }
        let count = "\(episodes.count) episode\(episodes.count == 1 ? "" : "s")"
        return seconds < 60 ? count : "\(count) · \(formatLength(seconds))"
    }
}
