import Foundation
import Observation
import WatchConnectivity
import WatchKit
import WidgetKit

/// The watch's copy of what's going on, whether the phone or the watch itself is playing.
@MainActor
@Observable
final class WatchModel: NSObject {
    private(set) var state = WatchState()
    private(set) var reachable = false
    /// Episodes whose audio is here.
    private(set) var stored: [StoredEpisode] = []
    let player = WatchPlayer()

    struct StoredEpisode: Codable, Identifiable, Equatable {
        var item: WidgetSnapshot.Item
        var file: String
        var id: String { item.key }
    }

    @ObservationIgnored private var session: WCSession?
    private static let stateURL = AuxShared.container.appendingPathComponent("watchstate.json")
    private static let storedURL = AuxShared.container.appendingPathComponent("watchepisodes.json")
    static var audioFolder: URL {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Audio", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    override init() {
        super.init()
        #if DEBUG
        if ProcessInfo.processInfo.environment["AUX_PAGE"] != nil {
            fillDemo()
            return
        }
        #endif
        if let data = try? Data(contentsOf: Self.stateURL), let saved = try? JSONDecoder().decode(WatchState.self, from: data) { state = saved }
        if let data = try? Data(contentsOf: Self.storedURL), let saved = try? JSONDecoder().decode([StoredEpisode].self, from: data) {
            stored = saved.filter { FileManager.default.fileExists(atPath: Self.audioFolder.appendingPathComponent($0.file).path) }
        }
        player.onProgress = { [weak self] in self?.report($0) }
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
        self.session = session
    }

    // MARK: What to show

    /// Playing from the watch itself, rather than being a remote for the phone.
    var local: Bool { player.item != nil }
    var item: WidgetSnapshot.Item? { player.item ?? state.snapshot.current }
    var playing: Bool { local ? player.playing : state.snapshot.isPlaying }
    var rate: Double { local ? player.rate : state.snapshot.rate }

    func position(at date: Date) -> Double { local ? player.position : state.snapshot.position(at: date) }

    // MARK: Doing things

    func playPause() {
        WKInterfaceDevice.current().play(.click)
        if local { player.toggle() } else {
            // Show it right away; the phone's answer follows.
            state.snapshot.current?.position = state.snapshot.position(at: .now)
            state.snapshot.updated = .now
            state.snapshot.isPlaying.toggle()
            send(.playPause)
        }
    }

    func skip(forward: Bool) {
        let seconds = Double(forward ? state.skipForward : -state.skipBack)
        if local { player.seek(by: seconds) } else {
            state.snapshot.current?.position = max(state.snapshot.position(at: .now) + seconds, 0)
            state.snapshot.updated = .now
            send(forward ? .skipForward : .skipBack)
        }
    }

    func setSpeed(_ speed: Double) {
        if local { player.rate = speed } else {
            state.snapshot.rate = speed
            send(.speed(speed))
        }
    }

    func bookmark() {
        WKInterfaceDevice.current().play(.success)
        send(.bookmark, later: true)
    }

    /// From the watch when it's here, otherwise on the phone.
    func play(_ item: WidgetSnapshot.Item) {
        if let here = stored.first(where: { $0.item.key == item.key }) {
            if state.snapshot.isPlaying { send(.playPause) }
            player.play(here)
        } else {
            player.stop()
            send(.play(key: item.key))
        }
    }

    /// Hands the watch back to being a remote.
    func backToPhone() { player.stop() }

    func send(_ command: WatchLink.Command, later: Bool = false) {
        guard let session, session.activationState == .activated else { return }
        let message = [WatchLink.commandKey: WatchLink.pack(command)]
        if session.isReachable {
            session.sendMessage(message, replyHandler: { _ in }, errorHandler: { _ in if later { session.transferUserInfo(message) } })
        } else if later {
            session.transferUserInfo(message)
        }
    }

    private func report(_ progress: WatchProgress) {
        if let index = stored.firstIndex(where: { $0.item.key == progress.key }) {
            stored[index].item.position = progress.played ? 0 : progress.position
            saveStored()
        }
        session?.transferUserInfo([WatchLink.progressKey: WatchLink.pack(progress)])
    }

    // MARK: Taking things in

    fileprivate func take(_ new: WatchState) {
        state = new
        try? JSONEncoder().encode(new).write(to: Self.stateURL, options: .atomic)
        new.snapshot.save()
        WidgetCenter.shared.reloadAllTimelines()
        // The phone moved on in something that's stored here: start from there next time.
        for entry in new.onWatch {
            if let index = stored.firstIndex(where: { $0.item.key == entry.item.key }), player.item?.key != entry.item.key {
                stored[index].item.position = entry.item.position
            }
        }
        saveStored()
    }

    fileprivate func keep(_ item: WidgetSnapshot.Item, file: String) {
        stored.removeAll { $0.item.key == item.key }
        stored.append(StoredEpisode(item: item, file: file))
        saveStored()
    }

    fileprivate func remove(_ key: String) {
        guard let index = stored.firstIndex(where: { $0.item.key == key }) else { return }
        if player.item?.key == key { player.stop() }
        try? FileManager.default.removeItem(at: Self.audioFolder.appendingPathComponent(stored[index].file))
        stored.remove(at: index)
        saveStored()
    }

    private func saveStored() { try? JSONEncoder().encode(stored).write(to: Self.storedURL, options: .atomic) }

    #if DEBUG
    private func fillDemo() {
        state.snapshot = .sample
        state.snapshot.isPlaying = true
        state.snapshot.rate = 1.2
        state.onWatch = state.snapshot.upNext.prefix(3).enumerated().map { .init(item: $0.element, fraction: $0.offset < 2 ? 1 : 0.68) }
        stored = state.onWatch.prefix(2).map { StoredEpisode(item: $0.item, file: "x") }
    }
    #endif
}

extension WatchModel: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activation: WCSessionActivationState, error: Error?) {
        let reachable = session.isReachable
        let state = WatchLink.unpack(WatchState.self, session.receivedApplicationContext[WatchLink.contextKey])
        Task { @MainActor in
            self.reachable = reachable
            if let state { self.take(state) }
            self.send(.refresh)
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor in
            self.reachable = reachable
            if reachable { self.send(.refresh) }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) { receive(context) }
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) { receive(message) }

    nonisolated private func receive(_ message: [String: Any]) {
        guard let state = WatchLink.unpack(WatchState.self, message[WatchLink.contextKey]) else { return }
        Task { @MainActor in self.take(state) }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo info: [String: Any]) {
        guard let key = info[WatchLink.removeKey] as? String else { return }
        Task { @MainActor in self.remove(key) }
    }

    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        // The file goes away when this returns, so move it here.
        if let name = file.metadata?[WatchLink.artKey] as? String {
            let target = AuxShared.artworkFolder.appendingPathComponent((name as NSString).lastPathComponent)
            try? FileManager.default.removeItem(at: target)
            try? FileManager.default.moveItem(at: file.fileURL, to: target)
            return
        }
        guard let item = WatchLink.unpack(WidgetSnapshot.Item.self, file.metadata?[WatchLink.itemKey]) else { return }
        let name = UUID().uuidString + "." + (file.fileURL.pathExtension.isEmpty ? "mp3" : file.fileURL.pathExtension)
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Audio", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard (try? FileManager.default.moveItem(at: file.fileURL, to: folder.appendingPathComponent(name))) != nil else { return }
        Task { @MainActor in self.keep(item, file: name) }
    }
}
