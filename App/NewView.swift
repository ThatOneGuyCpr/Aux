import SwiftData
import SwiftUI

enum NewFilter: String, CaseIterable, Identifiable {
    case new = "New"
    case unplayed = "Unplayed"
    case downloaded = "Downloaded"
    case upNext = "Up Next"
    case starred = "Starred"
    case history = "History"
    case bookmarks = "Bookmarks"

    var id: Self { self }
}

struct NewView: View {
    @Environment(\.modelContext) private var context
    @Environment(Router.self) private var router
    @Query(sort: \Playlist.sortIndex) private var playlists: [Playlist]
    /// A built-in filter's name, or "pl:" plus a playlist's id.
    #if DEBUG
    @State private var selection = (RunMode.screen == "downloads" ? NewFilter.downloaded : RunMode.screen == "upnext" ? .upNext : .new).rawValue
    #else
    @State private var selection = NewFilter.new.rawValue
    #endif
    @State private var creating = false

    private var selectedPlaylist: Playlist? {
        guard selection.hasPrefix("pl:") else { return nil }
        let id = String(selection.dropFirst(3))
        return playlists.first { $0.id == id }
    }

    var body: some View {
        Group {
            if let playlist = selectedPlaylist {
                PlaylistFeed(playlist: playlist, chips: chips)
                    .id(playlist.id)
            } else {
                switch NewFilter(rawValue: selection) ?? .new {
                case .new: EpisodeFeed(filter: .new, chips: chips)
                case .unplayed: EpisodeFeed(filter: .unplayed, chips: chips)
                case .downloaded: EpisodeFeed(filter: .downloaded, chips: chips)
                case .starred: EpisodeFeed(filter: .starred, chips: chips)
                case .history: EpisodeFeed(filter: .history, chips: chips)
                case .upNext: UpNextList(chips: chips)
                case .bookmarks: BookmarksList(chips: chips)
                }
            }
        }
        .navigationTitle(selectedPlaylist?.name ?? "New")
        .refreshable { await FeedService.refreshAll(context: context) }
        .sheet(isPresented: $creating) {
            PlaylistEditor(playlist: nil) { created in selection = "pl:" + created.id }
        }
        .onChange(of: router.newFilter, initial: true) { _, wanted in
            guard let wanted else { return }
            selection = wanted.rawValue
            router.newFilter = nil
        }
        .onChange(of: playlists.map(\.id)) { _, ids in
            if selection.hasPrefix("pl:"), !ids.contains(String(selection.dropFirst(3))) { selection = NewFilter.new.rawValue }
        }
    }

    private var chips: some View {
        ScrollViewReader { proxy in
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(NewFilter.allCases) { option in
                    chip(option.rawValue, id: option.rawValue, icon: nil)
                }
                ForEach(playlists) { playlist in
                    chip(playlist.name, id: "pl:" + playlist.id, icon: playlist.icon)
                }
                Button {
                    creating = true
                } label: {
                    Image(systemName: "plus")
                        .font(.subheadline.weight(.bold))
                        .frame(width: 34, height: 34)
                        .background(Circle().strokeBorder(Color.primary.opacity(0.3), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("New playlist")
            }
        }
        .contentMargins(.horizontal, 18, for: .scrollContent)
        // Each filter has its own list, so bring the chosen one back into view.
        .onAppear { if selection != NewFilter.new.rawValue { proxy.scrollTo(selection, anchor: .center) } }
        }
        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 8, trailing: 0))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }

    private func chip(_ title: String, id: String, icon: String?) -> some View {
        let on = selection == id
        return Button {
            withAnimation(.snappy) { selection = id }
        } label: {
            HStack(spacing: 5) {
                if let icon { Image(systemName: icon).font(.caption.weight(.bold)) }
                Text(title).lineLimit(1)
            }
        }
        .font(.subheadline.weight(on ? .bold : .semibold))
        .padding(.horizontal, 14)
        .frame(height: 34)
        .background(Capsule().fill(on ? Color.primary : Color.primary.opacity(0.12)))
        .foregroundStyle(on ? Color.auxBackground : Color.primary)
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
        .id(id)
    }
}

/// New, Unplayed and Downloaded, grouped into Today, This Week and Earlier.
private struct EpisodeFeed<Chips: View>: View {
    @Environment(PlayerEngine.self) private var engine
    let filter: NewFilter
    let chips: Chips
    @Query private var episodes: [Episode]
    @State private var selection = EpisodeSelection()

