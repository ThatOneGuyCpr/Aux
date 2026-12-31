import SwiftData
import SwiftUI

struct BrowseView: View {
    @Environment(Router.self) private var router
    @Environment(\.modelContext) private var context
    @State private var top: [StoreShow] = []
    @State private var error: String?
    @State private var showingAdd = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                ForYouSection()

                if let featured = top.first {
                    NavigationLink(value: Route.store(featured)) {
                        FeaturedCard(show: featured)
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 18)
                } else if let error {
                    ContentUnavailableView {
                        Label("Store Unavailable", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(error)
                    } actions: {
                        Button("Try Again") { Task { await load() } }
                    }
                } else {
                    RoundedRectangle(cornerRadius: 18).fill(Color.auxSurface)
                        .frame(height: 196)
                        .overlay(ProgressView())
                        .padding(.horizontal, 18)
                }

                if top.count > 1 {
                    VStack(alignment: .leading, spacing: 12) {
                        NavigationLink(value: Route.topShows) {
                            SectionHeader(title: "Top Shows", showsChevron: true)
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 18)

                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .top, spacing: 12) {
                                ForEach(top.dropFirst().prefix(20)) { show in
                                    NavigationLink(value: Route.store(show)) {
                                        StoreTile(show: show)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 18)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    SectionHeader(title: "Categories")
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                        ForEach(StoreCategory.all) { category in
                            NavigationLink(value: Route.category(category)) {
                                CategoryTile(category: category)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 18)
            }
            .padding(.bottom, 24)
        }
        .background(Color.auxBackground)
        .navigationTitle("Browse")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Add a Show by RSS Link", systemImage: "dot.radiowaves.up.forward") { showingAdd = true }
            }
        }
        .sheet(isPresented: $showingAdd) {
            AddFeedSheet { podcast in router.open(podcast) }
        }
        .task { if top.isEmpty { await load() } }
        .refreshable {
            Task { await Recommender.shared.refresh(context: context) }
            await load()
        }
    }

    private func load() async {
        do {
            top = try await StoreAPI.topShows()
            error = nil
        } catch {
            if top.isEmpty { self.error = error.localizedDescription }
        }
    }
}

/// A colored tile with the category's top artwork fanned in the corner.
private struct CategoryTile: View {
    let category: StoreCategory
    private var art: [String] { CategoryArt.shared.artwork[category.id] ?? [] }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: 14).fill(category.color.gradient)
            ZStack {
                if art.count > 1 {
                    ArtworkView(url: art[1], cornerRadius: 8)
                        .frame(width: 62, height: 62)
                        .rotationEffect(.degrees(-6))
                        .offset(x: -30, y: 8)
                        .opacity(0.9)
                }
                if let first = art.first {
                    ArtworkView(url: first, cornerRadius: 8)
                        .frame(width: 70, height: 70)
                        .rotationEffect(.degrees(14))
                        .shadow(color: .black.opacity(0.35), radius: 6, y: 3)
                } else {
                    Image(systemName: category.icon)
                        .font(.system(size: 40, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.35))
                        .rotationEffect(.degrees(12))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .offset(x: 14, y: -6)
            .accessibilityHidden(true)

            Text(category.name)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .shadow(color: .black.opacity(0.3), radius: 3)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: 120, alignment: .leading)
        }
        .frame(height: 96)
        .clipShape(.rect(cornerRadius: 14))
        .task { await CategoryArt.shared.load(category) }
    }
}

private struct FeaturedCard: View {
    let show: StoreShow
    @State private var tint = Color(white: 0.16)

    var body: some View {
        HStack(alignment: .bottom, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("FEATURED · TOP SHOW").font(.caption2.weight(.heavy)).tracking(1).opacity(0.8)
                Spacer(minLength: 0)
                Text(show.name).font(.title2.weight(.heavy)).lineLimit(3)
                Text([show.artist, show.genre].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.subheadline.weight(.medium)).opacity(0.85).lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ArtworkView(url: show.artworkURL, cornerRadius: 12)
                .frame(width: 140, height: 140)
                .shadow(color: .black.opacity(0.4), radius: 12, y: 6)
        }
        .foregroundStyle(.white)
        .padding(18)
        .frame(height: 196)
        .background(RoundedRectangle(cornerRadius: 18).fill(tint.gradient))
        .task(id: show.artworkURL) {
            if let color = await ImageCache.shared.tint(show.artworkURL) { tint = color }
        }
    }
}

struct StoreTile: View {
    let show: StoreShow

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ArtworkView(url: show.artworkURL, cornerRadius: 12)
                .frame(width: 148, height: 148)
            VStack(alignment: .leading, spacing: 1) {
                Text(show.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(show.genre ?? show.artist).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(width: 148)
    }
}

/// Full top chart or one category's chart.
struct StoreListView: View {
    enum Source: Hashable {
        case top
        case category(StoreCategory)
    }

