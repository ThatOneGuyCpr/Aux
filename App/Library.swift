import SwiftUI
import Foundation
import Network
import SwiftData

/// Wi-Fi or cellular, for auto-download.
final class NetworkStatus: @unchecked Sendable {
    static let shared = NetworkStatus()
    private let monitor = NWPathMonitor()
    private let lock = NSLock()
    private var _onWiFi = false
    private var listeners: [@Sendable () -> Void] = []

    var isOnWiFi: Bool {
        lock.lock(); defer { lock.unlock() }
        return _onWiFi
    }

    func onChange(_ action: @escaping @Sendable () -> Void) {
        lock.lock()
        listeners.append(action)
        lock.unlock()
    }

    func start() {
        monitor.pathUpdateHandler = { [weak self] path in
            let wifi = path.status == .satisfied && !path.isExpensive && !path.isConstrained
            self?.lock.lock()
            let changed = self?._onWiFi != wifi
            self?._onWiFi = wifi
            let listeners = self?.listeners ?? []
            self?.lock.unlock()
            if changed { listeners.forEach { $0() } }
        }
        monitor.start(queue: DispatchQueue(label: "aux.network"))
    }
}

/// App-wide library settings, stored in UserDefaults.
enum LibrarySettings {
    static let archivePlayedKey = "aux.archivePlayedDays"
    static let archiveUnplayedKey = "aux.archiveUnplayedDays"
    static let wifiOnlyKey = "aux.autoDownloadWiFiOnly"
    static let perShowKey = "aux.autoDownloadCount"
    static let upNextKey = "aux.autoDownloadUpNext"
    static let deletePlayedKey = "aux.deletePlayedDays"
    static let storageLimitKey = "aux.storageLimitGB"

    /// -1 never, 0 right away, else days.
    static let archiveChoices = [-1, 0, 1, 7, 30]
    static let unplayedChoices = [-1, 7, 14, 30, 90]
    static let keepChoices = [0, 1, 3, 5, 10, 25]
    static let perShowChoices = [1, 2, 3, 5]
    static let deleteChoices = [-1, 0, 1, 7, 30]
    static let storageChoices = [0, 1, 2, 5, 10, 20]

    private static func int(_ key: String, _ fallback: Int) -> Int {
        UserDefaults.standard.object(forKey: key) as? Int ?? fallback
    }

    static var archivePlayedDays: Int { int(archivePlayedKey, -1) }
    static var archiveUnplayedDays: Int { int(archiveUnplayedKey, -1) }
    static var wifiOnly: Bool { UserDefaults.standard.object(forKey: wifiOnlyKey) as? Bool ?? true }
    static var perShow: Int { int(perShowKey, 2) }
    static var downloadUpNext: Bool { UserDefaults.standard.bool(forKey: upNextKey) }
    static var deletePlayedDays: Int { int(deletePlayedKey, 1) }
    static var storageLimitGB: Int { int(storageLimitKey, 0) }

    static func dayLabel(_ days: Int, never: String = "Never", now: String = "Right Away") -> String {
        switch days {
        case -1: never
        case 0: now
        case 1: "After 1 Day"
        case 7: "After 1 Week"
        case 14: "After 2 Weeks"
        case 30: "After 1 Month"
        case 90: "After 3 Months"
        default: "After \(days) Days"
        }
    }
}

@MainActor
enum Library {
    // MARK: Archive

    static func archive(_ episode: Episode) {
        episode.isArchived = true
        episode.archivedAt = .now
        episode.keepOutOfArchive = false
        episode.isNew = false
        episode.queueOrder = nil
        if let downloads = DownloadManager.current, downloads.item(episode) != nil { downloads.cancel(episode) }
        removeDownload(episode)
    }

    static func unarchive(_ episode: Episode) {
        episode.isArchived = false
        episode.archivedAt = nil
        // Otherwise Keep Latest would put it straight back.
        episode.keepOutOfArchive = true
    }

    private static func removeDownload(_ episode: Episode) {
        guard !episode.isBook, let url = episode.localURL else { return }
        try? FileManager.default.removeItem(at: url)
        episode.localFileName = nil
    }

