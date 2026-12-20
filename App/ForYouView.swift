import SwiftData
import SwiftUI

enum ForYouSettings {
    static let moreLikeThisKey = "aux.moreLikeThis"
    static let episodePicksKey = "aux.episodePicks"
}

// MARK: Browse sections

/// For You, podroll picks and episode picks, shown at the top of Browse.
struct ForYouSection: View {
    @Environment(\.modelContext) private var context
    @AppStorage(ForYouSettings.episodePicksKey) private var showEpisodePicks = true
    private var recommender: Recommender { .shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            if !recommender.hasTaste {
                emptyPrompt
            } else if let result = recommender.result, !result.picks.isEmpty {
                shelf(title: "For You", subtitle: "Built from what you follow, like and finish", picks: result.picks, showsRefresh: true)
                if result.podroll.count >= 2 {
                    shelf(title: "Recommended by Your Shows", subtitle: "From the podrolls of shows you like", picks: result.podroll)
                }
                if showEpisodePicks, !result.episodes.isEmpty {
                    episodes(result.episodes)
                }
            } else if recommender.loading {
                VStack(alignment: .leading, spacing: 12) {
                    SectionHeader(title: "For You").padding(.horizontal, 18)
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Finding shows you'll like").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 120)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color.auxSurface))
                    .padding(.horizontal, 18)
                }
            } else {
                Color.clear.frame(height: 0)
            }
        }
        .task { await recommender.refreshIfNeeded(context: context) }
    }

    private var emptyPrompt: some View {
        HStack(spacing: 14) {
            Image(systemName: "sparkles")
                .font(.title2.weight(.semibold))
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 3) {
                Text("For You").font(.headline)
                Text("Follow or like a few shows and recommendations show up here.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.auxSurface))
        .padding(.horizontal, 18)
    }

    private func shelf(title: String, subtitle: String, picks: [Pick], showsRefresh: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    SectionHeader(title: title)
                    Text(subtitle).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                if showsRefresh {
                    Button {
                        Task { await recommender.refresh(context: context) }
                    } label: {
                        if recommender.loading {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise").font(.subheadline.weight(.semibold))
                        }
                    }
                    .disabled(recommender.loading)
                    .accessibilityLabel("Refresh For You")
                }
            }
            .padding(.horizontal, 18)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 12) {
                    ForEach(picks) { pick in
                        PickTile(pick: pick)
                    }
                }
                .padding(.horizontal, 18)
            }
        }
    }

    private func episodes(_ picks: [EpisodePick]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                SectionHeader(title: "Episodes for You")
                Text("From shows you don't follow yet").font(.footnote).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 18)
            VStack(spacing: 0) {
                ForEach(picks.prefix(6)) { pick in
                    EpisodePickRow(pick: pick)
                    if pick.id != picks.prefix(6).last?.id {
                        Divider().padding(.leading, 84)
                    }
                }
            }
            .padding(.horizontal, 18)
        }
    }
}

/// One recommended show: artwork, name and why it's here.
struct PickTile: View {
    @Environment(\.modelContext) private var context
    let pick: Pick
    var size: CGFloat = 148

    var body: some View {
        NavigationLink(value: Route.store(pick.storeShow)) {
            VStack(alignment: .leading, spacing: 7) {
                ArtworkView(url: pick.artworkURL, cornerRadius: 12)
                    .frame(width: size, height: size)
                VStack(alignment: .leading, spacing: 2) {
                    Text(pick.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Label(pick.reason, systemImage: pick.reasonIcon)
                        .labelStyle(ReasonLabelStyle())
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .frame(width: size)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Follow", systemImage: "plus") {
                Task { try? await Recommender.shared.follow(pick, context: context) }
            }
            Button("Not Interested", systemImage: "hand.thumbsdown") {
                withAnimation { Recommender.shared.markNotInterested(pick.feedURL) }
            }
        }
    }
}

private struct ReasonLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            configuration.icon.font(.caption2)
            configuration.title
        }
    }
}

