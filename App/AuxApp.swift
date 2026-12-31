import SwiftData
import SwiftUI

@main
struct AuxApp: App {
    @UIApplicationDelegateAdaptor(AuxDelegate.self) private var delegate
    let container: ModelContainer
    @State private var engine: PlayerEngine
    @State private var downloads: DownloadManager
    @State private var router = Router()
    @State private var transfer = LibraryTransfer()

    init() {
        URLCache.shared = URLCache(memoryCapacity: 32_000_000, diskCapacity: 300_000_000)
        NetworkStatus.shared.start()
        Notifier.shared.start()
        let container: ModelContainer
        do {
            #if DEBUG
            if RunMode.usesDemoLibrary { RunMode.clearFiles() }
            let configuration = ModelConfiguration(isStoredInMemoryOnly: RunMode.usesDemoLibrary, groupContainer: .none, cloudKitDatabase: .none)
            container = try ModelContainer(for: Podcast.self, Episode.self, Playlist.self, Bookmark.self, configurations: configuration)
            if RunMode.usesDemoLibrary { DemoLibrary.fill(container.mainContext) }
            #else
            // Left to itself, SwiftData sees the iCloud permission and tries to sync the whole library its own way,
            // which these models can't do: Aux won't open. CloudSync does the syncing.
            container = try ModelContainer(for: Podcast.self, Episode.self, Playlist.self, Bookmark.self,
                                           configurations: ModelConfiguration(groupContainer: .none, cloudKitDatabase: .none))
            #endif
        } catch {
            AuxLog.error("Couldn't open the library", error)
            fatalError("Couldn't open the library: \(error)")
        }
        self.container = container
        let context = container.mainContext
        Diagnostics.start {
            let shows = (try? context.fetchCount(FetchDescriptor<Podcast>(predicate: #Predicate { $0.isSubscribed }))) ?? 0
            let episodes = (try? context.fetchCount(FetchDescriptor<Episode>())) ?? 0
            return "\(shows) shows, \(episodes) episodes"
        }
        AdMode.migrate()
        let engine = PlayerEngine(context: context)
        #if DEBUG
        let downloads = DownloadManager(context: context, background: !RunMode.usesDemoLibrary)
        #else
        let downloads = DownloadManager(context: context, background: true)
        #endif
        downloads.sweepOrphans()
        _downloads = State(initialValue: downloads)
        _engine = State(initialValue: engine)
        Transcriber.shared.configure(container: container, engine: engine)
        AdMatcher.shared.configure(container: container, engine: engine)
        BadgeCounts.shared.configure(container: container)
        PendingDeletes.purge()
        AuxCore.set(container: container, engine: engine, downloads: downloads)
        ActivityKeeper.shared.cleanUp()
        WidgetFeed.shared.configure(container: container, engine: engine)
        WatchBridge.shared.start()
    }

    var body: some Scene {
        WindowGroup {
            root
                .environment(engine)
                .environment(downloads)
                .environment(router)
                .environment(transfer)
        }
        .modelContainer(container)
        .backgroundTask(.appRefresh(BackgroundWork.refreshID)) { await BackgroundWork.refresh() }
    }

    @ViewBuilder private var root: some View {
        #if DEBUG
        if RunMode.screen == "widgets" { WidgetGallery() } else if RunMode.screen == "live" { WidgetGallery(live: true) } else { RootView() }
        #else
        RootView()
        #endif
    }
}

enum AppTab: String, Hashable, CaseIterable {
    case shows, new, browse, books, search

    /// Tabs people can reorder or hide. Search always sits apart in the tab bar.
    static let reorderable: [AppTab] = [.shows, .new, .browse, .books]

    var title: String {
        switch self {
        case .shows: "Shows"
        case .new: "New"
        case .browse: "Browse"
        case .books: "Audiobooks"
        case .search: "Search"
        }
    }

    var icon: String {
        switch self {
        case .shows: "square.stack.fill"
        case .new: "clock.fill"
        case .browse: "square.grid.2x2.fill"
        case .books: "books.vertical.fill"
        case .search: "magnifyingglass"
        }
    }
}

enum Route: Hashable {
    case podcast(Podcast)
    case episode(Episode)
    case store(StoreShow)
    case category(StoreCategory)
    case topShows
}

@MainActor
@Observable
final class Router {
    var tab: AppTab
    var showsPath: [Route] = []
    var newPath: [Route] = []
    var browsePath: [Route] = []
    var booksPath: [Route] = []
    var searchPath: [Route] = []
    var nowPlayingPresented = false
    /// Set by a link, picked up by the New tab.
    var newFilter: NewFilter?
    var showingStats = false

    init() {
        let appearance = Appearance.shared
        tab = appearance.visibleTabs.contains(appearance.startTab) ? appearance.startTab : (appearance.visibleTabs.first ?? .shows)
    }

    func open(_ podcast: Podcast) {
        nowPlayingPresented = false
        if podcast.isAudiobook, Appearance.shared.visibleTabs.contains(.books) {
            tab = .books
            booksPath = [.podcast(podcast)]
            return
        }
        tab = .shows
        showsPath = [.podcast(podcast)]
    }

    /// Pushes onto whichever tab is showing.
    func push(_ route: Route) {
        nowPlayingPresented = false
        switch tab {
        case .shows: showsPath.append(route)
        case .new: newPath.append(route)
        case .browse: browsePath.append(route)
        case .books: booksPath.append(route)
        case .search: searchPath.append(route)
        }
    }
}

struct RootView: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(Router.self) private var router
    @Environment(LibraryTransfer.self) private var transfer
    @Environment(DownloadManager.self) private var downloads
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @Namespace private var playerNamespace

    private var appearance: Appearance { Appearance.shared }

    var body: some View {
        @Bindable var router = router

        TabView(selection: Binding(get: { router.tab }, set: { tab in
            HangDetector.shared.note("Opened \(tab)")
            router.tab = tab
        })) {
            ForEach(appearance.visibleTabs, id: \.self) { tab in
                Tab(tab.title, systemImage: tab.icon, value: tab) {
                    tabContent(tab)
                }
            }
            Tab(value: AppTab.search, role: .search) {
                tabContent(.search)
            }
        }
        .tint(Color.auxRed)
        // Icons in sheets and forms can miss the tint above and fall back to the window's, which would be blue.
        .onChange(of: Color.auxRed, initial: true) { _, color in Self.tintWindows(color) }
        .onAppear { Self.tintWindows(.auxRed) }
        .preferredColorScheme(appearance.theme.scheme)
        .fontDesign(appearance.fontChoice.design)
        .onChange(of: appearance.visibleTabs) { _, visible in
            if router.tab != .search, !visible.contains(router.tab) { router.tab = visible.first ?? .search }
        }
        .onChange(of: engine.tint) { _, _ in
            if let url = engine.current?.artwork {
                Task { appearance.artworkAccent = await ImageCache.shared.accent(url) }
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .overlay(alignment: .bottom) {
            // Above the tab bar and mini player.
            UndoBar().padding(.bottom, 116)
        }
        .tabViewBottomAccessory {
            MiniPlayer()
                .matchedTransitionSource(id: "player", in: playerNamespace)
        }
        .fullScreenCover(isPresented: $router.nowPlayingPresented) {
            NowPlayingView()
                .navigationTransition(.zoom(sourceID: "player", in: playerNamespace))
        }
        .onOpenURL { open($0) }
        .sheet(isPresented: $router.showingStats) {
            NavigationStack {
                StatsView().toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { router.showingStats = false } } }
            }
        }
        .task {
            #if DEBUG
            if RunMode.usesDemoLibrary {
                DemoLibrary.open(router: router, engine: engine, context: context)
                return
            }
            #endif
            FeedService.likeFollowedShowsOnce(context: context)
            FeedService.cleanUpPreviews(context: context, keeping: engine.current?.feedURL)
            await FeedService.refreshIfStale(context: context)
            // Give the network monitor a moment to report Wi-Fi before auto-downloads check it.
            try? await Task.sleep(for: .seconds(1))
            await downloads.resumePending()
            CloudSync.shared.startIfOn()
            Library.maintain(context: context, downloads: downloads, playingKey: engine.current?.key)
            transfer.autoBackupIfDue(context: context, rate: engine.globalRate)
            await ListeningStats.shared.seedIfNeeded(container: context.container)
            Transcriber.shared.scheduleAutomatic()
        }
        .onChange(of: scenePhase) { _, phase in
            #if DEBUG
            if RunMode.usesDemoLibrary { return }
            #endif
            switch phase {
            case .active:
                Task {
                    await FeedService.refreshIfStale(context: context)
                    Library.maintain(context: context, downloads: downloads, playingKey: engine.current?.key)
                    transfer.autoBackupIfDue(context: context, rate: engine.globalRate)
                    Transcriber.shared.scheduleAutomatic()
                }
            case .background:
                engine.appDidEnterBackground()
                ListeningStats.shared.save()
                BackgroundWork.schedule()
                CloudSync.shared.changed(soon: true)
                Notifier.shared.scheduleGoals()
            default:
                break
            }
        }
    }

    /// Links from widgets and Live Activities.
    private func open(_ link: URL) {
        guard link.scheme == "aux" else { return }
        let id = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "id" }?.value ?? ""
        router.nowPlayingPresented = false
        switch link.host() {
        case "player":
            if engine.current != nil { router.nowPlayingPresented = true }
        case "episode":
            if let episode = AuxLibrary.episode(id, in: context) { router.push(.episode(episode)) }
        case "show":
            if let podcast = FeedService.existing(id, in: context) { router.open(podcast) }
        case "upnext", "new", "downloads":
            router.newFilter = link.host() == "upnext" ? .upNext : link.host() == "new" ? .new : .downloaded
            router.newPath = []
            router.tab = .new
        case "stats":
            router.showingStats = true
        default: break
        }
    }

    private static func tintWindows(_ color: Color) {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows { window.tintColor = UIColor(color) }
        }
    }

