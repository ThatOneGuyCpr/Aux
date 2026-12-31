import ActivityKit
import Foundation
import SwiftData
import UIKit
import WidgetKit

/// Keeps the widgets' copy of what's going on up to date.
@MainActor
final class WidgetFeed {
    static let shared = WidgetFeed()

    private var container: ModelContainer?
    private weak var engine: PlayerEngine?
    private var pending: Task<Void, Never>?
    private var observer: NSObjectProtocol?
    private var last = WidgetSnapshot()

    func configure(container: ModelContainer, engine: PlayerEngine) {
        self.container = container
        self.engine = engine
        last = WidgetSnapshot.load()
        observer = NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { WidgetFeed.shared.changed() }
        }
        AuxControls.shared.run = { [weak engine] command in
            guard let engine else { return }
            await Self.handle(command, engine: engine, container: container)
        }
        changed()
    }

    /// Something widgets show may be different. Changes come in bursts, so they're written once things settle.
    func changed(soon: Bool = false) {
        guard container != nil else { return }
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: .seconds(soon ? 0.2 : 1.5))
            guard !Task.isCancelled else { return }
            await self?.write()
        }
    }

    private func write() async {
        guard let container, let engine else { return }
        // Made on a background thread on purpose: a model actor works on the thread type it was created on.
        let speed = Double(engine.globalRate), bookSpeed = Double(engine.bookRate)
        var snapshot = await Task.detached(priority: .utility) {
            await WidgetReader(modelContainer: container).read(speed: speed, bookSpeed: bookSpeed)
        }.value
        if let current = engine.current {
            var item = WidgetReader.item(current)
            item.position = engine.currentTime
            if engine.duration > 0 { item.duration = engine.duration }
            snapshot.current = item
        }
        snapshot.isPlaying = engine.isPlaying
        snapshot.rate = Double(engine.rate)
        let calendar = Calendar.current
        let all = ListeningStats.shared.everywhere
        let days = all.days
        snapshot.week = (-6...0).compactMap { calendar.date(byAdding: .day, value: $0, to: calendar.startOfDay(for: .now)) }
            .map { WidgetSnapshot.Day(date: $0, seconds: days[ListeningStats.dayKey($0)]?.seconds ?? 0) }
        let week = StatsSummary(all, period: .week)
        snapshot.weekSaved = week.saved
        snapshot.weekFinished = week.finished

        // Pictures: only the ones on show, only once each.
        await fillArt(&snapshot)
        guard !Task.isCancelled else { return }
        WatchBridge.shared.update(snapshot)

        // iOS allows a widget a few dozen reloads a day, so ask only when what it draws is different.
        let changes = Self.kinds(from: last, to: snapshot)
        snapshot.updated = .now
        let toSave = snapshot
        await Task.detached(priority: .utility) { toSave.save() }.value
        last = snapshot
        for kind in changes { WidgetCenter.shared.reloadTimelines(ofKind: kind) }
    }

    /// Which widgets a change matters to.
    nonisolated static func kinds(from old: WidgetSnapshot, to new: WidgetSnapshot) -> Set<String> {
        var kinds: Set<String> = []
        // The bar moves on its own while playing; only a jump needs a new picture.
        let expected = old.position(at: .now)
        if old.current?.key != new.current?.key || old.isPlaying != new.isPlaying || old.rate != new.rate
            || old.current?.art != new.current?.art || abs(expected - (new.current?.position ?? 0)) > 45 { kinds.insert("resume") }
        if old.upNext.map(\.key) != new.upNext.map(\.key) || old.upNextCount != new.upNextCount || old.upNext.map(\.art) != new.upNext.map(\.art) {
            kinds.insert("upnext")
        }
        if old.new.map(\.key) != new.new.map(\.key) || old.newCount != new.newCount || old.new.map(\.art) != new.new.map(\.art) { kinds.insert("new") }
        if abs(old.weekSeconds - new.weekSeconds) > 300 || old.weekFinished != new.weekFinished || old.week.last?.date != new.week.last?.date {
            kinds.insert("stats")
        }
        return kinds
    }

    // MARK: Pictures

    private func fillArt(_ snapshot: inout WidgetSnapshot) async {
        func filled(_ item: WidgetSnapshot.Item) async -> WidgetSnapshot.Item {
            var item = item
            guard let url = item.art else { return item }
            item.art = await Self.art(url)
            item.tint = await ImageCache.shared.tint(url).map { UIColor($0) }.flatMap(Self.rgb)
            return item
        }
        if let current = snapshot.current { snapshot.current = await filled(current) }
        for index in snapshot.upNext.indices { snapshot.upNext[index] = await filled(snapshot.upNext[index]) }
        for index in snapshot.new.indices { snapshot.new[index] = await filled(snapshot.new[index]) }
        let used = Set(([snapshot.current].compactMap { $0 } + snapshot.upNext + snapshot.new).compactMap(\.art))
        Task.detached(priority: .background) { Self.tidy(keeping: used) }
    }

    /// Saves a small copy of a picture where widgets can read it, and returns its name.
    static func art(_ url: String) async -> String? {
        // Custom artwork gets a new file name each time it changes, so a name always means one picture.
        let name = AuxLogName.short(url) + ".jpg"
        let file = AuxShared.artworkFolder.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: file.path) { return name }
        guard let image = await ImageCache.shared.image(url, size: .small) else { return nil }
        return await Task.detached(priority: .utility) { () -> String? in
            // Widgets have about 30 MB to work with, so keep these little.
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let side = CGSize(width: 200, height: 200)
            let data = UIGraphicsImageRenderer(size: side, format: format).jpegData(withCompressionQuality: 0.85) { _ in
                image.draw(in: CGRect(origin: .zero, size: side))
            }
            return (try? data.write(to: file, options: .atomic)) == nil ? nil : name
        }.value
    }

    nonisolated private static func tidy(keeping used: Set<String>) {
        let folder = AuxShared.artworkFolder
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where !used.contains(file.lastPathComponent) {
            let age = -((try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .now).timeIntervalSinceNow
            if age > 7 * 86_400 { try? FileManager.default.removeItem(at: file) }
        }
    }

    private static func rgb(_ color: UIColor) -> Int? {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard color.getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        let part = { (value: CGFloat) in Int((min(max(value, 0), 1) * 255).rounded()) }
        return part(r) << 16 | part(g) << 8 | part(b)
    }

    // MARK: Buttons

    private static func handle(_ command: AuxControls.Command, engine: PlayerEngine, container: ModelContainer) async {
        switch command {
        case .playPause: engine.togglePlayPause()
        case .skipForward: engine.skipForward()
        case .skipBack: engine.skipBack()
        case .play(let key):
            if let episode = AuxLibrary.episode(key, in: container.mainContext) { engine.play(episode) }
        case .addToSleepTimer(let minutes): engine.extendSleepTimer(minutes: minutes)
        case .cancelSleepTimer: engine.setSleepTimer(.off)
        case .pauseDownloads: break
        }
        // Whoever pressed the button is looking at the widget.
        WidgetFeed.shared.pending?.cancel()
        await WidgetFeed.shared.write()
    }
}

