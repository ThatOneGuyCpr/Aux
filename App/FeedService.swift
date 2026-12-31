import CryptoKit
import Foundation
import SwiftData

/// Network side of feeds. Runs off the main actor.
enum FeedFetcher {
    enum Outcome: Sendable {
        case notModified
        case feed(ParsedFeed, etag: String?, lastModified: String?)
    }

    static let userAgent = "Aux/1.0 (iPhone podcast app)"

    /// Turns pasted links (feed://, pcast://, missing scheme) into a fetchable https URL.
    static func normalize(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["feed://", "pcast://", "itpc://", "podcast://"] where s.lowercased().hasPrefix(prefix) {
            s = "https://" + s.dropFirst(prefix.count)
        }
        if !s.lowercased().hasPrefix("http://") && !s.lowercased().hasPrefix("https://") {
            s = "https://" + s
        }
        guard let url = URL(string: s), let host = url.host, host.contains(".") else { return nil }
        return url.absoluteString
    }

    /// `knownHash` is the last copy's fingerprint: feeds without ETags often send the same bytes every time,
    /// and those are skipped without parsing or touching the library.
    static func fetch(_ urlString: String, etag: String? = nil, lastModified: String? = nil,
                      knownHash: String? = nil) async throws -> Outcome {
        guard let url = URL(string: urlString) else { throw FeedError.badURL }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        if let lastModified { request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since") }

        let (data, response) = try await URLSession.shared.data(for: request)
        let http = response as? HTTPURLResponse
        if let http {
            if http.statusCode == 304 { return .notModified }
            guard (200..<300).contains(http.statusCode) else { throw FeedError.http(http.statusCode) }
        }
        let hash = SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined()
        if let knownHash, !knownHash.isEmpty, knownHash == hash { return .notModified }
        let parser = FeedParser()
        var parsed = try parser.parse(data)
        // A feed that broke off partway keeps what was readable, but isn't remembered as up to date.
        if parser.endedEarly { return .feed(parsed, etag: nil, lastModified: nil) }
        parsed.contentHash = hash
        return .feed(parsed,
                     etag: http?.value(forHTTPHeaderField: "ETag"),
                     lastModified: http?.value(forHTTPHeaderField: "Last-Modified"))
    }
}

/// Database side of feeds: subscribing, previews from the store, refreshing.
@MainActor
enum FeedService {
    private static let lastRefreshKey = "auxLastRefreshAll"

