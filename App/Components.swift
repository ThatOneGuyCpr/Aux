import SwiftData
import SwiftUI

/// The play pill used on every episode row: duration, time left, or played.
struct PlayPill: View {
    @Environment(PlayerEngine.self) private var engine
    let episode: Episode

    var body: some View {
        let current = engine.isCurrent(episode)
        let playing = current && engine.isPlaying
        let position = engine.position(of: episode)
        let length = current && engine.duration > 0 ? engine.duration : episode.duration
        let started = !episode.isPlayed && position > 1 && length > 0

        Button {
            current ? engine.togglePlayPause() : engine.play(episode)
        } label: {
            HStack(spacing: 7) {
                Image(systemName: playing ? "pause.fill" : "play.fill")
                    .font(.system(size: 10, weight: .bold))
                if started {
                    ProgressCapsule(value: position / length)
                        .frame(width: 34, height: 4)
                    Text("\(formatLength(length - position)) left")
                } else if episode.isPlayed {
                    Text("Played")
                } else if length > 0 {
                    Text(formatLength(length))
                } else {
                    Text("Play")
                }
            }
            .font(.footnote.weight(.bold))
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(Capsule().fill(started || current ? Color.auxRed.opacity(0.2) : Color.primary.opacity(0.1)))
            .foregroundStyle(started || current ? Color.auxRed : Color.primary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(playing ? "Pause \(episode.title)" : "Play \(episode.title)")
    }
}

struct ProgressCapsule: View {
    let value: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(.foreground.opacity(0.3))
                Capsule().fill(.foreground).frame(width: geo.size.width * min(max(value, 0), 1))
            }
        }
    }
}

struct DownloadButton: View {
    @Environment(DownloadManager.self) private var downloads
    let episode: Episode

    var body: some View {
        Group {
            if episode.isBook {
                EmptyView()
            } else if episode.isDownloaded {
                Menu {
                    Button("Remove Download", systemImage: "trash", role: .destructive) { Undoable.removeDownload(episode) }
                } label: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.auxRed)
                }
                .accessibilityLabel("Downloaded")
            } else if let item = downloads.item(episode) {
                if item.isFailed {
                    Button { downloads.retry(item) } label: {
                        Image(systemName: "exclamationmark.arrow.circlepath").foregroundStyle(.orange)
                    }
                    .accessibilityLabel("Download failed, tap to try again")
                } else {
                    Button {
                        downloads.cancel(episode)
                    } label: {
                        ZStack {
                            Circle().stroke(.secondary.opacity(0.4), lineWidth: 2)
                            Circle().trim(from: 0, to: max(item.fraction, 0.02))
                                .stroke(Color.auxRed, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                            RoundedRectangle(cornerRadius: 1).fill(Color.auxRed).frame(width: 6, height: 6)
                        }
                        .frame(width: 19, height: 19)
                        .animation(.linear(duration: 0.2), value: item.fraction)
                    }
                    .accessibilityLabel("Downloading, \(item.status). Tap to cancel")
                }
            } else {
                Button {
                    downloads.download(episode)
                } label: {
                    Image(systemName: "arrow.down.circle").foregroundStyle(.secondary)
                }
                .accessibilityLabel("Download")
            }
        }
        .font(.title3)
        .buttonStyle(.plain)
        .frame(width: 30, height: 30)
    }
}