    @ViewBuilder
    private func tabContent(_ tab: AppTab) -> some View {
        @Bindable var router = router
        switch tab {
        case .shows: NavigationStack(path: $router.showsPath) { ShowsView().withRoutes() }
        case .new: NavigationStack(path: $router.newPath) { NewView().withRoutes() }
        case .browse: NavigationStack(path: $router.browsePath) { BrowseView().withRoutes() }
        case .books: NavigationStack(path: $router.booksPath) { AudiobooksView().withRoutes() }
        case .search: NavigationStack(path: $router.searchPath) { SearchView().withRoutes() }
        }
    }
}

extension View {
    func withRoutes() -> some View {
        navigationDestination(for: Route.self) { route in
            switch route {
            case .podcast(let podcast):
                if podcast.isAudiobook { BookView(book: podcast) } else { ShowView(podcast: podcast) }
            case .episode(let episode): EpisodeView(episode: episode)
            case .store(let show): StoreShowView(show: show)
            case .category(let category): StoreListView(title: category.name, source: .category(category))
            case .topShows: StoreListView(title: "Top Shows", source: .top)
            }
        }
    }
}

// MARK: Mini player

struct MiniPlayer: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(Router.self) private var router
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement
    @AppStorage(PlayerEngine.skipForwardKey) private var skipForward = 30

    private var appearance: Appearance { Appearance.shared }


    var body: some View {
        HStack(spacing: 10) {
            ArtworkView(url: engine.current?.artwork, cornerRadius: 6)
                .frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 0) {
                Text(engine.current?.title ?? "Not Playing")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                MiniSubtitleText()
            }
            Spacer(minLength: 4)
            if !engine.adRanges.isEmpty, engine.adMode == .tap {
                MiniSkipAd()
            }
            Button {
                engine.togglePlayPause()
            } label: {
                Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title3)
                    .frame(width: 36, height: 36)
                    .contentTransition(.symbolEffect(.replace))
            }
            .disabled(engine.current == nil)
            .accessibilityLabel(engine.isPlaying ? "Pause" : "Play")
            if placement != .inline && appearance.miniShowsForward {
                Button {
                    engine.skipForward()
                } label: {
                    Image(systemName: "goforward.\(skipForward)")
                        .font(.title3)
                        .frame(width: 36, height: 36)
                }
                .disabled(engine.current == nil)
                .accessibilityLabel("Forward \(skipForward) seconds")
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .overlay(alignment: .bottom) {
            if appearance.miniShowsProgress, engine.duration > 0 {
                MiniProgressLine()
                    .frame(height: 2)
                    .padding(.horizontal, 14)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            // Over dark artwork the glass switches to white text, which washes out in a light theme.
            if appearance.theme.isLight { Capsule().fill(appearance.theme.background.opacity(0.8)) }
        }
        .environment(\.colorScheme, appearance.theme.scheme)
        .contentShape(Rectangle())
        .onTapGesture {
            if engine.current != nil { router.nowPlayingPresented = true }
        }
    }
}

