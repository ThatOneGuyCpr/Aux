import SwiftUI

@main
struct AuxWatchApp: App {
    @State private var model = WatchModel()

    var body: some Scene {
        WindowGroup {
            WatchRoot().environment(model)
        }
    }
}

struct WatchRoot: View {
    @Environment(WatchModel.self) private var model
    @State private var page = 0

    var body: some View {
        TabView(selection: $page) {
            NavigationStack { NowPlayingPage() }.tag(0)
            NavigationStack { UpNextPage(page: $page) }.tag(1)
            NavigationStack { OnWatchPage(page: $page) }.tag(2)
        }
        .tabViewStyle(.verticalPage)
        .onOpenURL { url in page = url.host() == "upnext" || url.host() == "new" ? 1 : 0 }
        #if DEBUG
        .onAppear { page = ProcessInfo.processInfo.environment["AUX_PAGE"].flatMap(Int.init) ?? 0 }
        #endif
    }
}