    init(filter: NewFilter, chips: Chips) {
        self.filter = filter
        self.chips = chips
        switch filter {
        case .new:
            var descriptor = FetchDescriptor<Episode>(predicate: #Predicate { $0.isNew && !$0.isPlayed && !$0.isArchived },
                                                      sortBy: [SortDescriptor(\.pubDate, order: .reverse)])
            descriptor.fetchLimit = 400
            _episodes = Query(descriptor)
        case .unplayed:
            let cutoff = Calendar.current.date(byAdding: .day, value: -45, to: .now) ?? .distantPast
            var descriptor = FetchDescriptor<Episode>(predicate: #Predicate { !$0.isPlayed && !$0.isArchived && $0.pubDate > cutoff },
                                                      sortBy: [SortDescriptor(\.pubDate, order: .reverse)])
            descriptor.fetchLimit = 400
            _episodes = Query(descriptor)
        case .starred:
            _episodes = Query(filter: #Predicate<Episode> { $0.isStarred }, sort: \Episode.pubDate, order: .reverse)
        case .history:
            var descriptor = FetchDescriptor<Episode>(predicate: #Predicate { $0.lastPlayedAt != nil },
                                                      sortBy: [SortDescriptor(\.lastPlayedAt, order: .reverse)])
            descriptor.fetchLimit = 300
            _episodes = Query(descriptor)
        default:
            _episodes = Query(filter: #Predicate<Episode> { $0.localFileName != nil }, sort: \Episode.pubDate, order: .reverse)
        }
    }

    private var visible: [Episode] {
        switch filter {
        case .new, .unplayed: return episodes.filter { $0.podcast?.isSubscribed == true }
        default: return episodes
        }
    }

    private func groups(_ visible: [Episode]) -> [(String, [Episode])] {
        let calendar = Calendar.current
        let weekAgo = calendar.date(byAdding: .day, value: -7, to: .now) ?? .now
        if filter == .starred { return visible.isEmpty ? [] : [("Starred", visible)] }
        var today: [Episode] = [], week: [Episode] = [], earlier: [Episode] = []
        for episode in visible {
            // History groups by when you listened; everything else by release date.
            let date = filter == .history ? (episode.lastPlayedAt ?? .distantPast) : episode.pubDate
            if calendar.isDateInToday(date) { today.append(episode) }
            else if date > weekAgo { week.append(episode) }
            else { earlier.append(episode) }
        }
        return [("Today", today), ("This Week", week), ("Earlier", earlier)].filter { !$0.1.isEmpty }
    }

    var body: some View {
        // Worked out once per update rather than once for the empty check and again for the sections.
        let visible = self.visible
        List {
            chips
            if filter == .downloaded { DownloadQueueSection() }
            if visible.isEmpty {
                empty
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
            ForEach(groups(visible), id: \.0) { title, items in
                Section {
                    ForEach(items) { episode in
                        EpisodeRow(episode: episode, showsPodcast: true)
                            .listRowInsets(EdgeInsets(top: 0, leading: 18, bottom: 0, trailing: 18))
                            .listRowBackground(Color.clear)
                            .episodeSwipeActions(episode)
                    }
                } header: {
                    Text(title.uppercased())
                        .font(.footnote.weight(.bold))
                        .tracking(0.6)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.auxBackground)
        .episodeSelection(selection, all: visible)
        #if DEBUG
        .task {
            guard RunMode.screen == "select" else { return }
            try? await Task.sleep(for: .seconds(1))
            selection.begin(with: visible.first)
            if visible.count > 2 { selection.toggle(visible[2]) }
        }
        #endif
        .toolbar {
            if !visible.isEmpty, !selection.active {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Select Episodes", systemImage: "checklist") { selection.begin() }
                }
            }
        }
    }

    @ViewBuilder private var empty: some View {
        switch filter {
        case .new:
            ContentUnavailableView("You're Caught Up", systemImage: "checkmark.circle",
                                   description: Text("New episodes from shows you follow appear here."))
        case .unplayed:
            ContentUnavailableView("Nothing Unplayed", systemImage: "play.circle",
                                   description: Text("Unplayed episodes from the last few weeks appear here."))
        case .starred:
            ContentUnavailableView("No Starred Episodes", systemImage: "star",
                                   description: Text("Long-press any episode and choose Star to keep it here."))
        case .history:
            ContentUnavailableView("Nothing Played Yet", systemImage: "clock.arrow.circlepath",
                                   description: Text("Episodes you play show up here, most recent first."))
        default:
            ContentUnavailableView("No Downloads", systemImage: "arrow.down.circle",
                                   description: Text("Downloaded episodes play without a connection."))
        }
    }
}

private struct UpNextList<Chips: View>: View {
    @Environment(PlayerEngine.self) private var engine
    let chips: Chips
    @Query(filter: #Predicate<Episode> { $0.queueOrder != nil }) private var queued: [Episode]

    private var ordered: [Episode] {
        queued.sorted { ($0.queueOrder ?? 0) < ($1.queueOrder ?? 0) }
    }

    var body: some View {
        List {
            chips
            if ordered.isEmpty {
                ContentUnavailableView("Up Next Is Empty", systemImage: "list.bullet",
                                       description: Text("Long-press any episode and choose Add to Up Next. It plays after the current episode."))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
            if let total = QueueTime.line(ordered, engine: engine) {
                Text(total).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                    .listRowInsets(EdgeInsets(top: 0, leading: 18, bottom: 0, trailing: 18))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
            ForEach(ordered) { episode in
                EpisodeRow(episode: episode, showsPodcast: true)
                    .listRowInsets(EdgeInsets(top: 0, leading: 18, bottom: 0, trailing: 18))
                    .listRowBackground(Color.clear)
                    .episodeSwipeActions(episode)
            }
            .onMove { source, destination in engine.moveQueue(ordered, from: source, to: destination) }
            .onDelete { offsets in
                let items = ordered
                for index in offsets { Undoable.removeFromQueue(items[index], engine: engine) }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.auxBackground)
        .toolbar {
            if !ordered.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Clear") { Undoable.clearQueue(engine: engine) }
                }
            }
        }
    }
}
