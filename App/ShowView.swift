import SwiftData
import SwiftUI

struct ShowView: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(\.modelContext) private var context

    let podcast: Podcast
    @Query private var episodes: [Episode]

    @State private var tint: Color
    @State private var expanded = false
    @State private var confirmUnfollow = false
    @State private var refreshError: String?
    @State private var showingSettings = false

    private var visibleEpisodes: [Episode] {
        let ordered = podcast.oldestFirst ? Array(episodes.reversed()) : episodes
        return podcast.hidePlayed ? ordered.filter { !$0.isPlayed } : ordered
    }

    init(podcast: Podcast) {
        self.podcast = podcast
        let url = podcast.feedURL
        _episodes = Query(filter: #Predicate<Episode> { $0.feedURL == url }, sort: \Episode.pubDate, order: .reverse)
        _tint = State(initialValue: ImageCache.shared.cachedTint(podcast.artworkURL) ?? Color(white: 0.14))
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                header
                LazyVStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text("Episodes").font(.title2.weight(.bold))
                        Spacer()
                        Menu {
                            Picker("Order", selection: Binding(get: { podcast.oldestFirst }, set: { podcast.oldestFirst = $0 })) {
                                Text("Newest First").tag(false)
                                Text("Oldest First").tag(true)
                            }
                            Toggle("Hide Played", isOn: Binding(get: { podcast.hidePlayed }, set: { podcast.hidePlayed = $0 }))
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
                    .padding(.bottom, 6)
                    if let refreshError, episodes.isEmpty {
                        Text(refreshError).font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 20)
                    }
                    ForEach(visibleEpisodes) { episode in
                        Divider().overlay(Color.white.opacity(0.06))
                        EpisodeRow(episode: episode)
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 30)
        }
        .background(alignment: .top) {
            LinearGradient(colors: [tint, tint, .black], startPoint: .top, endPoint: .bottom)
                .frame(height: 520)
                .ignoresSafeArea()
        }
        .background(Color.black)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Show Settings", systemImage: "slider.horizontal.3") { showingSettings = true }
                    Button("Refresh", systemImage: "arrow.clockwise") { Task { await refresh(force: true) } }
                    Button("Mark All as Played", systemImage: "checkmark.circle") {
                        for episode in episodes where !episode.isPlayed { engine.markPlayed(episode) }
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
        .refreshable { await refresh(force: false) }
        .task {
            if let color = await ImageCache.shared.tint(podcast.artworkURL) {
                withAnimation(.easeOut(duration: 0.3)) { tint = color }
            }
        }
        .task {
            let stale = podcast.lastRefreshed.map { Date().timeIntervalSince($0) > 30 * 60 } ?? true
            if stale || episodes.isEmpty { await refresh(force: false) }
        }
        .confirmationDialog("Unfollow \(podcast.title)?", isPresented: $confirmUnfollow, titleVisibility: .visible) {
            Button("Unfollow", role: .destructive) { FeedService.unfollow(podcast) }
        }
        .sheet(isPresented: $showingSettings) { ShowSettingsView(podcast: podcast) }
    }

    private var header: some View {
        VStack(spacing: 14) {
            ArtworkView(url: podcast.artworkURL, cornerRadius: 14)
                .frame(width: 216, height: 216)
                .shadow(color: .black.opacity(0.5), radius: 25, y: 12)
                .padding(.top, 4)

            VStack(spacing: 3) {
                Text(podcast.title).font(.title2.weight(.heavy)).multilineTextAlignment(.center)
                if !podcast.category.isEmpty {
                    Text(podcast.category).font(.callout.weight(.medium)).foregroundStyle(Color.auxRed)
                }
                Text(podcast.cadenceLine).font(.footnote).foregroundStyle(.secondary)
            }

            HStack(spacing: 10) {
                Button {
                    if let latest = episodes.first { engine.play(latest) }
                } label: {
                    Label("Latest", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                .disabled(episodes.isEmpty)

                Button {
                    if podcast.isSubscribed { confirmUnfollow = true } else { FeedService.follow(podcast) }
                } label: {
                    Label(podcast.isSubscribed ? "Following" : "Follow",
                          systemImage: podcast.isSubscribed ? "checkmark" : "plus")
                        .frame(maxWidth: .infinity)
                }
                .sensoryFeedback(.success, trigger: podcast.isSubscribed)
            }
            .font(.body.weight(.bold))
            .buttonStyle(HeaderButtonStyle())

            if !podcast.summary.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(podcast.summary)
                        .font(.subheadline)
                        .foregroundStyle(Color(white: 0.78))
                        .lineLimit(expanded ? nil : 3)
                    if !expanded {
                        Button("More") { withAnimation { expanded = true } }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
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
            .background(RoundedRectangle(cornerRadius: 12).fill(.white.opacity(configuration.isPressed ? 0.22 : 0.14)))
            .foregroundStyle(.white)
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

    private var customSpeedOn: Binding<Bool> {
        Binding(get: { podcast.customSpeed != nil }, set: { on in
            podcast.customSpeed = on ? engine.globalRate : nil
            if !on, engine.current?.podcast?.feedURL == podcast.feedURL {
                engine.setRate(engine.globalRate)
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
                        Picker("Speed", selection: Binding(get: { speed }, set: { newSpeed in
                            podcast.customSpeed = newSpeed
                            if engine.current?.podcast?.feedURL == podcast.feedURL { engine.setRate(newSpeed) }
                        })) {
                            ForEach(PlayerEngine.speeds, id: \.self) { Text(formatSpeed($0)).tag($0) }
                        }
                    }
                } header: {
                    Text("Playback")
                } footer: {
                    Text(podcast.customSpeed == nil
                         ? "This show plays at your usual speed (\(formatSpeed(engine.globalRate)))."
                         : "Changing speed in the player while this show is playing updates this setting.")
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

                Section("Episodes") {
                    Picker("Order", selection: Binding(get: { podcast.oldestFirst }, set: { podcast.oldestFirst = $0 })) {
                        Text("Newest First").tag(false)
                        Text("Oldest First").tag(true)
                    }
                    Toggle("Hide Played", isOn: Binding(get: { podcast.hidePlayed }, set: { podcast.hidePlayed = $0 }))
                }
            }
            .navigationTitle(podcast.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
