import Foundation
import Observation
import SwiftData
import SwiftUI
import WatchConnectivity

/// The phone's side of the watch app: tells it what's playing, does what it asks, and copies episodes over.
@MainActor
@Observable
final class WatchBridge: NSObject {
    static let shared = WatchBridge()

    static let keepKey = "aux.watchKeep"
    private static let pickedKey = "aux.watchPicked"
    private static let sentKey = "aux.watchSent"
    private static let artKey = "aux.watchArt"
    static let keepChoices = [0, 1, 3, 5, 10]

    private(set) var hasWatchApp = false
    /// Episodes you sent yourself, on top of the ones kept from Up Next.
    private(set) var picked: [String] = UserDefaults.standard.stringArray(forKey: pickedKey) ?? []
    /// Copied, going by what the watch has confirmed.
    private(set) var sent: Set<String> = Set(UserDefaults.standard.stringArray(forKey: sentKey) ?? [])
    private(set) var copying: [String: Double] = [:]

    @ObservationIgnored private var session: WCSession?
    @ObservationIgnored private var lastState: WatchState?
    @ObservationIgnored private var watching: [NSKeyValueObservation] = []

    static var keep: Int { UserDefaults.standard.integer(forKey: keepKey) }

    func start() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
        self.session = session
    }

    func isOnWatch(_ episode: Episode) -> Bool { picked.contains(episode.key) || sent.contains(episode.key) || copying[episode.key] != nil }

    func send(_ episode: Episode) {
        guard !picked.contains(episode.key) else { return }
        picked.append(episode.key)
        UserDefaults.standard.set(picked, forKey: Self.pickedKey)
        if !episode.isDownloaded, !episode.isBook { AuxCore.downloads.download(episode) }
        refresh()
    }

    func remove(_ episode: Episode) {
        picked.removeAll { $0 == episode.key }
        UserDefaults.standard.set(picked, forKey: Self.pickedKey)
        refresh()
    }

    /// Called with every new widget snapshot, which already holds most of what the watch wants.
    func update(_ snapshot: WidgetSnapshot) {
        guard let session, session.activationState == .activated, session.isWatchAppInstalled, let engine = AuxCore.engine else { return }
        var state = WatchState(snapshot: snapshot, skipBack: engine.skipBackSeconds, skipForward: engine.skipForwardSeconds,
                               chapter: engine.currentChapter?.title, adPlaying: engine.currentAd != nil,
                               sleepEnds: engine.secondsUntilSleep.map { Date().addingTimeInterval($0) }, sleepOn: engine.sleepTimer != .off)
        state.onWatch = wanted().map { .init(item: WidgetReader.item($0), fraction: sent.contains($0.key) ? 1 : copying[$0.key] ?? 0) }
        for index in state.onWatch.indices {
            // The picture's file name, not its address.
            state.onWatch[index].item.art = state.onWatch[index].item.art.map { AuxLogName.short($0) + ".jpg" }
        }
        sendPictures(for: state)
        copyEpisodes()
        guard state != lastState else { return }
        lastState = state
        try? session.updateApplicationContext([WatchLink.contextKey: WatchLink.pack(state)])
        if session.isReachable { session.sendMessage([WatchLink.contextKey: WatchLink.pack(state)], replyHandler: nil) }
    }

    func refresh() { WidgetFeed.shared.changed(soon: true) }

    /// Picked ones first, then the top of Up Next. Played ones make room for the next.
    private func wanted() -> [Episode] {
        let context = AuxCore.context
        var episodes = picked.compactMap { AuxLibrary.episode($0, in: context) }.filter { !$0.isPlayed }
        for episode in AuxLibrary.upNext(in: context).prefix(Self.keep) where !episodes.contains(where: { $0.key == episode.key }) { episodes.append(episode) }
        return episodes
    }

    private func copyEpisodes() {
        guard let session else { return }
        let wanted = wanted(), keys = Set(wanted.map(\.key))
        for gone in sent.subtracting(keys) {
            session.transferUserInfo([WatchLink.removeKey: gone])
            sent.remove(gone)
        }
        UserDefaults.standard.set(Array(sent), forKey: Self.sentKey)
        for transfer in session.outstandingFileTransfers {
            if let key = transfer.file.metadata?["key"] as? String, !keys.contains(key) { transfer.cancel(); copying[key] = nil }
        }
        for episode in wanted where !sent.contains(episode.key) && copying[episode.key] == nil {
            guard episode.isDownloaded, let file = episode.localURL else {
                // Kept from Up Next but not here yet: get it, politely.
                if !episode.isBook, !AuxCore.downloads.isDownloading(episode) { AuxCore.downloads.download(episode, automatic: true) }
                continue
            }
            var item = WidgetReader.item(episode)
            item.art = item.art.map { AuxLogName.short($0) + ".jpg" }
            let transfer = session.transferFile(file, metadata: ["key": episode.key, WatchLink.itemKey: WatchLink.pack(item)])
            copying[episode.key] = 0
            let key = episode.key
            watching.append(transfer.progress.observe(\.fractionCompleted) { progress, _ in
                let fraction = progress.fractionCompleted
                Task { @MainActor in
                    guard let old = WatchBridge.shared.copying[key], abs(fraction - old) >= 0.05 else { return }
                    WatchBridge.shared.copying[key] = fraction
                    WatchBridge.shared.refresh()
                }
            })
        }
        if copying.isEmpty { watching = [] }
    }

    private func sendPictures(for state: WatchState) {
        guard let session else { return }
        var had = Set(UserDefaults.standard.stringArray(forKey: Self.artKey) ?? [])
        let names = Set(([state.snapshot.current].compactMap { $0 } + state.snapshot.upNext + state.onWatch.map(\.item)).compactMap(\.art))
        for name in names.subtracting(had) {
            let file = AuxShared.artworkFolder.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            session.transferFile(file, metadata: [WatchLink.artKey: name])
            had.insert(name)
        }
        UserDefaults.standard.set(Array(had), forKey: Self.artKey)
    }

    // MARK: From the watch

    private func run(_ command: WatchLink.Command) async {
        guard let engine = AuxCore.engine else { return }
        switch command {
        case .refresh: break
        case .playPause: engine.togglePlayPause()
        case .skipBack: engine.skipBack()
        case .skipForward: engine.skipForward()
        case .skipAd: engine.skipAd()
        case .bookmark: _ = try? await BookmarkIntent().perform()
        case .play(let key): if let episode = AuxLibrary.episode(key, in: AuxCore.context) { engine.play(episode) }
        case .speed(let speed): engine.setRate(Float(speed))
        case .sleep(let minutes): engine.setSleepTimer(minutes: minutes)
        case .sleepEndOfChapter: engine.setSleepTimer(engine.chapters.isEmpty ? .endOfEpisode : .endOfChapter)
        case .sleepOff: engine.setSleepTimer(.off)
        }
        lastState = nil
        refresh()
    }

    /// Something was played on the watch. The later of the two wins.
    static func take(_ progress: WatchProgress, context: ModelContext, engine: PlayerEngine?) {
        guard let episode = AuxLibrary.episode(progress.key, in: context), (episode.lastPlayedAt ?? .distantPast) < progress.at else { return }
        let current = engine?.isCurrent(episode) == true
        guard !(current && engine?.isPlaying == true) else { return }
        episode.lastPlayedAt = progress.at
        episode.isNew = false
        if progress.played {
            if !episode.isPlayed { ListeningStats.shared.recordFinish(feedURL: episode.feedURL) }
            engine?.markPlayed(episode)
            episode.lastPlayedAt = progress.at
        } else {
            episode.isPlayed = false
            if current { engine?.seek(to: progress.position) }
            episode.position = progress.position
        }
        if progress.listened > 0 {
            ListeningStats.shared.add(wall: progress.listened, content: progress.listened, rate: 1, feedURL: episode.feedURL, showTitle: episode.showTitle)
        }
        try? context.save()
    }
}