/// An episode from a show you don't follow, playable straight from Browse.
private struct EpisodePickRow: View {
    @Environment(\.modelContext) private var context
    @Environment(PlayerEngine.self) private var engine
    let pick: EpisodePick
    @State private var starting = false
    @State private var failed = false

    var body: some View {
        HStack(spacing: 12) {
            NavigationLink(value: Route.store(StoreShow(id: Recommender.stableID(pick.feedURL), name: pick.showName, artist: "",
                                                        feedURL: pick.feedURL, artworkURL: pick.artworkURL, genre: nil,
                                                        episodeCount: nil))) {
                HStack(spacing: 12) {
                    ArtworkView(url: pick.artworkURL, cornerRadius: 8)
                        .frame(width: 60, height: 60)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(pick.showName.uppercased())
                            .font(.caption2.weight(.semibold)).foregroundStyle(.secondary).lineLimit(1)
                        Text(pick.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                        Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .buttonStyle(.plain)

            Button {
                Task { await play() }
            } label: {
                ZStack {
                    Circle().fill(Color.auxSurface)
                    if starting {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: failed ? "exclamationmark" : "play.fill").font(.subheadline.weight(.bold))
                    }
                }
                .frame(width: 36, height: 36)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tint)
            .disabled(starting)
            .accessibilityLabel("Play \(pick.title)")
        }
        .padding(.vertical, 8)
        .contextMenu {
            Button("Not Interested in \(pick.showName)", systemImage: "hand.thumbsdown") {
                withAnimation { Recommender.shared.markNotInterested(pick.feedURL) }
            }
        }
    }

    private var subtitle: String {
        var parts: [String] = []
        if let date = pick.pubDate { parts.append(date.formatted(.dateTime.month(.abbreviated).day())) }
        if pick.duration > 0 { parts.append(formatLength(pick.duration)) }
        parts.append(pick.reason)
        return parts.joined(separator: " · ")
    }

    private func play() async {
        starting = true
        failed = false
        do {
            try await Recommender.shared.play(pick, context: context, engine: engine)
        } catch {
            failed = true
        }
        starting = false
    }
}

// MARK: Show page shelf

/// "More Like This" on a show page: its podroll, its makers' other shows, and similar shows in its category.
struct MoreLikeThis: View {
    @Environment(\.modelContext) private var context
    let podcast: Podcast
    @State private var picks: [Pick] = []
    @State private var loaded = false

    var body: some View {
        Group {
            if !picks.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("More Like This").font(.title3.weight(.bold))
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(picks) { pick in
                                PickTile(pick: pick, size: 112)
                            }
                        }
                        .padding(.horizontal, 18)
                    }
                    .padding(.horizontal, -18)
                }
            } else if !loaded {
                Color.clear.frame(height: 1)
            }
        }
        .task(id: podcast.feedURL) {
            guard !loaded else { return }
            picks = await Recommender.shared.similar(to: podcast, context: context)
            loaded = true
        }
    }
}

// MARK: Settings

struct ForYouSettingsView: View {
    @AppStorage(ForYouSettings.moreLikeThisKey) private var moreLikeThis = true
    @AppStorage(ForYouSettings.episodePicksKey) private var episodePicks = true
    @State private var hiddenCount = Recommender.shared.notInterested.count

    var body: some View {
        Form {
            Section {
                Toggle("Episodes for You", isOn: $episodePicks)
                Toggle("More Like This on Show Pages", isOn: $moreLikeThis)
            } footer: {
                Text("For You looks at the shows you follow and like, how much of each you finish, podrolls in their feeds, and recurring guests. It skips anything you've disliked. Everything is worked out on your phone.")
            }
            Section {
                Button("Show Hidden Shows Again (\(hiddenCount))") {
                    Recommender.shared.clearNotInterested()
                    hiddenCount = 0
                }
                .disabled(hiddenCount == 0)
            } footer: {
                Text("Shows you marked Not Interested stay out of recommendations until you reset them.")
            }
        }
        .navigationTitle("For You")
        .navigationBarTitleDisplayMode(.inline)
    }
}
