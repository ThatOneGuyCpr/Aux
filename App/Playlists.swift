import SwiftData
import SwiftUI

// MARK: Playlist feed

/// A playlist's episodes in the New tab, with Play All and Shuffle.
struct PlaylistFeed<Chips: View>: View {
    @Environment(\.modelContext) private var context
    @Environment(PlayerEngine.self) private var engine
    let playlist: Playlist
    let chips: Chips

    @State private var episodes: [Episode] = []
    @State private var editing = false
    @State private var askQueue = false

    var body: some View {
        List {
            chips
            HStack(spacing: 10) {
                Button {
                    if engine.queue().isEmpty { engine.playAll(episodes, replacingQueue: true) } else { askQueue = true }
                } label: {
                    Label("Play All", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                .disabled(episodes.isEmpty)
                Button {
                    engine.shuffle(episodes)
                } label: {
                    Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity)
                }
                .disabled(episodes.isEmpty)
                Button {
                    editing = true
                } label: {
                    Image(systemName: playlist.isSmart ? "slider.horizontal.3" : "pencil")
                        .frame(width: 22)
                }
                .accessibilityLabel("Edit playlist")
            }
            .font(.subheadline.weight(.bold))
            .buttonStyle(.bordered)
            .listRowInsets(EdgeInsets(top: 0, leading: 18, bottom: 6, trailing: 18))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)

            if episodes.isEmpty {
                ContentUnavailableView(
                    playlist.isSmart ? "Nothing Matches Yet" : "Empty Playlist",
                    systemImage: playlist.icon,
                    description: Text(playlist.isSmart
                                      ? "Episodes that fit this playlist's rules show up here as they arrive. Tap the sliders to change the rules."
                                      : "Long-press any episode and choose Add to Playlist."))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } else {
                Text("\(episodes.count) episode\(episodes.count == 1 ? "" : "s") · \(formatLength(episodes.reduce(0) { $0 + max($1.duration - $1.position, 0) }))")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .listRowInsets(EdgeInsets(top: 0, leading: 18, bottom: 0, trailing: 18))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }

            ForEach(episodes) { episode in
                EpisodeRow(episode: episode, showsPodcast: true)
                    .listRowInsets(EdgeInsets(top: 0, leading: 18, bottom: 0, trailing: 18))
                    .listRowBackground(Color.clear)
                    .episodeSwipeActions(episode)
            }
            .onMove(perform: playlist.isSmart ? nil : move)
            .onDelete(perform: playlist.isSmart ? nil : remove)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.auxBackground)
        .task(id: playlist.rulesJSON + playlist.episodeKeys.joined()) { reload() }
        .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)) { _ in reload() }
        .sheet(isPresented: $editing) { PlaylistEditor(playlist: playlist) { _ in reload() } }
        .confirmationDialog("Up Next already has episodes", isPresented: $askQueue, titleVisibility: .visible) {
            Button("Replace Up Next") { engine.playAll(episodes, replacingQueue: true) }
            Button("Add After Up Next") { engine.playAll(episodes, replacingQueue: false) }
        }
    }

    private func reload() {
        episodes = Library.episodes(for: playlist, context: context)
    }

    private func move(_ source: IndexSet, _ destination: Int) {
        var keys = episodes.map(\.key)
        keys.move(fromOffsets: source, toOffset: destination)
        playlist.episodeKeys = keys
        episodes.move(fromOffsets: source, toOffset: destination)
    }

    private func remove(_ offsets: IndexSet) {
        let keys = offsets.map { episodes[$0].key }
        playlist.episodeKeys.removeAll { keys.contains($0) }
        episodes.remove(atOffsets: offsets)
    }
}

// MARK: Editor