/// Shared actions for an episode: context menus and swipe actions.
struct EpisodeActions: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(DownloadManager.self) private var downloads
    @Environment(Router.self) private var router
    @Query(filter: #Predicate<Playlist> { !$0.isSmart }, sort: \Playlist.sortIndex) private var manualPlaylists: [Playlist]
    let episode: Episode
    var showGoToShow = false

    var body: some View {
        Button(engine.isCurrent(episode) && engine.isPlaying ? "Pause" : "Play",
               systemImage: engine.isCurrent(episode) && engine.isPlaying ? "pause" : "play") {
            engine.isCurrent(episode) ? engine.togglePlayPause() : engine.play(episode)
        }
        if !engine.isCurrent(episode) {
            Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { engine.playNext(episode) }
            if episode.inQueue {
                Button("Remove from Up Next", systemImage: "minus.circle") { Undoable.removeFromQueue(episode, engine: engine) }
            } else {
                Button("Add to Up Next", systemImage: "text.badge.plus") { engine.addToQueue(episode) }
            }
        }
        Divider()
        Button(episode.isStarred ? "Unstar" : "Star", systemImage: episode.isStarred ? "star.slash" : "star") {
            engine.toggleStar(episode)
        }
        Menu("Add to Playlist", systemImage: "music.note.list") {
            if manualPlaylists.isEmpty {
                Text("Make a playlist in the New tab first")
            }
            ForEach(manualPlaylists) { playlist in
                let inIt = playlist.episodeKeys.contains(episode.key)
                Button(playlist.name, systemImage: inIt ? "checkmark" : playlist.icon) {
                    if inIt {
                        playlist.episodeKeys.removeAll { $0 == episode.key }
                    } else {
                        playlist.episodeKeys.append(episode.key)
                    }
                }
            }
        }
        if !episode.isBook {
            Button(episode.isArchived ? "Unarchive" : "Archive", systemImage: episode.isArchived ? "tray.and.arrow.up" : "archivebox") {
                episode.isArchived ? Library.unarchive(episode) : Undoable.archive(episode)
            }
        }
        if episode.isPlayed {
            Button("Mark as Unplayed", systemImage: "circle") { engine.markUnplayed(episode) }
        } else {
            Button("Mark as Played", systemImage: "checkmark.circle") { Undoable.markPlayed(episode, engine: engine) }
        }
        if episode.isDownloaded {
            Button("Remove Download", systemImage: "trash", role: .destructive) { Undoable.removeDownload(episode) }
        } else if !downloads.isDownloading(episode) && !episode.isBook {
            Button("Download", systemImage: "arrow.down.circle") { downloads.download(episode) }
        }
        if WatchBridge.shared.hasWatchApp, !episode.isBook {
            if WatchBridge.shared.picked.contains(episode.key) {
                Button("Remove from Watch", systemImage: "applewatch.slash") { WatchBridge.shared.remove(episode) }
            } else {
                Button("Send to Watch", systemImage: "applewatch.and.arrow.forward") { WatchBridge.shared.send(episode) }
            }
        }
        if Transcriber.canTranscribe(episode) {
            if let phase = Transcriber.shared.phase(episode) {
                if case .failed = phase {
                    Button("Transcribe Again", systemImage: "waveform.and.magnifyingglass") { Transcriber.shared.request(episode) }
                } else {
                    Button("Stop Transcribing", systemImage: "xmark.circle") { Transcriber.shared.cancel(episode) }
                        .disabled(phase != .queued)
                }
            } else if episode.hasLocalTranscript {
                Button("Delete Transcript", systemImage: "text.badge.xmark", role: .destructive) { Transcriber.shared.delete(episode) }
            } else if episode.transcriptURL == nil {
                Button("Transcribe on iPhone", systemImage: "waveform.and.magnifyingglass") { Transcriber.shared.request(episode) }
            }
        }
        if showGoToShow, let podcast = episode.podcast {
            Divider()
            Button(podcast.isAudiobook ? "Go to Book" : "Go to Show", systemImage: podcast.isAudiobook ? "book" : "square.stack") {
                router.open(podcast)
            }
        }
        if let link = URL(string: episode.link ?? episode.audioURL) {
            ShareLink(item: link, subject: Text(episode.title)) { Label("Share Episode", systemImage: "square.and.arrow.up") }
        }
    }
}