    /// Runs the archive rules on every followed show. Never touches what's playing,
    /// what's queued, what's starred or what you're partway through.
    static func autoArchive(context: ModelContext, playingKey: String?) {
        let shows = (try? context.fetch(FetchDescriptor<Podcast>(predicate: #Predicate { $0.isSubscribed }))) ?? []
        let now = Date()
        for show in shows {
            let playedDays = show.archiveOverride ? show.archivePlayedDays : LibrarySettings.archivePlayedDays
            let unplayedDays = show.archiveOverride ? show.archiveUnplayedDays : LibrarySettings.archiveUnplayedDays
            let keep = show.keepLatest
            guard playedDays >= 0 || unplayedDays >= 0 || keep > 0 else { continue }

            let newestFirst = show.episodes.sorted { $0.pubDate > $1.pubDate }
            for (index, episode) in newestFirst.enumerated() where !episode.isArchived {
                if episode.key == playingKey || episode.inQueue || episode.isStarred || episode.hasProgress
                    || episode.keepOutOfArchive { continue }
                var shouldArchive = false
                if episode.isPlayed, playedDays >= 0 {
                    let since = episode.lastPlayedAt ?? episode.pubDate
                    shouldArchive = now.timeIntervalSince(since) >= Double(playedDays) * 86_400
                }
                if !episode.isPlayed, unplayedDays > 0, now.timeIntervalSince(episode.pubDate) >= Double(unplayedDays) * 86_400 {
                    shouldArchive = true
                }
                if keep > 0, index >= keep { shouldArchive = true }
                if shouldArchive { archive(episode) }
            }
        }
    }

    // MARK: Downloads

    /// Downloads the newest unplayed episodes of shows set to auto-download, and Up Next if chosen.
    static func autoDownload(context: ModelContext, downloads: DownloadManager) {
        if LibrarySettings.wifiOnly && !NetworkStatus.shared.isOnWiFi { return }
        // Stop at the storage limit. Downloading past it only means deleting and downloading again on the next refresh.
        var room = LibrarySettings.storageLimitGB > 0
            ? Int64(LibrarySettings.storageLimitGB) * 1_000_000_000 - downloads.bytesOnDisk : Int64.max
        func fetch(_ episode: Episode) {
            guard !downloads.isDownloading(episode) else { return }
            // About 128 kbps, the usual size of a podcast; an hour when the length isn't known.
            let size = Int64((episode.duration > 0 ? episode.duration : 3600) * 16_000)
            guard room > size else { return }
            room -= size
            downloads.download(episode, automatic: true)
        }
        let shows = (try? context.fetch(FetchDescriptor<Podcast>(predicate: #Predicate { $0.isSubscribed && $0.autoDownload }))) ?? []
        for show in shows {
            let wanted = show.episodes
                .filter { !$0.isPlayed && !$0.isArchived }
                .sorted { $0.pubDate > $1.pubDate }
                .prefix(LibrarySettings.perShow)
            for episode in wanted where !episode.isDownloaded && !episode.skipAutoDownload { fetch(episode) }
        }
        if LibrarySettings.downloadUpNext {
            let queued = (try? context.fetch(FetchDescriptor<Episode>(predicate: #Predicate { $0.queueOrder != nil }))) ?? []
            for episode in queued where !episode.isDownloaded && !episode.isBook && !episode.skipAutoDownload { fetch(episode) }
        }
    }

    /// Deletes played downloads after the chosen time, then trims to the storage limit,
    /// oldest played first, then oldest unplayed. Never deletes what's playing or queued.
    static func cleanUpDownloads(context: ModelContext, playingKey: String?) {
        let downloaded = (try? context.fetch(FetchDescriptor<Episode>(predicate: #Predicate { $0.localFileName != nil }))) ?? []
        let keepers = { (episode: Episode) in episode.key == playingKey || episode.inQueue }
        let now = Date()

        let days = LibrarySettings.deletePlayedDays
        if days >= 0 {
            for episode in downloaded where episode.isPlayed && !keepers(episode) {
                let since = episode.lastPlayedAt ?? .distantPast
                if now.timeIntervalSince(since) >= Double(days) * 86_400 { removeDownload(episode) }
            }
        }

        let limitGB = LibrarySettings.storageLimitGB
        guard limitGB > 0 else { return }
        let limit = Int64(limitGB) * 1_000_000_000
        let remaining = downloaded.filter { $0.localFileName != nil }
        var sizes: [String: Int64] = [:]
        var total: Int64 = 0
        for episode in remaining {
            let size = Int64((try? episode.localURL?.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            sizes[episode.key] = size
            total += size
        }
        guard total > limit else { return }
        let order = remaining.filter { !keepers($0) }.sorted { a, b in
            if a.isPlayed != b.isPlayed { return a.isPlayed }
            return (a.isPlayed ? (a.lastPlayedAt ?? .distantPast) : a.pubDate) < (b.isPlayed ? (b.lastPlayedAt ?? .distantPast) : b.pubDate)
        }
        for episode in order where total > limit {
            total -= sizes[episode.key] ?? 0
            if !episode.isPlayed { episode.skipAutoDownload = true }
            removeDownload(episode)
        }
    }

    /// Everything that runs when Aux opens or finishes a refresh.
    private static var lastMaintained: Date?

    /// Archiving and cleanup walk a lot of the library, so coming back to the app every few minutes
    /// doesn't redo them. A refresh passes `force` because it may have brought new episodes.
    static func maintain(context: ModelContext, downloads: DownloadManager, playingKey: String?, force: Bool = false) {
        if !force, let last = lastMaintained, Date().timeIntervalSince(last) < 20 * 60 { return }
        lastMaintained = Date()
        let started = Date()
        defer {
            let took = Date().timeIntervalSince(started)
            if took > 0.3 { AuxLog.warning(String(format: "Library upkeep took %.2fs", took)) }
        }
        autoArchive(context: context, playingKey: playingKey)
        cleanUpDownloads(context: context, playingKey: playingKey)
        autoDownload(context: context, downloads: downloads)
        try? context.save()
    }

    // MARK: Playlists

    static func episodes(for playlist: Playlist, context: ModelContext) -> [Episode] {
        if !playlist.isSmart {
            let keys = playlist.episodeKeys
            guard !keys.isEmpty else { return [] }
            let found = (try? context.fetch(FetchDescriptor<Episode>(predicate: #Predicate { keys.contains($0.key) }))) ?? []
            let byKey = Dictionary(found.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
            return keys.compactMap { byKey[$0] }
        }

        let rules = playlist.rules
        let cutoff = rules.releasedWithinDays > 0
            ? Date().addingTimeInterval(-Double(rules.releasedWithinDays) * 86_400) : Date.distantPast
        let unplayedOnly = rules.status == .unplayed || rules.status == .inProgress
        let candidates = (try? context.fetch(FetchDescriptor<Episode>(predicate: #Predicate {
            !$0.isArchived && $0.pubDate > cutoff && (!unplayedOnly || !$0.isPlayed)
        }))) ?? []

        let feeds = Set(rules.feedURLs)
        var matched = candidates.filter { episode in
            if feeds.isEmpty {
                guard episode.podcast?.isSubscribed == true else { return false }
            } else if !feeds.contains(episode.feedURL) {
                return false
            }
            switch rules.status {
            case .played: if !episode.isPlayed { return false }
            case .inProgress: if !episode.hasProgress { return false }
            case .unplayed, .any: break
            }
            if rules.downloadedOnly && !episode.isDownloaded { return false }
            if rules.starredOnly && !episode.isStarred { return false }
            let minutes = episode.duration / 60
            if rules.minMinutes > 0, episode.duration > 0, minutes < Double(rules.minMinutes) { return false }
            if rules.maxMinutes > 0, episode.duration > 0, minutes > Double(rules.maxMinutes) { return false }
            return true
        }
        switch rules.sort {
        case .newest: matched.sort { $0.pubDate > $1.pubDate }
        case .oldest: matched.sort { $0.pubDate < $1.pubDate }
        case .shortest: matched.sort { $0.duration < $1.duration }
        case .longest: matched.sort { $0.duration > $1.duration }
        }
        return Array(matched.prefix(max(rules.limit, 1)))
    }
}

// MARK: Settings screen

struct LibrarySettingsView: View {
    @AppStorage(LibrarySettings.wifiOnlyKey) private var wifiOnly = true
    @AppStorage(LibrarySettings.perShowKey) private var perShow = 2
    @AppStorage(LibrarySettings.upNextKey) private var downloadUpNext = false
    @AppStorage(LibrarySettings.deletePlayedKey) private var deletePlayed = 1
    @AppStorage(LibrarySettings.storageLimitKey) private var storageLimit = 0
    @AppStorage(LibrarySettings.archivePlayedKey) private var archivePlayed = -1
    @AppStorage(LibrarySettings.archiveUnplayedKey) private var archiveUnplayed = -1

    var body: some View {
        Form {
            Section {
                Picker("Episodes per Show", selection: $perShow) {
                    ForEach(LibrarySettings.perShowChoices, id: \.self) { Text("Newest \($0)").tag($0) }
                }
                Toggle("Wi-Fi Only", isOn: $wifiOnly)
                Toggle("Download Up Next", isOn: $downloadUpNext)
            } header: {
                Text("Auto-Download")
            } footer: {
                Text("Turn auto-download on per show from its Show Settings. Downloads run while Aux is open or playing, three at a time, and pick up where they stopped.")
            }

            Section {
                Picker("Delete Played Downloads", selection: $deletePlayed) {
                    ForEach(LibrarySettings.deleteChoices, id: \.self) { Text(LibrarySettings.dayLabel($0)).tag($0) }
                }
                Picker("Storage Limit", selection: $storageLimit) {
                    ForEach(LibrarySettings.storageChoices, id: \.self) { Text($0 == 0 ? "No Limit" : "\($0) GB").tag($0) }
                }
            } header: {
                Text("Download Cleanup")
            } footer: {
                Text("Over the limit, Aux deletes the oldest played downloads first, then the oldest unplayed ones. What's playing and what's in Up Next are never deleted. Audiobooks don't count.")
            }

            Section {
                Picker("Archive Played", selection: $archivePlayed) {
                    ForEach(LibrarySettings.archiveChoices, id: \.self) { Text(LibrarySettings.dayLabel($0)).tag($0) }
                }
                Picker("Archive Unplayed", selection: $archiveUnplayed) {
                    ForEach(LibrarySettings.unplayedChoices, id: \.self) { Text(LibrarySettings.dayLabel($0)).tag($0) }
                }
            } header: {
                Text("Archive")
            } footer: {
                Text("Archiving tidies old episodes out of show pages and New without deleting them. Shows can set their own rules and a Keep Latest limit in Show Settings. Starred, queued and half-played episodes are never archived.")
            }
        }
        .navigationTitle("Library")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: Badge counts

/// New and unplayed counts for every show, worked out in one background query
/// instead of each badge loading all of its show's episodes.
@MainActor
@Observable
final class BadgeCounts {
    static let shared = BadgeCounts()

    private(set) var newCounts: [String: Int] = [:]
    private(set) var unplayedCounts: [String: Int] = [:]
    @ObservationIgnored private var container: ModelContainer?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var observer: NSObjectProtocol?

    func configure(container: ModelContainer) {
        self.container = container
        observer = NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { BadgeCounts.shared.update(after: 0.6) }
        }
        update(after: 0)
    }

    func new(_ podcast: Podcast) -> Int { newCounts[podcast.feedURL] ?? 0 }
    func unplayed(_ podcast: Podcast) -> Int { unplayedCounts[podcast.feedURL] ?? 0 }

    /// Saves come in bursts (a refresh saves once per show), so wait for them to settle.
    func update(after delay: Double) {
        guard let container else { return }
        pending?.cancel()
        pending = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled else { return }
            // Made on a background thread on purpose: a model actor works on the thread type it was created on.
            let (new, unplayed) = await Task.detached(priority: .utility) {
                await BadgeCounter(modelContainer: container).counts()
            }.value
            guard !Task.isCancelled, let self else { return }
            if self.newCounts != new { self.newCounts = new }
            if self.unplayedCounts != unplayed { self.unplayedCounts = unplayed }
        }
    }
}

@ModelActor
actor BadgeCounter {
    func counts() -> ([String: Int], [String: Int]) {
        let cutoff = Date().addingTimeInterval(-30 * 86_400)
        let descriptor = FetchDescriptor<Episode>(predicate: #Predicate {
            !$0.isPlayed && ($0.isNew || $0.pubDate > cutoff)
        })
        let episodes = (try? modelContext.fetch(descriptor)) ?? []
        var new: [String: Int] = [:]
        var unplayed: [String: Int] = [:]
        for episode in episodes {
            if episode.isNew { new[episode.feedURL, default: 0] += 1 }
            if episode.pubDate > cutoff { unplayed[episode.feedURL, default: 0] += 1 }
        }
        return (new, unplayed)
    }
}