/// Finds things by key, for links, widgets, Siri, CarPlay and the watch.
@MainActor
enum AuxLibrary {
    static func episode(_ key: String, in context: ModelContext) -> Episode? {
        var descriptor = FetchDescriptor<Episode>(predicate: #Predicate { $0.key == key })
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    /// Up Next, in order.
    static func upNext(in context: ModelContext) -> [Episode] {
        ((try? context.fetch(FetchDescriptor<Episode>(predicate: #Predicate { $0.queueOrder != nil }))) ?? [])
            .sorted { ($0.queueOrder ?? 0) < ($1.queueOrder ?? 0) }
    }

    /// New episodes from shows you follow, newest first.
    static func new(in context: ModelContext, limit: Int = 40) -> [Episode] {
        var descriptor = FetchDescriptor<Episode>(predicate: #Predicate { $0.isNew && !$0.isPlayed && !$0.isArchived },
                                                  sortBy: [SortDescriptor(\.pubDate, order: .reverse)])
        descriptor.fetchLimit = limit * 2
        return Array(((try? context.fetch(descriptor)) ?? []).filter { $0.podcast?.isSubscribed == true }.prefix(limit))
    }

    static func shows(in context: ModelContext) -> [Podcast] {
        ((try? context.fetch(FetchDescriptor<Podcast>(predicate: #Predicate { $0.isSubscribed && !$0.isAudiobook }))) ?? [])
            .sorted { ($0.latestEpisodeDate ?? .distantPast) > ($1.latestEpisodeDate ?? .distantPast) }
    }

    /// Books, the one you're in the middle of first.
    static func books(in context: ModelContext) -> [Podcast] {
        ((try? context.fetch(FetchDescriptor<Podcast>(predicate: #Predicate { $0.isAudiobook }))) ?? []).sorted { a, b in
            let x = a.episodes.first, y = b.episodes.first
            if (x?.isPlayed ?? false) != (y?.isPlayed ?? false) { return y?.isPlayed ?? false }
            return (x?.lastPlayedAt ?? a.subscribedAt ?? .distantPast) > (y?.lastPlayedAt ?? b.subscribedAt ?? .distantPast)
        }
    }

    static func playlists(in context: ModelContext) -> [Playlist] {
        (try? context.fetch(FetchDescriptor<Playlist>(sortBy: [SortDescriptor(\.sortIndex)]))) ?? []
    }

    static func downloaded(in context: ModelContext) -> [Episode] {
        (try? context.fetch(FetchDescriptor<Episode>(predicate: #Predicate { $0.localFileName != nil && !$0.isPlayed },
                                                     sortBy: [SortDescriptor(\.pubDate, order: .reverse)]))) ?? []
    }

    static func starred(in context: ModelContext) -> [Episode] {
        (try? context.fetch(FetchDescriptor<Episode>(predicate: #Predicate { $0.isStarred },
                                                     sortBy: [SortDescriptor(\.pubDate, order: .reverse)]))) ?? []
    }
}

enum AuxLogName {
    /// A short, stable file name for a longer address.
    static func short(_ text: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return String(hash, radix: 36)
    }
}

@ModelActor
actor WidgetReader {
    func read(speed: Double, bookSpeed: Double) -> WidgetSnapshot {
        var snapshot = WidgetSnapshot()
        let queued = ((try? modelContext.fetch(FetchDescriptor<Episode>(predicate: #Predicate { $0.queueOrder != nil }))) ?? [])
            .sorted { ($0.queueOrder ?? 0) < ($1.queueOrder ?? 0) }
        snapshot.upNext = queued.prefix(7).map(Self.item)
        snapshot.upNextCount = queued.count
        snapshot.upNextSeconds = queued.reduce(0) { total, episode in
            let rate = Double(episode.podcast?.customSpeed ?? 0)
            return total + episode.remaining / (rate > 0 ? rate : episode.isBook ? bookSpeed : speed)
        }
        let descriptor = FetchDescriptor<Episode>(predicate: #Predicate { $0.isNew && !$0.isPlayed && !$0.isArchived },
                                                  sortBy: [SortDescriptor(\.pubDate, order: .reverse)])
        let new = ((try? modelContext.fetch(descriptor)) ?? []).filter { $0.podcast?.isSubscribed == true }
        snapshot.new = new.prefix(4).map(Self.item)
        snapshot.newCount = new.count
        snapshot.newToday = new.filter { Calendar.current.isDateInToday($0.pubDate) }.count
        return snapshot
    }

    /// `art` holds the picture's web address here; WidgetFeed swaps it for a file name.
    nonisolated static func item(_ episode: Episode) -> WidgetSnapshot.Item {
        WidgetSnapshot.Item(key: episode.key, title: episode.title, show: episode.showTitle, art: episode.artwork, tint: nil,
                            duration: episode.duration, position: episode.position, date: episode.pubDate, isBook: episode.isBook)
    }
}

// MARK: Live Activities

/// Starts, updates and ends Aux's Live Activities.
@MainActor
final class ActivityKeeper {
    static let shared = ActivityKeeper()

    static let downloadsKey = "aux.activityDownloads"
    static let sleepKey = "aux.activitySleep"

    private var downloads: Activity<DownloadsActivity>?
    private var sleep: Activity<SleepActivity>?
    /// Everything asked for since the queue was last empty.
    private var batch: [String: Entry] = [:]
    private var started = Date()
    private var lastPush = Date.distantPast
    private var lastState: DownloadsActivity.ContentState?

    struct Entry {
        var bytes: Int64
        var fraction = 0.0
        var done = false
        var failed = false
        var art: String?
    }

    private func on(_ key: String) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? true && ActivityAuthorizationInfo().areActivitiesEnabled
    }

    /// Left over from a session iOS ended.
    func cleanUp() {
        Task {
            for old in Activity<DownloadsActivity>.activities { await old.end(nil, dismissalPolicy: .immediate) }
            for old in Activity<SleepActivity>.activities { await old.end(nil, dismissalPolicy: .immediate) }
        }
    }

    // MARK: Downloads

    func downloadAsked(_ key: String, seconds: Double, art: String?) {
        if batch.isEmpty || batch.values.allSatisfy({ $0.done || $0.failed }) {
            batch = [:]
            started = .now
        }
        // About 128 kbps until the server says how big it is.
        batch[key] = Entry(bytes: Int64((seconds > 0 ? seconds : 3600) * 16_000), art: art)
        pushDownloads()
    }

    func downloadMoved(_ key: String, fraction: Double, bytes: Int64?) {
        guard batch[key] != nil else { return }
        batch[key]?.fraction = fraction
        if let bytes, bytes > 0 { batch[key]?.bytes = bytes }
        // iOS limits how often these can change.
        if Date().timeIntervalSince(lastPush) > 2 { pushDownloads() }
    }

    func downloadEnded(_ key: String, saved: Bool) {
        guard batch[key] != nil else { return }
        batch[key]?.done = saved
        batch[key]?.failed = !saved
        batch[key]?.fraction = saved ? 1 : 0
        pushDownloads()
    }

    func downloadCancelled(_ key: String) {
        guard batch.removeValue(forKey: key) != nil else { return }
        pushDownloads()
    }

    private func pushDownloads() {
        lastPush = .now
        let entries = batch
        let waiting = LibrarySettings.wifiOnly && !NetworkStatus.shared.isOnWiFi && !entries.isEmpty
        var state = Self.state(entries, started: started, waiting: waiting)
        // One quick download doesn't need a banner of its own.
        guard on(Self.downloadsKey), entries.count >= 2 || downloads != nil else { return }
        Task {
            var names: [String] = []
            for entry in entries.values where entry.done { if let url = entry.art, let name = await WidgetFeed.art(url) { names.append(name) } }
            state.saved = names.sorted()
            await show(state)
        }
    }

    nonisolated static func state(_ entries: [String: Entry], started: Date, waiting: Bool) -> DownloadsActivity.ContentState {
        let total = entries.values.reduce(Int64(0)) { $0 + ($1.failed ? 0 : $1.bytes) }
        let done = entries.values.reduce(Int64(0)) { $0 + ($1.failed ? 0 : Int64(Double($1.bytes) * $1.fraction)) }
        var ends: Date?
        let elapsed = Date().timeIntervalSince(started)
        if elapsed > 4, done > 0, done < total { ends = Date().addingTimeInterval(elapsed / Double(done) * Double(total - done)) }
        return DownloadsActivity.ContentState(done: entries.values.filter(\.done).count, total: entries.count, bytesDone: done, bytesTotal: total,
                                              ends: ends, saved: [], waitingForWiFi: waiting, failed: entries.values.filter(\.failed).count)
    }

    private func show(_ state: DownloadsActivity.ContentState) async {
        guard state != lastState else { return }
        lastState = state
        let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(600))
        if state.total == 0 {
            await downloads?.end(nil, dismissalPolicy: .immediate)
            downloads = nil
        } else if state.finished {
            await downloads?.end(content, dismissalPolicy: .after(.now.addingTimeInterval(15 * 60)))
            downloads = nil
        } else if let downloads {
            await downloads.update(content)
        } else {
            downloads = try? Activity.request(attributes: DownloadsActivity(startedAt: started), content: content)
        }
    }

    // MARK: Sleep timer

    /// Call whenever the timer, the speed or playing changes.
    func sleepChanged(_ engine: PlayerEngine) {
        guard engine.sleepTimer != .off, on(Self.sleepKey) else {
            guard let old = sleep else { return }
            sleep = nil
            Task { await old.end(nil, dismissalPolicy: .immediate) }
            return
        }
        let headline: String
        switch engine.sleepTimer {
        case .endOfChapter: headline = engine.currentChapter.map { "Stops after \($0.title)" } ?? "Stops after this chapter"
        case .endOfEpisode: headline = engine.isPlayingBook ? "Stops at the end of the book" : "Stops after this episode"
        default: headline = "Sleep timer"
        }
        // A timed one runs out whether or not anything plays; the others only move while something does.
        var ends: Date?
        if case .at(let date) = engine.sleepTimer { ends = date } else if engine.isPlaying { ends = engine.secondsUntilSleep.map { Date().addingTimeInterval($0) } }
        let art = engine.current?.artwork
        Task {
            var name: String?
            if let art { name = await WidgetFeed.art(art) }
            let content = ActivityContent(state: SleepActivity.ContentState(ends: ends, headline: headline, art: name),
                                          staleDate: ends?.addingTimeInterval(60))
            if let sleep {
                await sleep.update(content)
            } else if engine.sleepTimer != .off {
                sleep = try? Activity.request(attributes: SleepActivity(startedAt: .now), content: content)
            }
        }
    }
}