    let title: String
    let source: Source
    @State private var shows: [StoreShow] = []
    @State private var error: String?

    var body: some View {
        List {
            if shows.isEmpty, error == nil {
                HStack { Spacer(); ProgressView(); Spacer() }.listRowBackground(Color.clear)
            }
            if let error {
                Text(error).foregroundStyle(.secondary).listRowBackground(Color.clear)
            }
            ForEach(Array(shows.enumerated()), id: \.element.id) { index, show in
                NavigationLink(value: Route.store(show)) {
                    StoreRow(show: show, rank: index + 1)
                }
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.auxBackground)
        .navigationTitle(title)
        .task { if shows.isEmpty { await load() } }
        .refreshable { await load() }
    }

    private func load() async {
        do {
            switch source {
            case .top: shows = try await StoreAPI.topShows()
            case .category(let category): shows = try await StoreAPI.topShows(in: category)
            }
            error = shows.isEmpty ? "Nothing here right now." : nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct StoreRow: View {
    let show: StoreShow
    var rank: Int?

    var body: some View {
        HStack(spacing: 12) {
            if let rank {
                Text("\(rank)").font(.headline.monospacedDigit()).foregroundStyle(.secondary).frame(minWidth: 24)
            }
            ArtworkView(url: show.artworkURL, cornerRadius: 8).frame(width: 60, height: 60)
            VStack(alignment: .leading, spacing: 2) {
                Text(show.name).font(.body.weight(.semibold)).lineLimit(2)
                Text(show.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                if let genre = show.genre {
                    Text(genre).font(.caption).foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

// MARK: Search

struct SearchView: View {
    @Environment(\.modelContext) private var context
    @Environment(Router.self) private var router
    @Query(filter: #Predicate<Podcast> { $0.isSubscribed }) private var followed: [Podcast]

    @State private var query = ""
    @State private var results: [StoreShow] = []
    /// Podcast Index results that Apple's directory didn't have.
    @State private var indexResults: [StoreShow] = []
    @State private var episodeMatches: [Episode] = []
    @State private var transcriptHits: [TranscriptHit] = []
    @State private var searching = false
    @State private var error: String?
    @State private var addingFeed = false
    @State private var addError: String?

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var looksLikeFeed: Bool {
        let lower = trimmed.lowercased()
        return !lower.contains(" ") && (lower.hasPrefix("http") || lower.hasPrefix("feed:") || lower.contains(".xml")
                                        || lower.contains("/feed") || lower.contains("rss"))
    }

    private var localMatches: [Podcast] {
        guard !trimmed.isEmpty else { return [] }
        return followed.filter { $0.displayTitle.localizedCaseInsensitiveContains(trimmed) || $0.title.localizedCaseInsensitiveContains(trimmed) || $0.author.localizedCaseInsensitiveContains(trimmed) }
    }

    var body: some View {
        List {
            if looksLikeFeed {
                Section {
                    Button {
                        addFeed()
                    } label: {
                        HStack {
                            Label("Add Feed from This Link", systemImage: "dot.radiowaves.up.forward")
                            if addingFeed { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(addingFeed)
                    if let addError { Text(addError).font(.footnote).foregroundStyle(.red) }
                }
            }
            if !localMatches.isEmpty {
                Section("Your Shows") {
                    ForEach(localMatches) { podcast in
                        NavigationLink(value: Route.podcast(podcast)) {
                            HStack(spacing: 12) {
                                ArtworkView(url: podcast.displayArtwork, cornerRadius: 8).frame(width: 52, height: 52)
                                VStack(alignment: .leading) {
                                    Text(podcast.displayTitle).font(.body.weight(.semibold)).lineLimit(1)
                                    Text(podcast.author).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                        }
                    }
                }
            }
            if !episodeMatches.isEmpty {
                Section("Episodes in Your Library") {
                    ForEach(episodeMatches) { episode in
                        EpisodeRow(episode: episode, showsPodcast: true)
                    }
                }
            }
            if !transcriptHits.isEmpty {
                Section {
                    ForEach(transcriptHits) { hit in
                        TranscriptHitRow(hit: hit, term: trimmed)
                    }
                } header: {
                    Text("Said in Episodes")
                } footer: {
                    Text("Searches every transcript Aux has saved. Tap one to play from that moment.")
                }
            }
            if !results.isEmpty {
                Section("Shows") {
                    ForEach(results) { show in
                        NavigationLink(value: Route.store(show)) { StoreRow(show: show) }
                    }
                }
            }
            if !indexResults.isEmpty {
                Section {
                    ForEach(indexResults) { show in
                        NavigationLink(value: Route.store(show)) { StoreRow(show: show) }
                    }
                } header: {
                    Text("More from Podcast Index")
                } footer: {
                    Text("Shows Apple's directory doesn't list.")
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Color.auxBackground)
        .overlay {
            if trimmed.isEmpty {
                ContentUnavailableView("Search Podcasts", systemImage: "magnifyingglass",
                                       description: Text("Find shows by name, or paste an RSS link to add it."))
            } else if searching && results.isEmpty {
                ProgressView()
            } else if let error, results.isEmpty, indexResults.isEmpty, localMatches.isEmpty, episodeMatches.isEmpty, transcriptHits.isEmpty, !looksLikeFeed {
                ContentUnavailableView("Search Failed", systemImage: "wifi.exclamationmark", description: Text(error))
            } else if !searching, results.isEmpty, indexResults.isEmpty, localMatches.isEmpty, episodeMatches.isEmpty, transcriptHits.isEmpty, !looksLikeFeed {
                ContentUnavailableView.search(text: trimmed)
            }
        }
        .navigationTitle("Search")
        .searchable(text: $query, prompt: "Shows, episodes and what was said")
        .autocorrectionDisabled()
        .task(id: trimmed) {
            addError = nil
            guard !trimmed.isEmpty, !looksLikeFeed else {
                results = []
                indexResults = []
                episodeMatches = []
                transcriptHits = []
                searching = false
                return
            }
            searching = true
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            episodeMatches = searchLibrary(trimmed)
            let term = trimmed
            let hits = await TranscriptSearch.shared.index.search(term)
            guard !Task.isCancelled else { return }
            transcriptHits = hits
            async let fromIndex: [StoreShow]? = PodcastIndex.isConfigured ? (try? await PodcastIndex.search(term)) : nil
            do {
                let found = try await StoreAPI.search(trimmed)
                guard !Task.isCancelled else { return }
                results = found
                error = nil
            } catch {
                guard !Task.isCancelled else { return }
                // Not the last search's shows under this search's words.
                results = []
                self.error = error.localizedDescription
            }
            let extra = await fromIndex ?? []
            guard !Task.isCancelled else { return }
            let appleTitles = Set(results.map { ($0.name + "|" + $0.artist).lowercased() })
            indexResults = extra.filter { show in
                !results.contains { PodcastIndex.sameFeed($0.feedURL, show.feedURL) || ($0.id > 0 && $0.id == show.id) }
                    && !appleTitles.contains((show.name + "|" + show.artist).lowercased())
            }
            searching = false
        }
    }

    /// Episode titles and show notes across followed shows, books and anything you've played.
    private func searchLibrary(_ text: String) -> [Episode] {
        guard text.count >= 2 else { return [] }
        var descriptor = FetchDescriptor<Episode>(
            predicate: #Predicate { $0.title.localizedStandardContains(text) || $0.summary.localizedStandardContains(text) },
            sortBy: [SortDescriptor(\.pubDate, order: .reverse)])
        descriptor.fetchLimit = 80
        let found = (try? context.fetch(descriptor)) ?? []
        return Array(found.filter { $0.podcast?.isSubscribed == true || $0.podcast?.isAudiobook == true || $0.lastPlayedAt != nil }
            .prefix(25))
    }

    private func addFeed() {
        addingFeed = true
        addError = nil
        Task {
            do {
                let podcast = try await FeedService.subscribe(trimmed, context: context)
                query = ""
                router.open(podcast)
            } catch {
                addError = error.localizedDescription
            }
            addingFeed = false
        }
    }
}

/// A line from a transcript that matches a search, with the match in bold.
private struct TranscriptHitRow: View {
    @Environment(\.modelContext) private var context
    @Environment(PlayerEngine.self) private var engine
    let hit: TranscriptHit
    let term: String

    private var episode: Episode? {
        let key = hit.key
        var descriptor = FetchDescriptor<Episode>(predicate: #Predicate { $0.key == key })
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    private var highlighted: AttributedString {
        var text = AttributedString(hit.snippet)
        if let range = text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) {
            text[range].font = .subheadline.weight(.bold)
            text[range].foregroundColor = .primary
        }
        return text
    }

    var body: some View {
        Button {
            guard let episode else { return }
            if engine.isCurrent(episode) {
                engine.seek(to: hit.time)
                if !engine.isPlaying { engine.togglePlayPause() }
            } else {
                engine.play(episode, at: hit.time)
            }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                ArtworkView(url: episode?.artwork, cornerRadius: 6).frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text(hit.episodeTitle).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(highlighted).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
                    Text("\(hit.showTitle) · \(formatClock(hit.time))")
                        .font(.caption).foregroundStyle(.tertiary).lineLimit(1)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(episode == nil)
    }
}