/// Its own view so only this button, not the whole mini player, follows the playback clock.
private struct MiniSkipAd: View {
    @Environment(PlayerEngine.self) private var engine

    var body: some View {
        if engine.currentAd != nil {
            Button {
                engine.skipAd()
            } label: {
                Text("Skip Ad")
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(Capsule().fill(Color.yellow.opacity(0.9)))
                    .foregroundStyle(.black)
            }
            .buttonStyle(.plain)
        }
    }
}

/// Show and time left (or the chapter). The only part of the mini player that changes as it plays.
private struct MiniSubtitleText: View {
    @Environment(PlayerEngine.self) private var engine

    private var subtitle: String? {
        guard let current = engine.current else { return nil }
        if Appearance.shared.miniSubtitle == .chapter, let chapter = engine.currentChapter {
            return chapter.title
        }
        return "\(current.showTitle) · \(formatLength(engine.remaining)) left"
    }

    var body: some View {
        if let subtitle {
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}

private struct MiniProgressLine: View {
    @Environment(PlayerEngine.self) private var engine

    var body: some View {
        let fraction = engine.duration > 0 ? min(engine.currentTime / engine.duration, 1) : 0
        GeometryReader { geo in
            Capsule().fill(Color.auxRed).frame(width: geo.size.width * fraction, height: 2)
        }
    }
}
