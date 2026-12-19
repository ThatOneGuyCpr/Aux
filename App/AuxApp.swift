import SwiftData
import SwiftUI

extension Color {
    /// Apple Music style red.
    static let auxRed = Color(red: 0.98, green: 0.18, blue: 0.28)
}

@main
struct AuxApp: App {
    let container: ModelContainer
    @State private var engine: PlayerEngine
    @State private var downloads: DownloadManager
    @State private var router = Router()
    @State private var transfer = LibraryTransfer()

    init() {
        URLCache.shared = URLCache(memoryCapacity: 32_000_000, diskCapacity: 300_000_000)
        let container: ModelContainer
        do {
            container = try ModelContainer(for: Podcast.self, Episode.self)
        } catch {
            fatalError("Couldn't open the library: \(error)")
        }
        self.container = container
        let context = container.mainContext
        _downloads = State(initialValue: DownloadManager(context: context))
        _engine = State(initialValue: PlayerEngine(context: context))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(engine)
                .environment(downloads)
                .environment(router)
                .environment(transfer)
                .tint(.auxRed)
                .preferredColorScheme(.dark)
        }
        .modelContainer(container)
    }
}

enum AppTab: Hashable {
    case shows, new, browse, search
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
    var tab: AppTab = .shows
    var showsPath: [Route] = []
    var newPath: [Route] = []
    var browsePath: [Route] = []
    var searchPath: [Route] = []
    var nowPlayingPresented = false

    func open(_ podcast: Podcast) {
        nowPlayingPresented = false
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
        case .search: searchPath.append(route)
        }
    }
}

struct RootView: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(Router.self) private var router
    @Environment(LibraryTransfer.self) private var transfer
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @Namespace private var playerNamespace

    var body: some View {
        @Bindable var router = router

        TabView(selection: $router.tab) {
            Tab("Shows", systemImage: "square.stack.fill", value: AppTab.shows) {
                NavigationStack(path: $router.showsPath) { ShowsView().withRoutes() }
            }
            Tab("New", systemImage: "clock.fill", value: AppTab.new) {
                NavigationStack(path: $router.newPath) { NewView().withRoutes() }
            }
            Tab("Browse", systemImage: "square.grid.2x2.fill", value: AppTab.browse) {
                NavigationStack(path: $router.browsePath) { BrowseView().withRoutes() }
            }
            Tab(value: AppTab.search, role: .search) {
                NavigationStack(path: $router.searchPath) { SearchView().withRoutes() }
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory {
            MiniPlayer()
                .matchedTransitionSource(id: "player", in: playerNamespace)
        }
        .fullScreenCover(isPresented: $router.nowPlayingPresented) {
            NowPlayingView()
                .navigationTransition(.zoom(sourceID: "player", in: playerNamespace))
        }
        .task {
            FeedService.cleanUpPreviews(context: context, keeping: engine.current?.feedURL)
            await FeedService.refreshIfStale(context: context)
            transfer.autoBackupIfDue(context: context, rate: engine.globalRate)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                Task {
                    await FeedService.refreshIfStale(context: context)
                    transfer.autoBackupIfDue(context: context, rate: engine.globalRate)
                }
            case .background:
                engine.appDidEnterBackground()
            default:
                break
            }
        }
    }
}

extension View {
    func withRoutes() -> some View {
        navigationDestination(for: Route.self) { route in
            switch route {
            case .podcast(let podcast): ShowView(podcast: podcast)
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

    var body: some View {
        HStack(spacing: 10) {
            ArtworkView(url: engine.current?.artwork, cornerRadius: 6)
                .frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 0) {
                Text(engine.current?.title ?? "Not Playing")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if let current = engine.current {
                    Text("\(current.showTitle) · \(formatLength(engine.remaining)) left")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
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
            if placement != .inline {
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
        .contentShape(Rectangle())
        .onTapGesture {
            if engine.current != nil { router.nowPlayingPresented = true }
        }
    }
}