    static func existing(_ url: String, in context: ModelContext) -> Podcast? {
        var descriptor = FetchDescriptor<Podcast>(predicate: #Predicate { $0.feedURL == url })
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    @discardableResult
    static func subscribe(_ raw: String, context: ModelContext) async throws -> Podcast {
        guard let url = FeedFetcher.normalize(raw) else { throw FeedError.badURL }
        if let podcast = existing(url, in: context) {
            follow(podcast)
            if podcast.episodes.isEmpty { try await refresh(podcast, context: context, force: true) }
            return podcast
        }
        guard case let .feed(parsed, etag, lastModified) = try await FeedFetcher.fetch(url) else {
            throw FeedError.notAFeed
        }
        let podcast = existing(url, in: context) ?? insertPodcast(url, context: context)
        follow(podcast)
        podcast.etag = etag
        podcast.lastModified = lastModified
        podcast.lastRefreshed = .now
        await apply(parsed, to: podcast, context: context)
        try? context.save()
        return podcast
    }

    /// Loads a store show without following it, so its page can be browsed.
    static func preview(_ show: StoreShow, context: ModelContext) async throws -> Podcast {
        guard let raw = show.feedURL else { throw FeedError.noFeedURL }
        guard let url = FeedFetcher.normalize(raw) else { throw FeedError.badURL }
        if let podcast = existing(url, in: context), !podcast.episodes.isEmpty { return podcast }
        guard case let .feed(parsed, etag, lastModified) = try await FeedFetcher.fetch(url) else {
            throw FeedError.notAFeed
        }
        let podcast = existing(url, in: context) ?? insertPodcast(url, context: context)
        podcast.storeID = show.id
        podcast.etag = etag
        podcast.lastModified = lastModified
        podcast.lastRefreshed = .now
        await apply(parsed, to: podcast, context: context)
        if podcast.category.isEmpty { podcast.category = show.genre ?? "" }
        if podcast.artworkURL == nil { podcast.artworkURL = show.artworkURL }
        try? context.save()
        return podcast
    }

    /// Following a show likes it.
    static func follow(_ podcast: Podcast) {
        guard !podcast.isSubscribed else { return }
        podcast.isSubscribed = true
        podcast.subscribedAt = .now
        podcast.rating = 1
    }

    /// Tapping the same rating again clears it.
    static func rate(_ podcast: Podcast, _ value: Int) {
        podcast.rating = podcast.rating == value ? 0 : value
    }

    /// Unfollowing takes the like away but never turns it into a dislike.
    static func unfollow(_ podcast: Podcast) {
        podcast.isSubscribed = false
        if podcast.rating == 1 { podcast.rating = 0 }
        for episode in podcast.episodes where episode.isNew { episode.isNew = false }
    }

    static func refresh(_ podcast: Podcast, context: ModelContext, force: Bool = false) async throws {
        let outcome: FeedFetcher.Outcome
        do {
            outcome = try await FeedFetcher.fetch(podcast.feedURL,
                                                  etag: force ? nil : podcast.etag,
                                                  lastModified: force ? nil : podcast.lastModified,
                                                  knownHash: force ? nil : podcast.feedHash)
        } catch {
            AuxLog.warning("Refresh failed for \(podcast.displayTitle): \(error.localizedDescription)")
            throw error
        }
        podcast.lastRefreshed = .now
        if case let .feed(parsed, etag, lastModified) = outcome {
            podcast.etag = etag
            podcast.lastModified = lastModified
            await apply(parsed, to: podcast, context: context)
        }
        try? context.save()
    }

    static var lastRefreshAll: Date? {
        UserDefaults.standard.object(forKey: lastRefreshKey) as? Date
    }

    private static var refreshTask: Task<Void, Never>?

    /// Refreshes every followed show. If a refresh is already running (opening Aux asks twice), this waits for that one.
    static func refreshAll(context: ModelContext) async {
        if let running = refreshTask {
            await running.value
            return
        }
        let task = Task { await performRefresh(context: context) }
        refreshTask = task
        await task.value
        refreshTask = nil
    }

    /// Eight feeds at a time, each one added as it arrives, so a slow server doesn't hold up everyone else's episodes.
    private static func performRefresh(context: ModelContext) async {
        try? context.save()
        let shows = (try? context.fetch(FetchDescriptor<Podcast>(predicate: #Predicate { $0.isSubscribed }))) ?? []
        guard !shows.isEmpty else { return }
        // Shows that update most recently go first.
        let inputs = shows.sorted { ($0.latestEpisodeDate ?? .distantPast) > ($1.latestEpisodeDate ?? .distantPast) }
            .map { ($0.feedURL, $0.etag, $0.lastModified, $0.feedHash) }
        let byURL = Dictionary(shows.map { ($0.feedURL, $0) }, uniquingKeysWith: { first, _ in first })
        let started = Date()
        var changed = 0
        var failed = 0

        await withTaskGroup(of: (String, Result<FeedFetcher.Outcome, Error>).self) { group in
            var index = 0
            var finished = 0
            while finished < inputs.count {
                while index < inputs.count, index - finished < 8 {
                    let (url, etag, lastModified, hash) = inputs[index]
                    index += 1
                    group.addTask {
                        do {
                            return (url, .success(try await FeedFetcher.fetch(url, etag: etag, lastModified: lastModified, knownHash: hash)))
                        } catch {
                            return (url, .failure(error))
                        }
                    }
                }
                guard let (url, result) = await group.next() else { break }
                finished += 1
                guard let podcast = byURL[url], !podcast.isDeleted else { continue }
                switch result {
                case .failure(let error):
                    failed += 1
                    AuxLog.warning("Refresh failed for \(podcast.displayTitle): \(error.localizedDescription)")
                case .success(let outcome):
                    podcast.lastRefreshed = .now
                    if case let .feed(parsed, etag, lastModified) = outcome {
                        podcast.etag = etag
                        podcast.lastModified = lastModified
                        await apply(parsed, to: podcast, context: context)
                        changed += 1
                    }
                }
            }
        }
        AuxLog.info(String(format: "Refreshed %d shows in %.1fs: %d changed, %d failed", shows.count,
                           Date().timeIntervalSince(started), changed, failed))
        try? context.save()
        UserDefaults.standard.set(Date(), forKey: lastRefreshKey)
        if let downloads = DownloadManager.current {
            Library.maintain(context: context, downloads: downloads, playingKey: PlayerEngine.shared?.current?.key, force: true)
        }
    }

    /// Refreshes on app open, at most every 15 minutes.
    /// Shows followed before likes existed count as liked.
    static func likeFollowedShowsOnce(context: ModelContext) {
        let key = "auxFollowedLiked"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        let followed = (try? context.fetch(FetchDescriptor<Podcast>(predicate: #Predicate { $0.isSubscribed }))) ?? []
        for podcast in followed where podcast.rating == 0 { podcast.rating = 1 }
        try? context.save()
        UserDefaults.standard.set(true, forKey: key)
    }

    static func refreshIfStale(context: ModelContext) async {
        // New fields read from feeds (show notes in 0.4, podrolls in 0.8, dates that were misread before 0.12). Unchanged feeds answer
        // "not modified" and would never fill them in, so refetch everything once per new field.
        let backfillKey = "auxFeedBackfillVersion"
        let backfillVersion = 3
        if UserDefaults.standard.integer(forKey: backfillKey) < backfillVersion {
            let all = (try? context.fetch(FetchDescriptor<Podcast>())) ?? []
            for podcast in all {
                podcast.etag = nil
                podcast.lastModified = nil
                podcast.feedHash = ""
            }
            await refreshAll(context: context)
            UserDefaults.standard.set(backfillVersion, forKey: backfillKey)
            return
        }
        if let last = lastRefreshAll, Date().timeIntervalSince(last) < 15 * 60 { return }
        await refreshAll(context: context)
    }

    /// Store previews nobody did anything with get removed on launch. Playing, downloading, starring, bookmarking,
    /// queueing or adding an episode to a playlist all count as doing something.
    static func cleanUpPreviews(context: ModelContext, keeping: String?) {
        let previews = (try? context.fetch(FetchDescriptor<Podcast>(predicate: #Predicate {
            !$0.isSubscribed && !$0.isAudiobook && $0.rating == 0
        }))) ?? []
        guard !previews.isEmpty else { return }

        let used = (try? context.fetch(FetchDescriptor<Episode>(predicate: #Predicate {
            $0.lastPlayedAt != nil || $0.localFileName != nil || $0.queueOrder != nil || $0.isStarred || $0.isPlayed || $0.hasLocalTranscript
        }))) ?? []
        var keep = Set(used.map(\.feedURL))
        let lists = (try? context.fetch(FetchDescriptor<Playlist>())) ?? []
        let marks = (try? context.fetch(FetchDescriptor<Bookmark>())) ?? []
        let keys = Array(Set(lists.flatMap(\.episodeKeys) + marks.map(\.episodeKey)))
        if !keys.isEmpty {
            let kept = (try? context.fetch(FetchDescriptor<Episode>(predicate: #Predicate { keys.contains($0.key) }))) ?? []
            keep.formUnion(kept.map(\.feedURL))
        }
        for podcast in previews where podcast.feedURL != keeping && !keep.contains(podcast.feedURL) { context.delete(podcast) }
        try? context.save()
    }

    // MARK: Bulk import

    struct ImportResult {
        var added = 0
        var failed: [String] = []
    }

    nonisolated private static func fetchForImport(_ url: String) async -> (String, FeedFetcher.Outcome?) {
        (url, try? await FeedFetcher.fetch(url))
    }

    /// Loads many feeds at once, six at a time, for OPML imports and restores.
    static func importFeeds(_ raws: [String], subscribe: Bool, context: ModelContext,
                            progress: (Int, Int) -> Void) async -> ImportResult {
        var urls: [String] = []
        var result = ImportResult()
        for raw in raws {
            guard let url = FeedFetcher.normalize(raw) else {
                result.failed.append(raw)
                continue
            }
            if !urls.contains(url) { urls.append(url) }
        }

        var done = 0
        var pending: [String] = []
        for url in urls {
            if let podcast = existing(url, in: context), !podcast.episodes.isEmpty {
                if subscribe { follow(podcast) }
                result.added += 1
                done += 1
            } else {
                pending.append(url)
            }
        }
        progress(done, urls.count)

        await withTaskGroup(of: (String, FeedFetcher.Outcome?).self) { group in
            var queue = pending.makeIterator()
            for _ in 0..<6 {
                if let url = queue.next() { group.addTask { await fetchForImport(url) } }
            }
            for await (url, outcome) in group {
                if case let .feed(parsed, etag, lastModified)? = outcome {
                    let podcast = existing(url, in: context) ?? insertPodcast(url, context: context)
                    if subscribe { follow(podcast) }
                    podcast.etag = etag
                    podcast.lastModified = lastModified
                    podcast.lastRefreshed = .now
                    await apply(parsed, to: podcast, context: context)
                    result.added += 1
                } else {
                    result.failed.append(url)
                }
                done += 1
                progress(done, urls.count)
                if let next = queue.next() { group.addTask { await fetchForImport(next) } }
            }
        }
        try? context.save()
        return result
    }

    // MARK: Merge

    private static func insertPodcast(_ url: String, context: ModelContext) -> Podcast {
        let podcast = Podcast(feedURL: url)
        context.insert(podcast)
        return podcast
    }

    /// Merges a feed into the library. Comparing it with what's saved happens in the background;
    /// only real differences touch the main thread, a hundred episodes at a time.
    static func apply(_ parsed: ParsedFeed, to podcast: Podcast, context: ModelContext) async {
        if !parsed.title.isEmpty, podcast.title != parsed.title { podcast.title = parsed.title }
        if !parsed.author.isEmpty, podcast.author != parsed.author { podcast.author = parsed.author }
        if !parsed.summary.isEmpty, podcast.summary != parsed.summary { podcast.summary = parsed.summary }
        if let art = parsed.artworkURL, podcast.artworkURL != art { podcast.artworkURL = art }
        if !parsed.category.isEmpty, podcast.category != parsed.category { podcast.category = parsed.category }
        if podcast.link != parsed.link { podcast.link = parsed.link }
        let podroll = parsed.podroll.joined(separator: "\n")
        if podcast.podrollURLs != podroll { podcast.podrollURLs = podroll }
        if podcast.feedHash != parsed.contentHash { podcast.feedHash = parsed.contentHash }

        let feedURL = podcast.feedURL
        let container = context.container
        let diff = await Task.detached(priority: .userInitiated) {
            await FeedDiffer(modelContainer: container).diff(parsed, feedURL: feedURL)
        }.value
        guard !podcast.isDeleted else { return }

        let previousLatest = podcast.latestEpisodeDate
        let markNew = podcast.isSubscribed && previousLatest != nil
        // Feeds without dates: a couple of unseen episodes are new, a whole page of them is a changed feed.
        let undatedAreNew = diff.inserts.count <= 5

        var arrivals: [Episode] = []
        for start in stride(from: 0, to: diff.inserts.count, by: 100) {
            let batch = diff.inserts[start..<min(start + 100, diff.inserts.count)]
            let keys = batch.map { feedURL + "#" + $0.guid }
            let present = Set(((try? context.fetch(FetchDescriptor<Episode>(predicate: #Predicate { keys.contains($0.key) }))) ?? []).map(\.key))
            for item in batch {
                let key = feedURL + "#" + item.guid
                guard !present.contains(key) else { continue }
                let episode = Episode(key: key)
                episode.feedURL = feedURL
                episode.guid = item.guid
                context.insert(episode)
                episode.podcast = podcast
                fill(episode, from: item)
                if markNew, let previousLatest {
                    if let date = item.pubDate {
                        if date > previousLatest { episode.isNew = true }
                    } else if undatedAreNew {
                        episode.isNew = true
                        episode.pubDate = .now
                    }
                    if episode.isNew { arrivals.append(episode) }
                }
            }
            if diff.inserts.count > 100 { await Task.yield() }
        }
        for start in stride(from: 0, to: diff.updates.count, by: 100) {
            let batch = diff.updates[start..<min(start + 100, diff.updates.count)]
            let keys = batch.map { feedURL + "#" + $0.guid }
            let found = (try? context.fetch(FetchDescriptor<Episode>(predicate: #Predicate { keys.contains($0.key) }))) ?? []
            let byKey = Dictionary(found.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
            for item in batch {
                if let episode = byKey[feedURL + "#" + item.guid] { fill(episode, from: item) }
            }
            if diff.updates.count > 100 { await Task.yield() }
        }

        Notifier.shared.arrived(arrivals)
        if podcast.autoQueue > 0 { queue(arrivals, toTop: podcast.autoQueue == 2, context: context) }
        if podcast.episodeCount != diff.count { podcast.episodeCount = diff.count }
        if let latest = diff.latest, podcast.latestEpisodeDate != latest { podcast.latestEpisodeDate = latest }
        if podcast.cadence != diff.cadence { podcast.cadence = diff.cadence }
    }

    /// Lines new episodes up in Up Next, oldest first, stopping at 100 so a neglected queue doesn't grow forever.
    private static func queue(_ arrivals: [Episode], toTop: Bool, context: ModelContext) {
        guard !arrivals.isEmpty else { return }
        let orders = ((try? context.fetch(FetchDescriptor<Episode>(predicate: #Predicate { $0.queueOrder != nil }))) ?? []).compactMap(\.queueOrder)
        let room = max(100 - orders.count, 0)
        let ordered = arrivals.sorted { $0.pubDate < $1.pubDate }.suffix(room)
        if toTop {
            let first = (orders.min() ?? 1) - ordered.count
            for (offset, episode) in ordered.enumerated() { episode.queueOrder = first + offset }
        } else {
            let last = orders.max() ?? 0
            for (offset, episode) in ordered.enumerated() { episode.queueOrder = last + 1 + offset }
        }
    }

    private static func fill(_ episode: Episode, from item: ParsedItem) {
        if episode.title != item.title { episode.title = item.title }
        if episode.summary != item.summary { episode.summary = item.summary }
        if let date = item.pubDate, episode.pubDate != date { episode.pubDate = date }
        if let duration = item.duration, episode.duration == 0 { episode.duration = duration }
        if episode.audioURL != item.audioURL { episode.audioURL = item.audioURL }
        if episode.artworkURL != item.artworkURL { episode.artworkURL = item.artworkURL }
        if episode.chaptersURL != item.chaptersURL { episode.chaptersURL = item.chaptersURL }
        if episode.transcriptURL != item.transcriptURL {
            episode.transcriptURL = item.transcriptURL
            episode.transcriptType = item.transcriptType
        }
        if episode.link != item.link { episode.link = item.link }
        if episode.notesHTML != item.notesHTML { episode.notesHTML = item.notesHTML }
    }

    nonisolated static func cadence(for dates: [Date]) -> String {
        guard dates.count >= 3 else { return "" }
        let recent = Array(dates.prefix(11))
        var gaps: [Double] = []
        for i in 0..<(recent.count - 1) {
            gaps.append(recent[i].timeIntervalSince(recent[i + 1]) / 86_400)
        }
        let median = gaps.sorted()[gaps.count / 2]
        switch median {
        case ..<1.5: return "Daily"
        case ..<4.5: return "Several times a week"
        case ..<10: return "Weekly"
        case ..<20: return "Every two weeks"
        case ..<45: return "Monthly"
        default: return "Occasional"
        }
    }
}

/// What a freshly read feed changes, worked out against the saved library.
struct FeedDiff: Sendable {
    var inserts: [ParsedItem] = []
    var updates: [ParsedItem] = []
    var count = 0
    var latest: Date?
    var cadence = ""
}

@ModelActor
actor FeedDiffer {
    func diff(_ parsed: ParsedFeed, feedURL: String) -> FeedDiff {
        var result = FeedDiff()
        let descriptor = FetchDescriptor<Episode>(predicate: #Predicate { $0.feedURL == feedURL })
        var saved: [String: Episode] = [:]
        for episode in (try? modelContext.fetch(descriptor)) ?? [] { saved[episode.guid] = episode }

        var seen = Set<String>()
        for item in parsed.items where seen.insert(item.guid).inserted {
            guard let episode = saved[item.guid] else {
                result.inserts.append(item)
                continue
            }
            let same = episode.title == item.title && episode.summary == item.summary
                && (item.pubDate == nil || episode.pubDate == item.pubDate)
                && (item.duration == nil || episode.duration != 0)
                && episode.audioURL == item.audioURL && episode.artworkURL == item.artworkURL
                && episode.chaptersURL == item.chaptersURL && episode.transcriptURL == item.transcriptURL
                && episode.link == item.link && episode.notesHTML == item.notesHTML
            if !same { result.updates.append(item) }
        }
        // An episode dated in the future would stop every later one from counting as new.
        let tomorrow = Date().addingTimeInterval(86_400)
        let dates = parsed.items.compactMap(\.pubDate).filter { $0 < tomorrow }.sorted(by: >)
        result.count = seen.count
        result.latest = dates.first
        result.cadence = FeedService.cadence(for: dates)
        return result
    }
}