struct PlaylistEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    let playlist: Playlist?
    var onSave: (Playlist) -> Void

    @State private var name: String
    @State private var icon: String
    @State private var isSmart: Bool
    @State private var rules: PlaylistRules
    @State private var confirmDelete = false

    private static let icons = ["music.note.list", "star.fill", "bolt.fill", "newspaper.fill", "sportscourt.fill",
                                "theatermasks.fill", "car.fill", "figure.walk", "moon.fill", "cup.and.saucer.fill",
                                "headphones", "flame.fill"]

    init(playlist: Playlist?, onSave: @escaping (Playlist) -> Void) {
        self.playlist = playlist
        self.onSave = onSave
        _name = State(initialValue: playlist?.name ?? "")
        _icon = State(initialValue: playlist?.icon ?? "music.note.list")
        _isSmart = State(initialValue: playlist?.isSmart ?? true)
        _rules = State(initialValue: playlist?.rules ?? PlaylistRules())
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 40), spacing: 10)], spacing: 10) {
                        ForEach(Self.icons, id: \.self) { symbol in
                            Button {
                                icon = symbol
                            } label: {
                                Image(systemName: symbol)
                                    .font(.body.weight(.semibold))
                                    .frame(width: 40, height: 40)
                                    .background(Circle().fill(icon == symbol ? Color.auxRed : Color.primary.opacity(0.08)))
                                    .foregroundStyle(icon == symbol ? Color.white : Color.primary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(symbol)
                            .accessibilityAddTraits(icon == symbol ? .isSelected : [])
                        }
                    }
                    .padding(.vertical, 4)
                }

                if playlist == nil {
                    Section {
                        Picker("Type", selection: $isSmart) {
                            Text("Smart").tag(true)
                            Text("Manual").tag(false)
                        }
                        .pickerStyle(.segmented)
                    } footer: {
                        Text(isSmart ? "Smart playlists fill themselves from the rules below and stay up to date."
                                     : "Manual playlists hold the episodes you add, in the order you choose.")
                    }
                }

                if isSmart {
                    Section("Shows") {
                        NavigationLink {
                            ShowPicker(selection: $rules.feedURLs)
                        } label: {
                            LabeledContent("Include", value: rules.feedURLs.isEmpty ? "All Followed Shows" : "\(rules.feedURLs.count) Shows")
                        }
                    }
                    Section("Episodes") {
                        Picker("Status", selection: $rules.status) {
                            ForEach(PlaylistRules.Status.allCases) { Text($0.label).tag($0) }
                        }
                        Picker("Released", selection: $rules.releasedWithinDays) {
                            Text("Any Time").tag(0)
                            Text("Last 24 Hours").tag(1)
                            Text("Last 3 Days").tag(3)
                            Text("Last Week").tag(7)
                            Text("Last 2 Weeks").tag(14)
                            Text("Last Month").tag(30)
                        }
                        Toggle("Downloaded Only", isOn: $rules.downloadedOnly)
                        Toggle("Starred Only", isOn: $rules.starredOnly)
                    }
                    Section("Length") {
                        Picker("At Least", selection: $rules.minMinutes) {
                            Text("Any").tag(0)
                            ForEach([5, 10, 20, 30, 45, 60], id: \.self) { Text("\($0) min").tag($0) }
                        }
                        Picker("At Most", selection: $rules.maxMinutes) {
                            Text("Any").tag(0)
                            ForEach([15, 20, 30, 45, 60, 90, 120], id: \.self) { Text("\($0) min").tag($0) }
                        }
                    }
                    Section("Order") {
                        Picker("Sort", selection: $rules.sort) {
                            ForEach(PlaylistRules.Sort.allCases) { Text($0.label).tag($0) }
                        }
                        Picker("Limit", selection: $rules.limit) {
                            ForEach([10, 25, 50, 100, 250], id: \.self) { Text("\($0) Episodes").tag($0) }
                        }
                    }
                }

                if playlist != nil {
                    Section {
                        Button("Delete Playlist", role: .destructive) { confirmDelete = true }
                    }
                }
            }
            .navigationTitle(playlist == nil ? "New Playlist" : "Edit Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .confirmationDialog("Delete \(name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete Playlist", role: .destructive) {
                    if let playlist { context.delete(playlist) }
                    try? context.save()
                    dismiss()
                }
            } message: {
                Text("The episodes stay in your library.")
            }
        }
    }

    private func save() {
        let target: Playlist
        if let playlist {
            target = playlist
        } else {
            target = Playlist(name: name, isSmart: isSmart)
            let count = (try? context.fetchCount(FetchDescriptor<Playlist>())) ?? 0
            target.sortIndex = count
            context.insert(target)
        }
        target.name = name.trimmingCharacters(in: .whitespaces)
        target.icon = icon
        if target.isSmart { target.rules = rules }
        try? context.save()
        onSave(target)
        dismiss()
    }
}

