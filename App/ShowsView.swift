import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct ShowsView: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(Router.self) private var router
    @Environment(\.modelContext) private var context

    @Query(filter: #Predicate<Podcast> { $0.isSubscribed }) private var shows: [Podcast]
    @Query(filter: #Predicate<Episode> { $0.lastPlayedAt != nil && !$0.isPlayed }) private var started: [Episode]

    @State private var showingAdd = false
    @State private var showingSettings = false
    @State private var unfollowing: Podcast?

    private var sortedShows: [Podcast] {
        shows.sorted { ($0.latestEpisodeDate ?? .distantPast) > ($1.latestEpisodeDate ?? .distantPast) }
    }

    private var resume: Episode? {
        started.filter { $0.position > 1 || engine.isCurrent($0) }
            .max { ($0.lastPlayedAt ?? .distantPast) < ($1.lastPlayedAt ?? .distantPast) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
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
                    }
                    .padding(.top, 60)
                } else {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 20) {
                        ForEach(sortedShows) { podcast in
                            NavigationLink(value: Route.podcast(podcast)) {
                                ShowTile(podcast: podcast)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("Refresh", systemImage: "arrow.clockwise") {
                                    Task { try? await FeedService.refresh(podcast, context: context, force: true) }
                                }
                                Button("Unfollow", systemImage: "minus.circle", role: .destructive) { unfollowing = podcast }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 24)
        }
        .navigationTitle("Shows")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Add a Show", systemImage: "plus") { showingAdd = true }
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
        .confirmationDialog("Unfollow \(unfollowing?.title ?? "")?", isPresented: Binding(
            get: { unfollowing != nil }, set: { if !$0 { unfollowing = nil } }
        ), titleVisibility: .visible) {
            Button("Unfollow", role: .destructive) {
                if let unfollowing { FeedService.unfollow(unfollowing) }
            }
        }
    }
}

private struct ShowTile: View {
    let podcast: Podcast

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ArtworkView(url: podcast.artworkURL, cornerRadius: 12)
            VStack(alignment: .leading, spacing: 1) {
                Text(podcast.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                let count = podcast.newCount
                if count > 0 {
                    Text("\(count) new").font(.footnote.weight(.semibold)).foregroundStyle(Color.auxRed)
                } else if let date = podcast.latestEpisodeDate {
                    Text("Updated \(date.formatted(.dateTime.month(.abbreviated).day()))")
                        .font(.footnote).foregroundStyle(.secondary)
                }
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
                Text("PICK UP WHERE YOU LEFT OFF")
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
                    .foregroundStyle(.black)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(.white))
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(current && engine.isPlaying ? "Pause" : "Resume")
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 18).fill(.white.opacity(0.08)))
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
    @Query(filter: #Predicate<Podcast> { $0.isSubscribed }) private var shows: [Podcast]

    @State private var exportURL: URL?
    @State private var importing = false
    @State private var importStatus: String?
    @State private var refreshing = false
    @State private var confirmRemoveDownloads = false
    @State private var storage: Int64 = 0

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let exportURL, !shows.isEmpty {
                        ShareLink(item: exportURL) {
                            Label("Export Subscriptions", systemImage: "square.and.arrow.up")
                        }
                    }
                    Button {
                        importing = true
                    } label: {
                        Label("Import OPML File", systemImage: "square.and.arrow.down")
                    }
                    if let importStatus {
                        Text(importStatus).font(.footnote).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Subscriptions")
                } footer: {
                    Text("Your library lives only on this phone, inside LiveContainer. Export an OPML file now and then as a backup.")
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
                    Text("New episodes load when you open Aux. Background refresh and notifications aren't available to apps running in LiveContainer.")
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
            .task {
                exportURL = OPML.exportFile(shows.sorted { $0.title < $1.title })
                storage = downloads.bytesOnDisk
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.data, .xml]) { result in
                if case .success(let url) = result { importOPML(url) }
            }
            .confirmationDialog("Remove all downloaded episodes?", isPresented: $confirmRemoveDownloads, titleVisibility: .visible) {
                Button("Remove All Downloads", role: .destructive) {
                    downloads.removeAll()
                    storage = downloads.bytesOnDisk
                }
            }
        }
    }

    private func importOPML(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else {
            importStatus = "Couldn't read that file."
            return
        }
        let feeds = OPML.feedURLs(in: data)
        guard !feeds.isEmpty else {
            importStatus = "No podcast feeds found in that file."
            return
        }
        Task {
            var added = 0, failed = 0
            for (index, feed) in feeds.enumerated() {
                importStatus = "Importing \(index + 1) of \(feeds.count)…"
                do {
                    try await FeedService.subscribe(feed, context: context)
                    added += 1
                } catch {
                    failed += 1
                }
            }
            importStatus = "Imported \(added) show\(added == 1 ? "" : "s")" + (failed > 0 ? ", \(failed) failed." : ".")
            exportURL = OPML.exportFile(shows.sorted { $0.title < $1.title })
        }
    }
}
