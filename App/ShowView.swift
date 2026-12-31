import PhotosUI
import SwiftData
import SwiftUI
import UIKit

struct ShowView: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(\.modelContext) private var context

    let podcast: Podcast
    @Query private var episodes: [Episode]

    @State private var artworkTint: Color
    @State private var expanded = false
    @State private var confirmUnfollow = false
    @State private var refreshError: String?
    @State private var showingSettings = false
    @AppStorage(ForYouSettings.moreLikeThisKey) private var moreLikeThis = true

    private var tint: Color {
        podcast.customTintHex.map { Color(hex: $0) } ?? artworkTint
    }

    @State private var showArchived = false
    @State private var selection = EpisodeSelection()

    private var archivedCount: Int { episodes.reduce(0) { $0 + ($1.isArchived ? 1 : 0) } }

    private var visibleEpisodes: [Episode] {
        let ordered = podcast.oldestFirst ? Array(episodes.reversed()) : episodes
        return ordered.filter { (showArchived || !$0.isArchived) && (!podcast.hidePlayed || !$0.isPlayed) }
    }

    init(podcast: Podcast) {
        self.podcast = podcast
        let url = podcast.feedURL
        _episodes = Query(filter: #Predicate<Episode> { $0.feedURL == url }, sort: \Episode.pubDate, order: .reverse)
        _artworkTint = State(initialValue: ImageCache.shared.cachedTint(podcast.displayArtwork) ?? Color.gray.opacity(0.3))
    }

    var body: some View {
        List {
            header
                .listRowInsets(EdgeInsets(top: 0, leading: 18, bottom: 14, trailing: 18))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)

            if moreLikeThis, !podcast.isAudiobook {
                MoreLikeThis(podcast: podcast)
                    .listRowInsets(EdgeInsets(top: 0, leading: 18, bottom: 16, trailing: 18))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }

            HStack {
                Text("Episodes").font(.title2.weight(.bold))
                Spacer()
                Menu {
                    Picker("Order", selection: Binding(get: { podcast.oldestFirst }, set: { podcast.oldestFirst = $0 })) {
                        Text("Newest First").tag(false)
                        Text("Oldest First").tag(true)
                    }
                    Toggle("Hide Played", isOn: Binding(get: { podcast.hidePlayed }, set: { podcast.hidePlayed = $0 }))
                    if archivedCount > 0 {
                        Toggle("Show Archived (\(archivedCount))", isOn: $showArchived)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(podcast.oldestFirst ? "Oldest first" : "Newest first")
                        if podcast.hidePlayed { Text("· Unplayed") }
                        Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.bold))
                    }
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }
            }
            .listRowInsets(EdgeInsets(top: 4, leading: 18, bottom: 4, trailing: 18))
            .listRowBackground(Color.clear)

            if let refreshError, episodes.isEmpty {
                Text(refreshError).font(.subheadline).foregroundStyle(.secondary)
                    .listRowBackground(Color.clear)
            }

            ForEach(visibleEpisodes) { episode in
                EpisodeRow(episode: episode)
                    .listRowInsets(EdgeInsets(top: 0, leading: 18, bottom: 0, trailing: 18))
                    .listRowBackground(Color.clear)
                    .episodeSwipeActions(episode)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background { HeaderBackground(tint: tint) }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Select Episodes", systemImage: "checklist") { selection.begin() }
                        .disabled(episodes.isEmpty)
                    Button("Show Settings", systemImage: "slider.horizontal.3") { showingSettings = true }
                    Button("Refresh", systemImage: "arrow.clockwise") { Task { await refresh(force: true) } }
                    Button("Mark All as Played", systemImage: "checkmark.circle") {
                        Undoable.markAllPlayed(Array(episodes), engine: engine)
                    }
                    if let link = URL(string: podcast.feedURL) {
                        ShareLink(item: link) { Label("Share Feed Link", systemImage: "square.and.arrow.up") }
                    }
                    if podcast.isSubscribed {
                        Button("Unfollow", systemImage: "minus.circle", role: .destructive) { confirmUnfollow = true }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("More options")
            }
        }
        .episodeSelection(selection, all: visibleEpisodes)
        .refreshable { await refresh(force: false) }
        .task(id: podcast.displayArtwork) {
            if let color = await ImageCache.shared.tint(podcast.displayArtwork) {
                withAnimation(.easeOut(duration: 0.3)) { artworkTint = color }
            }
        }
        .task {
            let stale = podcast.lastRefreshed.map { Date().timeIntervalSince($0) > 30 * 60 } ?? true
            if stale || episodes.isEmpty { await refresh(force: false) }
        }
        .confirmationDialog("Unfollow \(podcast.displayTitle)?", isPresented: $confirmUnfollow, titleVisibility: .visible) {
            Button("Unfollow", role: .destructive) { Undoable.unfollow(podcast) }
        }
        .sheet(isPresented: $showingSettings) { ShowSettingsView(podcast: podcast) }
    }

    private var header: some View {
        VStack(spacing: 14) {
            ArtworkView(url: podcast.displayArtwork, cornerRadius: 14)
                .frame(width: 216, height: 216)
                .shadow(color: .black.opacity(0.4), radius: 25, y: 12)
                .padding(.top, 4)

            VStack(spacing: 3) {
                Text(podcast.displayTitle).font(.title2.weight(.heavy)).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                if !podcast.category.isEmpty {
                    Text(podcast.category).font(.callout.weight(.medium)).foregroundStyle(Color.auxRed)
                }
                Text(podcast.cadenceLine).font(.footnote).foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                Button {
                    if let latest = episodes.first { engine.play(latest) }
                } label: {
                    headerLabel("Latest", "play.fill")
                }
                .disabled(episodes.isEmpty)

                Button {
                    if podcast.isSubscribed { confirmUnfollow = true } else { FeedService.follow(podcast) }
                } label: {
                    headerLabel(podcast.isSubscribed ? "Following" : "Follow", podcast.isSubscribed ? "checkmark" : "plus")
                }
                .sensoryFeedback(.success, trigger: podcast.isSubscribed)

                Button {
                    FeedService.rate(podcast, 1)
                } label: {
                    Image(systemName: podcast.rating == 1 ? "hand.thumbsup.fill" : "hand.thumbsup")
                        .foregroundStyle(podcast.rating == 1 ? Color.auxRed : Color.primary)
                        .frame(width: 46)
                }
                .accessibilityLabel(podcast.rating == 1 ? "Liked" : "Like")
                .accessibilityAddTraits(podcast.rating == 1 ? .isSelected : [])

                Button {
                    FeedService.rate(podcast, -1)
                } label: {
                    Image(systemName: podcast.rating == -1 ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                        .foregroundStyle(podcast.rating == -1 ? Color.auxRed : Color.primary)
                        .frame(width: 46)
                }
                .accessibilityLabel(podcast.rating == -1 ? "Disliked" : "Dislike")
                .accessibilityAddTraits(podcast.rating == -1 ? .isSelected : [])
            }
            .font(.body.weight(.bold))
            // Four buttons share this row, so very large text stops growing here.
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .buttonStyle(HeaderButtonStyle())
            .sensoryFeedback(.selection, trigger: podcast.rating)

            if !podcast.summary.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(podcast.summary)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(expanded ? nil : 3)
                    if !expanded {
                        Button("More") { withAnimation { expanded = true } }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .buttonStyle(.plain)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func headerLabel(_ title: String, _ icon: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon).font(.callout.weight(.bold))
            Text(title).lineLimit(1).minimumScaleFactor(0.75)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func refresh(force: Bool) async {
        do {
            try await FeedService.refresh(podcast, context: context, force: force)
            refreshError = nil
        } catch {
            refreshError = error.localizedDescription
        }
    }
}

private struct HeaderButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(height: 46)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.primary.opacity(configuration.isPressed ? 0.2 : 0.11)))
            .foregroundStyle(.primary)
    }
}