private struct ShowPicker: View {
    @Binding var selection: [String]
    @Query(filter: #Predicate<Podcast> { $0.isSubscribed }, sort: \Podcast.title) private var shows: [Podcast]

    var body: some View {
        List {
            Section {
                Button {
                    selection = []
                } label: {
                    HStack {
                        Text("All Followed Shows").foregroundStyle(.primary)
                        Spacer()
                        if selection.isEmpty { Image(systemName: "checkmark").foregroundStyle(Color.auxRed) }
                    }
                }
            } footer: {
                Text("Or pick just the shows you want.")
            }
            Section {
                ForEach(shows) { show in
                    Button {
                        if let index = selection.firstIndex(of: show.feedURL) {
                            selection.remove(at: index)
                        } else {
                            selection.append(show.feedURL)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            ArtworkView(url: show.displayArtwork, cornerRadius: 6).frame(width: 36, height: 36)
                            Text(show.displayTitle).foregroundStyle(.primary).lineLimit(1)
                            Spacer()
                            if selection.contains(show.feedURL) { Image(systemName: "checkmark").foregroundStyle(Color.auxRed) }
                        }
                    }
                }
            }
        }
        .navigationTitle("Shows")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: Bookmarks

struct BookmarksList<Chips: View>: View {
    @Environment(\.modelContext) private var context
    @Environment(PlayerEngine.self) private var engine
    let chips: Chips
    @Query(sort: \Bookmark.createdAt, order: .reverse) private var bookmarks: [Bookmark]
    @State private var editing: Bookmark?
    @State private var draft = ""

    var body: some View {
        List {
            chips
            if bookmarks.isEmpty {
                ContentUnavailableView("No Bookmarks", systemImage: "bookmark",
                                       description: Text("Save a moment from Now Playing's ••• menu or its Bookmark button, with a note if you like."))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
            ForEach(bookmarks) { mark in
                Button {
                    engine.open(mark)
                } label: {
                    BookmarkRow(bookmark: mark, showsEpisode: true)
                }
                .buttonStyle(.plain)
                .listRowInsets(EdgeInsets(top: 8, leading: 18, bottom: 8, trailing: 18))
                .listRowBackground(Color.clear)
                .contextMenu {
                    Button("Edit Note", systemImage: "pencil") { draft = mark.note; editing = mark }
                    Button("Delete", systemImage: "trash", role: .destructive) { context.delete(mark) }
                }
            }
            .onDelete { offsets in
                for index in offsets { context.delete(bookmarks[index]) }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Color.auxBackground)
        .alert("Edit Note", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
            TextField("Note", text: $draft)
            Button("Save") { editing?.note = draft; editing = nil }
            Button("Cancel", role: .cancel) { editing = nil }
        }
    }
}

struct BookmarkRow: View {
    let bookmark: Bookmark
    var showsEpisode = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "bookmark.fill")
                .foregroundStyle(Color.auxRed)
                .frame(width: 22)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                if showsEpisode {
                    Text(bookmark.episodeTitle).font(.subheadline.weight(.semibold)).lineLimit(2)
                }
                Text(showsEpisode ? "\(bookmark.showTitle) · \(formatClock(bookmark.time))" : formatClock(bookmark.time))
                    .font(showsEpisode ? .caption : .subheadline.weight(.semibold).monospacedDigit())
                    .foregroundStyle(showsEpisode ? .secondary : .primary)
                if !bookmark.note.isEmpty {
                    Text(bookmark.note).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}

/// An episode's or book's own bookmarks, for its page.
struct EpisodeBookmarks: View {
    @Environment(\.modelContext) private var context
    @Environment(PlayerEngine.self) private var engine
    let episode: Episode
    @Query private var bookmarks: [Bookmark]
    @State private var editing: Bookmark?
    @State private var draft = ""

    init(episode: Episode) {
        self.episode = episode
        let key = episode.key
        _bookmarks = Query(filter: #Predicate<Bookmark> { $0.episodeKey == key }, sort: \Bookmark.time)
    }

    var body: some View {
        if !bookmarks.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Bookmarks").font(.title3.weight(.bold))
                ForEach(bookmarks) { mark in
                    Button {
                        engine.play(episode, at: mark.time)
                    } label: {
                        BookmarkRow(bookmark: mark)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button(mark.note.isEmpty ? "Add Note" : "Edit Note", systemImage: "square.and.pencil") {
                            draft = mark.note
                            editing = mark
                        }
                        Button("Delete", systemImage: "trash", role: .destructive) { context.delete(mark) }
                    }
                }
            }
            .alert("Note at \(formatClock(editing?.time ?? 0))", isPresented: Binding(
                get: { editing != nil }, set: { if !$0 { editing = nil } }
            )) {
                TextField("A quote, a thought", text: $draft, axis: .vertical)
                Button("Save") {
                    editing?.note = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                    try? context.save()
                    editing = nil
                }
                Button("Cancel", role: .cancel) { editing = nil }
            }
        }
    }
}
