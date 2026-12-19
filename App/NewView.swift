import SwiftData
import SwiftUI

enum NewFilter: String, CaseIterable, Identifiable {
    case new = "New"
    case unplayed = "Unplayed"
    case downloaded = "Downloaded"
    case upNext = "Up next"
    case starred = "Starred"
    case history = "History"

    var id: Self { self }
}

struct NewView: View {
    @Environment(\.modelContext) private var context
    @State private var filter: NewFilter = .new

    var body: some View {
        Group {
            switch filter {
            case .new: EpisodeFeed(filter: .new, chips: chips)
            case .unplayed: EpisodeFeed(filter: .unplayed, chips: chips)
            case .downloaded: EpisodeFeed(filter: .downloaded, chips: chips)
            case .starred: EpisodeFeed(filter: .starred, chips: chips)
            case .history: EpisodeFeed(filter: .history, chips: chips)
            case .upNext: UpNextList(chips: chips)
            }
        }
        .navigationTitle("New")
        .refreshable { await FeedService.refreshAll(context: context) }
    }

    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(NewFilter.allCases) { option in
                    Button(option.rawValue) {
                        withAnimation(.snappy) { filter = option }
                    }
                    .font(.subheadline.weight(filter == option ? .bold : .semibold))
                    .padding(.horizontal, 14)
                    .frame(height: 34)
                    .background(Capsule().fill(filter == option ? Color.white : Color.white.opacity(0.12)))
                    .foregroundStyle(filter == option ? Color.black : Color.white)
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(filter == option ? .isSelected : [])
                }
            }
        }
        .listRowInsets(EdgeInsets(top: 4, leading: 18, bottom: 8, trailing: 18))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }
}

/// New, Unplayed and Downloaded, grouped into Today, This Week and Earlier.
private struct EpisodeFeed<Chips: View>: View {
    @Environment(PlayerEngine.self) private var engine
    let filter: NewFilter
    let chips: Chips
    @Query private var episodes: [Episode]

    init(filter: NewFilter, chips: Chips) {
        self.filter = filter
        self.chips = chips
        switch filter {
        case .new:
            _episodes = Query(filter: #Predicate<Episode> { $0.isNew && !$0.isPlayed }, sort: \Episode.pubDate, order: .reverse)
        case .unplayed:
            let cutoff = Calendar.current.date(byAdding: .day, value: -45, to: .now) ?? .distantPast
            _episodes = Query(filter: #Predicate<Episode> { !$0.isPlayed && $0.pubDate > cutoff }, sort: \Episode.pubDate, order: .reverse)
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

    private var groups: [(String, [Episode])] {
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
        List {
            chips
            if visible.isEmpty {
                empty
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
            ForEach(groups, id: \.0) { title, items in
                Section {
                    ForEach(items) { episode in
                        EpisodeRow(episode: episode, showsPodcast: true)
                            .listRowInsets(EdgeInsets(top: 0, leading: 18, bottom: 0, trailing: 18))
                            .listRowBackground(Color.clear)
                            .swipeActions(edge: .leading) {
                                Button(episode.isPlayed ? "Unplayed" : "Played", systemImage: "checkmark") {
                                    episode.isPlayed ? engine.markUnplayed(episode) : engine.markPlayed(episode)
                                }
                                .tint(.green)
                            }
                            .swipeActions(edge: .trailing) {
                                if episode.inQueue {
                                    Button("Remove", systemImage: "minus.circle") { engine.removeFromQueue(episode) }
                                        .tint(.gray)
                                } else if !engine.isCurrent(episode) {
                                    Button("Up Next", systemImage: "text.badge.plus") { engine.addToQueue(episode) }
                                        .tint(Color.auxRed)
                                }
                            }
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
        .background(Color.black)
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
            ForEach(ordered) { episode in
                EpisodeRow(episode: episode, showsPodcast: true)
                    .listRowInsets(EdgeInsets(top: 0, leading: 18, bottom: 0, trailing: 18))
                    .listRowBackground(Color.clear)
            }
            .onMove { source, destination in engine.moveQueue(ordered, from: source, to: destination) }
            .onDelete { offsets in
                let items = ordered
                for index in offsets { engine.removeFromQueue(items[index]) }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.black)
        .toolbar {
            if !ordered.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Clear") { engine.clearQueue() }
                }
            }
        }
    }
}
