import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct ShowsView: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(Router.self) private var router
    @Environment(\.modelContext) private var context
    @Environment(LibraryTransfer.self) private var transfer

    @Query(filter: #Predicate<Podcast> { $0.isSubscribed }) private var shows: [Podcast]
    @Query(filter: #Predicate<Episode> { $0.lastPlayedAt != nil && !$0.isPlayed }) private var started: [Episode]

    @State private var showingAdd = false
    @State private var showingSettings = false
    @State private var importing = false
    @State private var unfollowing: Podcast?
    @State private var reordering = false

    private var appearance: Appearance { Appearance.shared }

    private var sortedShows: [Podcast] {
        switch appearance.showsSort {
        case .latest:
            return shows.sorted { ($0.latestEpisodeDate ?? .distantPast) > ($1.latestEpisodeDate ?? .distantPast) }
        case .name:
            return shows.sorted { $0.displayTitle.localizedCaseInsensitiveCompare($1.displayTitle) == .orderedAscending }
        case .added:
            return shows.sorted { ($0.subscribedAt ?? .distantPast) > ($1.subscribedAt ?? .distantPast) }
        case .manual:
            return shows.sorted { $0.sortIndex < $1.sortIndex }
        }
    }

    private var columns: [GridItem] {
        let count = appearance.showsLayout == .smallGrid ? 3 : 2
        return Array(repeating: GridItem(.flexible(), spacing: count == 3 ? 10 : 14, alignment: .top), count: count)
    }

    private var resume: Episode? {
        started.filter { $0.position > 1 || engine.isCurrent($0) }
            .max { ($0.lastPlayedAt ?? .distantPast) < ($1.lastPlayedAt ?? .distantPast) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if transfer.status != nil {
                    HStack(alignment: .top) {
                        TransferStatus()
                        Spacer()
                        if !transfer.busy {
                            Button("Dismiss", systemImage: "xmark") { withAnimation { transfer.clearStatus() } }
                                .labelStyle(.iconOnly)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color.auxSurface))
                }
                if let resume {
                    ResumeCard(episode: resume)
                }
                if shows.isEmpty {
                    ContentUnavailableView {
                        Label("No Shows Yet", systemImage: "square.stack")
                    } description: {
                        Text("Follow shows from Browse or Search, or add any RSS feed.")
                    } actions: {
                        Button("Browse Shows") { router.tab = .browse }
                            .buttonStyle(.borderedProminent)
                        Button("Add by RSS Link") { showingAdd = true }
                        Button("Import from Another App") { importing = true }
                    }
                    .padding(.top, 60)
                } else if appearance.showsLayout == .list {
                    LazyVStack(spacing: 0) {
                        ForEach(sortedShows) { podcast in
                            NavigationLink(value: Route.podcast(podcast)) {
                                ShowListRow(podcast: podcast)
                            }
                            .buttonStyle(.plain)
                            .contextMenu { showMenu(podcast) }
                            Divider().padding(.leading, 76)
                        }
                    }
                } else {
                    LazyVGrid(columns: columns, spacing: appearance.showsLayout == .smallGrid ? 16 : 20) {
                        ForEach(sortedShows) { podcast in
                            NavigationLink(value: Route.podcast(podcast)) {
                                ShowTile(podcast: podcast, compact: appearance.showsLayout == .smallGrid)
                            }
                            .buttonStyle(.plain)
                            .contextMenu { showMenu(podcast) }
                        }
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 24)
        }
        .background(Color.auxBackground)
        .navigationTitle("Shows")
        #if DEBUG
        .onAppear { if RunMode.sheet == "settings" { showingSettings = true } }
        #endif
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Layout", selection: Binding(get: { appearance.showsLayout }, set: { appearance.showsLayout = $0 })) {
                        ForEach(ShowsLayout.allCases) { Label($0.label, systemImage: $0.icon).tag($0) }
                    }
                    Picker("Sort By", selection: Binding(get: { appearance.showsSort }, set: { appearance.showsSort = $0 })) {
                        ForEach(ShowsSort.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.menu)
                    Picker("Badges", selection: Binding(get: { appearance.badgeStyle }, set: { appearance.badgeStyle = $0 })) {
                        ForEach(BadgeStyle.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.menu)
                    if appearance.showsSort == .manual {
                        Button("Reorder Shows", systemImage: "arrow.up.arrow.down") { reordering = true }
                    }
                } label: {
                    Label("View Options", systemImage: appearance.showsLayout.icon)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Add by RSS Link", systemImage: "dot.radiowaves.up.forward") { showingAdd = true }
                    Button("Import OPML File", systemImage: "square.and.arrow.down") { importing = true }
                    Button("Browse Shows", systemImage: "square.grid.2x2") { router.tab = .browse }
                } label: {
                    Label("Add a Show", systemImage: "plus")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Settings", systemImage: "gearshape") { showingSettings = true }
            }
        }
        .refreshable { await FeedService.refreshAll(context: context) }
        .sheet(isPresented: $showingAdd) {
            AddFeedSheet { podcast in router.open(podcast) }
        }
        .sheet(isPresented: $showingSettings) {
            SettingsView()
        }
        .sheet(isPresented: $reordering) {
            ReorderShowsSheet(shows: sortedShows)
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data, .xml, .json]) { result in
            guard case .success(let url) = result else { return }
            Task { await transfer.importFile(url, context: context, engine: engine) }
        }
        .confirmationDialog("Unfollow \(unfollowing?.displayTitle ?? "")?", isPresented: Binding(
            get: { unfollowing != nil }, set: { if !$0 { unfollowing = nil } }
        ), titleVisibility: .visible) {
            Button("Unfollow", role: .destructive) {
                if let unfollowing { Undoable.unfollow(unfollowing) }
            }
        }
    }

    @ViewBuilder
    private func showMenu(_ podcast: Podcast) -> some View {
        Button(podcast.rating == 1 ? "Liked" : "Like", systemImage: podcast.rating == 1 ? "hand.thumbsup.fill" : "hand.thumbsup") {
            FeedService.rate(podcast, 1)
        }
        Button(podcast.rating == -1 ? "Disliked" : "Dislike", systemImage: podcast.rating == -1 ? "hand.thumbsdown.fill" : "hand.thumbsdown") {
            FeedService.rate(podcast, -1)
        }
        Divider()
        Button("Refresh", systemImage: "arrow.clockwise") {
            Task { try? await FeedService.refresh(podcast, context: context, force: true) }
        }
        Button("Unfollow", systemImage: "minus.circle", role: .destructive) { unfollowing = podcast }
    }
}