extension WatchBridge: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        let installed = session.isWatchAppInstalled
        Task { @MainActor in
            self.hasWatchApp = installed
            self.refresh()
        }
    }
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    // Switched to a different watch: start over with that one.
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        Task { @MainActor in
            self.sent = []
            self.copying = [:]
            for key in [Self.sentKey, Self.artKey] { UserDefaults.standard.removeObject(forKey: key) }
            WCSession.default.activate()
        }
    }
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        let installed = session.isWatchAppInstalled
        Task { @MainActor in
            self.hasWatchApp = installed
            self.lastState = nil
            self.refresh()
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        let command = WatchLink.unpack(WatchLink.Command.self, message[WatchLink.commandKey])
        replyHandler([:])
        Task { @MainActor in if let command { await self.run(command) } }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo info: [String: Any]) {
        let progress = WatchLink.unpack(WatchProgress.self, info[WatchLink.progressKey])
        let command = WatchLink.unpack(WatchLink.Command.self, info[WatchLink.commandKey])
        Task { @MainActor in
            if let progress { Self.take(progress, context: AuxCore.context, engine: AuxCore.engine) }
            if let command { await self.run(command) }
        }
    }

    nonisolated func session(_ session: WCSession, didFinish transfer: WCSessionFileTransfer, error: Error?) {
        guard let key = transfer.file.metadata?["key"] as? String else { return }
        let failed = error?.localizedDescription
        Task { @MainActor in
            self.copying[key] = nil
            if let failed { AuxLog.warning("Copy to watch failed: \(failed)") } else { self.sent.insert(key) }
            UserDefaults.standard.set(Array(self.sent), forKey: Self.sentKey)
            self.refresh()
        }
    }
}

struct WatchSettingsView: View {
    @AppStorage(WatchBridge.keepKey) private var keep = 0
    @Environment(\.modelContext) private var context
    private var bridge: WatchBridge { .shared }

    var body: some View {
        Form {
            Section {
                Picker("From Up Next", selection: $keep) {
                    ForEach(WatchBridge.keepChoices, id: \.self) { Text($0 == 0 ? "Off" : $0 == 1 ? "First Episode" : "First \($0)").tag($0) }
                }
            } header: {
                Text("Keep on Watch")
            } footer: {
                Text("Copies the top of Up Next to your watch, so you can leave the phone behind. Send anything else from an episode's menu. Copying is quickest with the watch on its charger, and played episodes are removed to make room.")
            }
            let picked = bridge.picked.compactMap { AuxLibrary.episode($0, in: context) }
            if !picked.isEmpty {
                Section("Sent by You") {
                    ForEach(picked) { episode in
                        HStack(spacing: 12) {
                            ArtworkView(url: episode.artwork, cornerRadius: 6).frame(width: 40, height: 40)
                            VStack(alignment: .leading) {
                                Text(episode.title).lineLimit(1)
                                Text(status(episode)).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        .swipeActions { Button("Remove", role: .destructive) { bridge.remove(episode) } }
                    }
                }
            }
        }
        .navigationTitle("Apple Watch")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: keep) { bridge.refresh() }
    }

    private func status(_ episode: Episode) -> String {
        if bridge.sent.contains(episode.key) { return "On your watch" }
        if let fraction = bridge.copying[episode.key] { return "Copying · \(Int(fraction * 100))%" }
        return episode.isDownloaded ? "Waiting to copy" : "Downloading first"
    }
}