/// A show from the store. Loads its feed, then shows the normal show page.
struct StoreShowView: View {
    @Environment(\.modelContext) private var context
    let show: StoreShow

    @State private var podcast: Podcast?
    @State private var error: String?

    var body: some View {
        Group {
            if let podcast {
                ShowView(podcast: podcast)
            } else if let error {
                ContentUnavailableView {
                    Label("Couldn't Load Show", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again") { Task { await load() } }
                }
            } else {
                VStack(spacing: 16) {
                    ArtworkView(url: show.artworkURL, cornerRadius: 14).frame(width: 216, height: 216)
                    Text(show.name).font(.title2.weight(.heavy)).multilineTextAlignment(.center)
                    ProgressView()
                }
                .padding()
                .frame(maxHeight: .infinity, alignment: .top)
            }
        }
        .task { if podcast == nil { await load() } }
    }

    private func load() async {
        error = nil
        do {
            podcast = try await FeedService.preview(show, context: context)
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Per-show playback and display settings.
struct ShowSettingsView: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss
    let podcast: Podcast
    @State private var artworkItem: PhotosPickerItem?

    /// Saves a picked photo as square-ish artwork, at most 1200 px on the long side.
    private func saveArtwork(_ item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else { return }
        let longest = max(image.size.width, image.size.height)
        let scale = min(1, 1200 / longest)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        // Without this the picture is drawn at the screen's 3x, nine times the pixels.
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        guard let jpeg = resized.jpegData(compressionQuality: 0.88) else { return }
        let name = "\(UUID().uuidString).jpg"
        do {
            try jpeg.write(to: ArtworkFiles.directory.appendingPathComponent(name), options: .atomic)
            removeCustomArtworkFile()
            podcast.customArtworkFile = name
        } catch {
            return
        }
        artworkItem = nil
    }

    private func applyIfPlaying() {
        if engine.current?.podcast?.feedURL == podcast.feedURL { engine.applyEffects() }
    }

    private func removeCustomArtworkFile() {
        if let old = podcast.customArtworkFile {
            try? FileManager.default.removeItem(at: ArtworkFiles.directory.appendingPathComponent(old))
        }
    }

    private func resetLook() {
        removeCustomArtworkFile()
        podcast.customArtworkFile = nil
        podcast.customTitle = nil
        podcast.customTintHex = nil
    }

    /// The speed this show (or book) uses without its own.
    private var usualRate: Float { podcast.isAudiobook ? engine.bookRate : engine.globalRate }

    private var customSpeedOn: Binding<Bool> {
        Binding(get: { podcast.customSpeed != nil }, set: { on in
            let usual = usualRate
            podcast.customSpeed = on ? usual : nil
            if !on, engine.current?.podcast?.feedURL == podcast.feedURL {
                engine.setRate(usual)
            }
        })
    }

    private func secondsLabel(_ value: Int) -> String {
        if value == 0 { return "Off" }
        if value < 60 { return "\(value) sec" }
        let minutes = value / 60, seconds = value % 60
        return seconds == 0 ? "\(minutes) min" : "\(minutes) min \(seconds) sec"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Custom Speed", isOn: customSpeedOn)
                    if let speed = podcast.customSpeed {
                        SpeedStepper(speed: Binding(get: { speed }, set: { newSpeed in
                            podcast.customSpeed = newSpeed
                            if engine.current?.podcast?.feedURL == podcast.feedURL { engine.setRate(newSpeed) }
                        }))
                    }
                } header: {
                    Text("Playback")
                } footer: {
                    Text(podcast.customSpeed == nil
                         ? (podcast.isAudiobook ? "This book plays at your book speed (\(formatSpeed(usualRate)))."
                                                : "This show plays at your usual speed (\(formatSpeed(usualRate))).")
                         : "Changing speed in the player while this plays updates this setting.")
                }

                Section {
                    Toggle("Own Effects", isOn: Binding(get: { podcast.effectsOverride }, set: { on in
                        if on {
                            podcast.trimLevel = PlaybackSettings.trimLevel
                            podcast.volumeBoost = PlaybackSettings.volumeBoost
                        }
                        podcast.effectsOverride = on
                        applyIfPlaying()
                    }))
                    if podcast.effectsOverride {
                        Picker("Trim Silence", selection: Binding(get: { podcast.trimLevel }, set: {
                            podcast.trimLevel = $0
                            applyIfPlaying()
                        })) {
                            ForEach(0..<4) { Text(PlaybackSettings.trimLabels[$0]).tag($0) }
                        }
                        Toggle("Volume Boost", isOn: Binding(get: { podcast.volumeBoost }, set: {
                            podcast.volumeBoost = $0
                            applyIfPlaying()
                        }))
                    }
                } header: {
                    Text("Effects")
                } footer: {
                    Text(podcast.effectsOverride ? "Trim silence and volume boost just for this one."
                         : "Uses the effects from Settings > Playback.")
                }

                if !podcast.isAudiobook {
                Section {
                    Picker("Ads", selection: Binding(get: { podcast.adMode }, set: {
                        podcast.adMode = $0
                        Transcriber.shared.scheduleAutomatic()
                    })) {
                        Text("Default (\(AdMode.global.label))").tag(-1)
                        ForEach(AdMode.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                } header: {
                    Text("Ads")
                } footer: {
                    Text("Keep Ads for shows you want to support. Mark shows ad reads on the scrubber; Skip on Tap adds a Skip Ad button; Skip Automatically jumps past them. Ads are found from ad chapters and from transcripts, which Aux makes on your iPhone for downloaded episodes.")
                }

                Section {
                    Stepper(value: Binding(get: { podcast.skipIntro }, set: { podcast.skipIntro = $0 }), in: 0...300, step: 5) {
                        LabeledContent("Skip Intro", value: secondsLabel(podcast.skipIntro))
                    }
                    Stepper(value: Binding(get: { podcast.skipOutro }, set: { podcast.skipOutro = $0 }), in: 0...300, step: 5) {
                        LabeledContent("Skip Outro", value: secondsLabel(podcast.skipOutro))
                    }
                } footer: {
                    Text("Every episode starts after the intro, and counts as finished when the outro begins.")
                }
                }

                Section {
                    TextField("Name", text: Binding(get: { podcast.customTitle ?? "" }, set: {
                        podcast.customTitle = $0.isEmpty ? nil : $0
                    }), prompt: Text(podcast.title))
                    PhotosPicker(selection: $artworkItem, matching: .images) {
                        HStack {
                            Text("Artwork")
                            Spacer()
                            ArtworkView(url: podcast.displayArtwork, cornerRadius: 6).frame(width: 36, height: 36)
                        }
                    }
                    .foregroundStyle(.primary)
                    ColorPicker("Header Color", selection: Binding(
                        get: { podcast.customTintHex.map { Color(hex: $0) } ?? Color.gray },
                        set: { podcast.customTintHex = $0.hexValue }), supportsOpacity: false)
                    if podcast.customTitle != nil || podcast.customArtworkFile != nil || podcast.customTintHex != nil {
                        Button("Reset Look", role: .destructive) { resetLook() }
                    }
                } header: {
                    Text("Look")
                } footer: {
                    Text(podcast.isAudiobook ? "Your own name, cover and header color for this book."
                         : "Your own name, artwork and header color for this show. They stay when the feed updates.")
                }

                if !podcast.isAudiobook {
                    Section {
                        Picker("Add New Episodes", selection: Binding(get: { podcast.autoQueue }, set: { podcast.autoQueue = $0 })) {
                            Text("Off").tag(0)
                            Text("To the Bottom").tag(1)
                            Text("To the Top").tag(2)
                        }
                    } header: {
                        Text("Up Next")
                    } footer: {
                        Text("Puts each new episode in Up Next as it comes out.")
                    }

                    Section {
                        Toggle("Auto-Download New Episodes", isOn: Binding(get: { podcast.autoDownload }, set: { podcast.autoDownload = $0 }))
                    } header: {
                        Text("Downloads")
                    } footer: {
                        Text("Downloads the newest \(LibrarySettings.perShow) unplayed episodes when Aux opens\(LibrarySettings.wifiOnly ? " on Wi-Fi" : ""). Change how many in Settings > Library.")
                    }

                    Section {
                        Toggle("Use Own Archive Rules", isOn: Binding(get: { podcast.archiveOverride }, set: { podcast.archiveOverride = $0 }))
                        if podcast.archiveOverride {
                            Picker("Archive Played", selection: Binding(get: { podcast.archivePlayedDays }, set: { podcast.archivePlayedDays = $0 })) {
                                ForEach(LibrarySettings.archiveChoices, id: \.self) { Text(LibrarySettings.dayLabel($0)).tag($0) }
                            }
                            Picker("Archive Unplayed", selection: Binding(get: { podcast.archiveUnplayedDays }, set: { podcast.archiveUnplayedDays = $0 })) {
                                ForEach(LibrarySettings.unplayedChoices, id: \.self) { Text(LibrarySettings.dayLabel($0)).tag($0) }
                            }
                        }
                        Picker("Keep Latest", selection: Binding(get: { podcast.keepLatest }, set: { podcast.keepLatest = $0 })) {
                            ForEach(LibrarySettings.keepChoices, id: \.self) { Text($0 == 0 ? "All Episodes" : "\($0) Episodes").tag($0) }
                        }
                    } header: {
                        Text("Archive")
                    } footer: {
                        Text("Archived episodes hide from this show and from New, and lose their download. Starred, queued and half-played episodes are never archived. Unarchive any time from the episode's menu.")
                    }

                    Section("Episodes") {
                        Picker("Order", selection: Binding(get: { podcast.oldestFirst }, set: { podcast.oldestFirst = $0 })) {
                            Text("Newest First").tag(false)
                            Text("Oldest First").tag(true)
                        }
                        Toggle("Hide Played", isOn: Binding(get: { podcast.hidePlayed }, set: { podcast.hidePlayed = $0 }))
                    }
                }
            }
            .navigationTitle(podcast.displayTitle)
            .onChange(of: artworkItem) { _, item in
                guard let item else { return }
                Task { await saveArtwork(item) }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