/// The badge under a show's name, in whichever style is chosen.
private struct ShowBadge: View {
    let podcast: Podcast

    var body: some View {
        let style = Appearance.shared.badgeStyle
        let count = style == .unplayed ? BadgeCounts.shared.unplayed(podcast) : BadgeCounts.shared.new(podcast)
        if style != .off, count > 0 {
            if style == .dot {
                HStack(spacing: 5) {
                    Circle().fill(Color.auxRed).frame(width: 7, height: 7)
                    Text("New").font(.footnote.weight(.semibold)).foregroundStyle(Color.auxRed)
                }
            } else {
                Text(style == .unplayed ? "\(count) unplayed" : "\(count) new")
                    .font(.footnote.weight(.semibold)).foregroundStyle(Color.auxRed)
            }
        } else if let date = podcast.latestEpisodeDate {
            Text("Updated \(date.formatted(.dateTime.month(.abbreviated).day()))")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

private struct ShowListRow: View {
    let podcast: Podcast

    var body: some View {
        HStack(spacing: 14) {
            ArtworkView(url: podcast.displayArtwork, cornerRadius: 10).frame(width: 62, height: 62)
            VStack(alignment: .leading, spacing: 3) {
                Text(podcast.displayTitle).font(.body.weight(.semibold)).lineLimit(2)
                ShowBadge(podcast: podcast)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }
}

private struct ReorderShowsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var shows: [Podcast]

    var body: some View {
        NavigationStack {
            List {
                ForEach(shows) { podcast in
                    HStack(spacing: 12) {
                        ArtworkView(url: podcast.displayArtwork, cornerRadius: 6).frame(width: 40, height: 40)
                        Text(podcast.displayTitle).lineLimit(1)
                    }
                }
                .onMove { shows.move(fromOffsets: $0, toOffset: $1) }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Reorder Shows")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        for (index, podcast) in shows.enumerated() { podcast.sortIndex = index }
                        dismiss()
                    }
                }
            }
        }
    }
}

private struct ShowTile: View {
    let podcast: Podcast
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 5 : 7) {
            ArtworkView(url: podcast.displayArtwork, cornerRadius: compact ? 10 : 12)
            VStack(alignment: .leading, spacing: 1) {
                Text(podcast.displayTitle)
                    .font(compact ? .footnote.weight(.semibold) : .subheadline.weight(.semibold))
                    .lineLimit(1)
                ShowBadge(podcast: podcast)
                    .font(compact ? .caption2 : .footnote)
            }
        }
        .contentShape(Rectangle())
    }
}