struct EpisodeRow: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(Router.self) private var router
    let episode: Episode
    /// List style shows artwork and the show name, for lists that mix shows.
    var showsPodcast = false

    private var density: ListDensity { Appearance.shared.density }
    @Environment(\.episodeSelection) private var selection
    private var selecting: Bool { selection?.active == true }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if selecting {
                Image(systemName: selection?.contains(episode) == true ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selection?.contains(episode) == true ? Color.auxRed : Color.secondary)
                    .padding(.top, showsPodcast ? 14 : 8)
            }
            if showsPodcast {
                let side: CGFloat = density == .compact ? 44 : density == .roomy ? 68 : 56
                ArtworkView(url: episode.artwork, cornerRadius: 8)
                    .frame(width: side, height: side)
            }
            VStack(alignment: .leading, spacing: 4) {
                Button {
                    router.push(.episode(episode))
                } label: {
                    details
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens the episode page")
                HStack(spacing: 10) {
                    PlayPill(episode: episode)
                    if episode.inQueue {
                        Image(systemName: "list.bullet").font(.caption).foregroundStyle(.secondary)
                            .accessibilityLabel("In Up Next")
                    }
                    Spacer()
                    DownloadButton(episode: episode)
                }
                .padding(.top, 4)
            }
        }
        .padding(.vertical, density == .compact ? 8 : density == .roomy ? 16 : 12)
        .contentShape(Rectangle())
        // While selecting, the whole row is one switch.
        .overlay {
            if selecting {
                Button { selection?.toggle(episode) } label: { Color.clear.contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(episode.title)
                    .accessibilityAddTraits(selection?.contains(episode) == true ? .isSelected : [])
            }
        }
        .contextMenu {
            if !selecting {
                if let selection {
                    Button("Select", systemImage: "checkmark.circle") { selection.begin(with: episode) }
                }
                EpisodeActions(episode: episode, showGoToShow: showsPodcast)
            }
        }
    }

    private var details: some View {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if showsPodcast {
                        Text(episode.showTitle).lineLimit(1)
                    } else {
                        Text(episodeDateLabel(episode.pubDate).uppercased()).tracking(0.6)
                    }
                    if episode.isNew && !episode.isPlayed {
                        Circle().fill(Color.auxRed).frame(width: 6, height: 6).accessibilityLabel("New")
                    }
                    if episode.isStarred {
                        Image(systemName: "star.fill").font(.caption2).foregroundStyle(.yellow).accessibilityLabel("Starred")
                    }
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

                Text(episode.title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(episode.isPlayed ? .secondary : .primary)
                    .lineLimit(2)
                if !episode.summary.isEmpty, Appearance.shared.showDescriptions, density != .compact {
                    Text(episode.summary)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(density == .roomy ? 3 : 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
    }
}

struct SectionHeader: View {
    let title: String
    var showsChevron = false

    var body: some View {
        HStack(spacing: 4) {
            Text(title).font(.title2.weight(.bold))
            if showsChevron {
                Image(systemName: "chevron.right").font(.headline.weight(.bold)).foregroundStyle(.secondary)
            }
        }
        .foregroundStyle(.primary)
    }
}

// MARK: Swipe actions

private struct EpisodeSwipeActions: ViewModifier {
    @Environment(PlayerEngine.self) private var engine
    @Environment(DownloadManager.self) private var downloads
    @Environment(\.episodeSelection) private var selection
    let episode: Episode

    func body(content: Content) -> some View {
        let appearance = Appearance.shared
        let selecting = selection?.active == true
        content
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                if !selecting { button(for: appearance.swipeLeading) }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                if !selecting { button(for: appearance.swipeTrailing) }
            }
    }

    @ViewBuilder
    private func button(for action: SwipeAction) -> some View {
        switch action {
        case .none:
            EmptyView()
        case .played:
            Button(episode.isPlayed ? "Unplayed" : "Played", systemImage: episode.isPlayed ? "circle" : "checkmark") {
                episode.isPlayed ? engine.markUnplayed(episode) : Undoable.markPlayed(episode, engine: engine)
            }
            .tint(.green)
        case .upNext:
            if episode.inQueue {
                Button("Remove", systemImage: "minus.circle") { Undoable.removeFromQueue(episode, engine: engine) }.tint(.gray)
            } else if !engine.isCurrent(episode) {
                Button("Up Next", systemImage: "text.badge.plus") { engine.addToQueue(episode) }.tint(Color.auxRed)
            }
        case .playNext:
            if !engine.isCurrent(episode) {
                Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { engine.playNext(episode) }
                    .tint(.orange)
            }
        case .star:
            Button(episode.isStarred ? "Unstar" : "Star", systemImage: episode.isStarred ? "star.slash" : "star.fill") {
                engine.toggleStar(episode)
            }
            .tint(.yellow)
        case .download:
            if episode.isDownloaded {
                Button("Remove", systemImage: "trash") { Undoable.removeDownload(episode) }.tint(.gray)
            } else if !downloads.isDownloading(episode) {
                Button("Download", systemImage: "arrow.down.circle") { downloads.download(episode) }.tint(.blue)
            }
        case .archive:
            if !episode.isBook {
                Button(episode.isArchived ? "Unarchive" : "Archive", systemImage: episode.isArchived ? "tray.and.arrow.up" : "archivebox") {
                    episode.isArchived ? Library.unarchive(episode) : Undoable.archive(episode)
                }
                .tint(.indigo)
            }
        }
    }
}

extension View {
    /// Swipe actions from Settings > Appearance, for any episode row in a List.
    func episodeSwipeActions(_ episode: Episode) -> some View {
        modifier(EpisodeSwipeActions(episode: episode))
    }
}