private struct ResumeCard: View {
    @Environment(PlayerEngine.self) private var engine
    let episode: Episode

    var body: some View {
        let current = engine.isCurrent(episode)
        let position = engine.position(of: episode)
        let length = current && engine.duration > 0 ? engine.duration : episode.duration

        HStack(spacing: 12) {
            ArtworkView(url: episode.artwork, cornerRadius: 10)
                .frame(width: 60, height: 60)
            VStack(alignment: .leading, spacing: 3) {
                Text("JUMP BACK IN")
                    .lineLimit(1)
                    .font(.caption2.weight(.heavy)).tracking(0.8)
                    .foregroundStyle(Color.auxRed)
                Text(episode.title).font(.subheadline.weight(.bold)).lineLimit(1)
                if length > 0 {
                    HStack(spacing: 8) {
                        ProgressCapsule(value: position / length)
                            .foregroundStyle(Color.auxRed)
                            .frame(width: 70, height: 4)
                        Text("\(formatLength(length - position)) left").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 4)
            Button {
                current ? engine.togglePlayPause() : engine.play(episode)
            } label: {
                Image(systemName: current && engine.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Color.auxBackground)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(Color.primary))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(current && engine.isPlaying ? "Pause" : "Resume")
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 18).fill(Color.auxSurface))
        .contextMenu { EpisodeActions(episode: episode, showGoToShow: true) }
    }
}

// MARK: Add a feed

struct AddFeedSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    var onAdded: (Podcast) -> Void

    @State private var link = ""
    @State private var adding = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://example.com/feed.xml", text: $link)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .onSubmit { add() }
                    PasteButton(payloadType: String.self) { strings in
                        if let first = strings.first { link = first }
                    }
                } footer: {
                    Text("Paste any podcast RSS feed, including private feeds from Patreon or Supercast.")
                }
                if let error {
                    Section { Text(error).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Add by RSS Link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if adding {
                        ProgressView()
                    } else {
                        Button("Add") { add() }.disabled(link.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }

    private func add() {
        guard !adding else { return }
        adding = true
        error = nil
        Task {
            do {
                let podcast = try await FeedService.subscribe(link, context: context)
                dismiss()
                onAdded(podcast)
            } catch {
                self.error = error.localizedDescription
            }
            adding = false
        }
    }
}

// MARK: Settings

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(DownloadManager.self) private var downloads
    @Environment(PlayerEngine.self) private var engine
    @Environment(LibraryTransfer.self) private var transfer
    @Query(filter: #Predicate<Podcast> { $0.isSubscribed }) private var shows: [Podcast]

    @State private var backupURL: URL?
    @State private var opmlURL: URL?
    @State private var pickerMode: PickerMode?
    @State private var refreshing = false
    @State private var confirmRemoveDownloads = false
    @State private var storage: Int64 = 0

    private enum PickerMode { case importFile, backupFolder }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink {
                        StatsView()
                    } label: {
                        Label("Listening Stats", systemImage: "chart.bar.xaxis")
                    }
                }

                Section {
                    NavigationLink {
                        AppearanceSettingsView()
                    } label: {
                        Label("Appearance", systemImage: "paintbrush")
                    }
                    NavigationLink {
                        PlaybackSettingsView()
                    } label: {
                        Label("Playback", systemImage: "play.circle")
                    }
                    NavigationLink {
                        LibrarySettingsView()
                    } label: {
                        Label("Library", systemImage: "square.stack")
                    }
                    NavigationLink {
                        SyncSettingsView()
                    } label: {
                        Label("iCloud Sync", systemImage: "arrow.trianglehead.2.clockwise.rotate.90.icloud")
                    }
                    if WatchBridge.shared.hasWatchApp {
                        NavigationLink {
                            WatchSettingsView()
                        } label: {
                            Label("Apple Watch", systemImage: "applewatch")
                        }
                    }
                    NavigationLink {
                        NotificationSettingsView()
                    } label: {
                        Label("Notifications", systemImage: "bell.badge")
                    }
                    NavigationLink {
                        ForYouSettingsView()
                    } label: {
                        Label("For You", systemImage: "sparkles")
                    }
                    NavigationLink {
                        BookSettingsView()
                    } label: {
                        Label("Audiobooks", systemImage: "books.vertical")
                    }
                    NavigationLink {
                        PodcastIndexSettingsView()
                    } label: {
                        Label("Podcast Index", systemImage: "magnifyingglass")
                    }
                    NavigationLink {
                        DiagnosticsView()
                    } label: {
                        Label("Diagnostics", systemImage: "stethoscope")
                    }
                } footer: {
                    Text("Playback has trim silence, volume boost, skips, autoplay, headphone buttons and the sleep timer. Library has auto-download, cleanup and archive rules.")
                }

                Section {
                    if transfer.autoBackupOn {
                        LabeledContent("Folder", value: transfer.autoFolderName ?? "Unknown")
                        LabeledContent("Last backup", value: transfer.lastAutoBackup.map {
                            $0.formatted(.relative(presentation: .named))
                        } ?? "Not yet")
                        Button("Back Up Now", systemImage: "arrow.clockwise") {
                            transfer.backUpNow(context: context, rate: engine.globalRate)
                        }
                        Button("Change Folder", systemImage: "folder") { pickerMode = .backupFolder }
                        Button("Turn Off Automatic Backups", role: .destructive) { transfer.turnOffAutoBackup() }
                    } else {
                        Button {
                            pickerMode = .backupFolder
                        } label: {
                            Label("Choose a Backup Folder", systemImage: "folder.badge.plus")
                        }
                    }
                    if let error = transfer.autoBackupError {
                        Text(error).font(.footnote).foregroundStyle(.red)
                    }
                } header: {
                    Text("Automatic Backups")
                } footer: {
                    Text("Pick a folder in Files, ideally in iCloud Drive. Aux saves a backup there when you open it, at most once an hour, and keeps the latest 10. If LiveContainer is ever deleted, restore from the newest one.")
                }


                Section {
                    if let backupURL {
                        ShareLink(item: backupURL) {
                            Label("Back Up Library", systemImage: "externaldrive.badge.checkmark")
                        }
                    } else {
                        HStack {
                            Label("Back Up Library", systemImage: "externaldrive.badge.checkmark").foregroundStyle(.secondary)
                            Spacer()
                            ProgressView()
                        }
                    }
                    Button {
                        pickerMode = .importFile
                    } label: {
                        Label("Restore or Import", systemImage: "square.and.arrow.down")
                    }
                    .disabled(transfer.busy)
                    TransferStatus()
                } header: {
                    Text("Backup by Hand")
                } footer: {
                    Text("A backup holds your shows, listening progress, playlists, bookmarks, Up Next, your own artwork, every setting, your listening stats, and audiobook progress and notes. Audio and transcripts aren't included: podcast downloads come down again on their own, and audiobooks pick up where you left off once you add them again from Files.\n\nRestore or Import takes an Aux backup or an OPML file from Pocket Casts, Overcast, Apple Podcasts or any other app.")
                }

                Section {
                    if let opmlURL, !shows.isEmpty {
                        ShareLink(item: opmlURL) {
                            Label("Export Subscriptions (OPML)", systemImage: "square.and.arrow.up")
                        }
                    }
                } header: {
                    Text("Other Apps")
                } footer: {
                    Text("OPML is the standard list of podcast feeds that every podcast app can import. It doesn't carry your progress.")
                }

                Section {
                    Button {
                        refreshing = true
                        Task {
                            await FeedService.refreshAll(context: context)
                            refreshing = false
                        }
                    } label: {
                        HStack {
                            Label("Refresh All Shows", systemImage: "arrow.clockwise")
                            if refreshing { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(refreshing)
                    if let last = FeedService.lastRefreshAll {
                        LabeledContent("Last refreshed", value: last.formatted(.relative(presentation: .named)))
                    }
                } header: {
                    Text("Refresh")
                } footer: {
                    Text("New episodes load when you open Aux, and in the background a few times a day.")
                }

                Section("Downloads") {
                    LabeledContent("Storage used", value: ByteCountFormatter.string(fromByteCount: storage, countStyle: .file))
                    Button("Remove All Downloads", role: .destructive) { confirmRemoveDownloads = true }
                        .disabled(storage == 0)
                }

                Section {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task { await makeFiles() }
            .onChange(of: transfer.busy) { _, busy in if !busy { Task { await makeFiles() } } }
            .fileImporter(isPresented: Binding(get: { pickerMode != nil }, set: { if !$0 { pickerMode = nil } }),
                          allowedContentTypes: pickerMode == .backupFolder ? [.folder] : [.data, .xml, .json]) { result in
                let mode = pickerMode
                pickerMode = nil
                guard case .success(let url) = result else { return }
                if mode == .backupFolder {
                    transfer.chooseAutoBackupFolder(url, context: context, rate: engine.globalRate)
                } else {
                    Task { await transfer.importFile(url, context: context, engine: engine) }
                }
            }
            .confirmationDialog("Remove all downloaded episodes?", isPresented: $confirmRemoveDownloads, titleVisibility: .visible) {
                Button("Remove All Downloads", role: .destructive) {
                    downloads.removeAll()
                    storage = downloads.bytesOnDisk
                }
            }
        }
    }

    private func makeFiles() async {
        opmlURL = OPML.exportFile(shows.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending })
        storage = downloads.bytesOnDisk
        backupURL = await transfer.backupFile(context: context, rate: engine.globalRate)
    }
}

/// Progress and result of an import or restore.
struct TransferStatus: View {
    @Environment(LibraryTransfer.self) private var transfer
    @State private var showingFailures = false

    var body: some View {
        if let status = transfer.status {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    if transfer.busy {
                        ProgressView()
                    } else {
                        Image(systemName: transfer.failures.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(transfer.failures.isEmpty ? Color.green : Color.orange)
                    }
                    Text(status).font(.subheadline)
                }
                if !transfer.busy, !transfer.failures.isEmpty {
                    Button(showingFailures ? "Hide failed feeds" : "Show failed feeds") { showingFailures.toggle() }
                        .font(.footnote.weight(.semibold))
                    if showingFailures {
                        ForEach(transfer.failures, id: \.self) { feed in
                            Text(feed).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                }
            }
        }
    }
}
