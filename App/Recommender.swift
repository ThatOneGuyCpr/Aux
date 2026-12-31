import Foundation
import NaturalLanguage
import Observation
import SwiftData

// MARK: Results

struct Pick: Codable, Identifiable, Hashable, Sendable {
    var id: String { feedURL }
    var feedURL: String
    var name: String
    var artist: String
    var artworkURL: String?
    var genre: String?
    var reason: String
    var reasonIcon: String
    var score: Double
    var storeID: Int?

    var storeShow: StoreShow {
        StoreShow(id: storeID ?? Recommender.stableID(feedURL), name: name, artist: artist, feedURL: feedURL,
                  artworkURL: artworkURL, genre: genre, episodeCount: nil)
    }
}

struct EpisodePick: Codable, Identifiable, Hashable, Sendable {
    var id: String { feedURL + "#" + guid }
    var feedURL: String
    var guid: String
    var title: String
    var summary: String
    var showName: String
    var artworkURL: String?
    var duration: Double
    var pubDate: Date?
    var reason: String
}

struct ForYouResult: Codable, Sendable {
    var created: Date
    var signature: String
    var picks: [Pick]
    var podroll: [Pick]
    var episodes: [EpisodePick]
}

// MARK: Taste

/// What Aux knows about one show you like, ready to hand to background work.
struct TasteShow: Sendable {
    var feedURL: String
    var title: String
    var author: String
    var category: String
    var text: String
    var recentTitles: [String]
    var weight: Double
    var podroll: [String]
}

struct Taste: Sendable {
    var liked: [TasteShow] = []
    var avoid: [TasteShow] = []
    var exclude: Set<String> = []
    var finished: [String] = []
    var signature = ""
}

private struct Reason: Sendable {
    var priority: Int
    var text: String
    var icon: String
}

private struct Candidate: Sendable {
    var feedURL: String
    var name = ""
    var artist = ""
    var artworkURL: String?
    var genre: String?
    var storeID: Int?
    var score = 0.0
    var reasons: [Reason] = []
    var fromPodroll = false
    var feed: ParsedFeed?

    var bestReason: Reason {
        reasons.max { $0.priority < $1.priority } ?? Reason(priority: 0, text: "Picked for you", icon: "sparkles")
    }

    var text: String {
        var parts = [name, genre ?? "", artist]
        if let feed {
            parts.append(String(feed.summary.prefix(400)))
            parts.append(feed.items.prefix(8).map(\.title).joined(separator: ". "))
        }
        return parts.filter { !$0.isEmpty }.joined(separator: ". ")
    }

    func pick() -> Pick {
        let reason = bestReason
        return Pick(feedURL: feedURL, name: name, artist: artist, artworkURL: artworkURL, genre: genre,
                    reason: reason.text, reasonIcon: reason.icon, score: score, storeID: storeID)
    }
}

/// For You: recommendations built on the phone from what you follow, like and finish.
@MainActor
@Observable
final class Recommender {
    static let shared = Recommender()

    private(set) var result: ForYouResult?
    private(set) var loading = false
    private(set) var hasTaste = true

    @ObservationIgnored private var similarCache: [String: [Pick]] = [:]
    @ObservationIgnored private var lastCheck: Date?
    @ObservationIgnored private let notInterestedKey = "aux.notInterested"

    private static var cacheURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("foryou.json")
    }

    private init() {
        if let data = try? Data(contentsOf: Self.cacheURL) {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            result = try? decoder.decode(ForYouResult.self, from: data)
        }
    }

    var notInterested: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: notInterestedKey) ?? [])
    }

    func markNotInterested(_ feedURL: String) {
        var set = notInterested
        set.insert(feedURL)
        UserDefaults.standard.set(Array(set), forKey: notInterestedKey)
        removeFromResult(feedURL)
    }

    func clearNotInterested() {
        UserDefaults.standard.removeObject(forKey: notInterestedKey)
    }

    /// Drops anything you've followed or disliked since the picks were made, right away.
    private func prune(_ exclude: Set<String>) {
        guard var current = result else { return }
        let before = current.picks.count + current.podroll.count + current.episodes.count
        current.picks.removeAll { exclude.contains($0.feedURL) }
        current.podroll.removeAll { exclude.contains($0.feedURL) }
        current.episodes.removeAll { exclude.contains($0.feedURL) }
        guard current.picks.count + current.podroll.count + current.episodes.count != before else { return }
        result = current
        save()
    }

    private func removeFromResult(_ feedURL: String) {
        guard var current = result else { return }
        current.picks.removeAll { $0.feedURL == feedURL }
        current.podroll.removeAll { $0.feedURL == feedURL }
        current.episodes.removeAll { $0.feedURL == feedURL }
        result = current
        save()
    }

    // MARK: Refresh

    /// Rebuilds For You when your taste changed or the picks are over 12 hours old.
    func refreshIfNeeded(context: ModelContext) async {
        // Coming back to Browse a moment later doesn't need a fresh look at the library.
        if let lastCheck, Date().timeIntervalSince(lastCheck) < 120 { return }
        lastCheck = Date()
        let taste = await buildTaste(context: context)
        hasTaste = !taste.liked.isEmpty
        guard hasTaste else { return }
        prune(taste.exclude)
        if let current = result, current.signature == taste.signature, Date().timeIntervalSince(current.created) < 12 * 3600 {
            return
        }
        await rebuild(taste)
    }

    func refresh(context: ModelContext) async {
        lastCheck = Date()
        let taste = await buildTaste(context: context)
        hasTaste = !taste.liked.isEmpty
        guard hasTaste else { return }
        await rebuild(taste)
    }

    private func rebuild(_ taste: Taste) async {
        guard !loading else { return }
        loading = true
        let built = await Task.detached(priority: .utility) { await Self.build(taste) }.value
        loading = false
        // With no connection nothing comes back. Yesterday's picks beat an empty page.
        if built.picks.isEmpty, result?.picks.isEmpty == false { return }
        result = built
        similarCache = [:]
        save()
    }

    private func save() {
        guard let result else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try? encoder.encode(result).write(to: Self.cacheURL, options: .atomic)
    }

    /// Reads your library on a background thread, so opening Browse never waits on it.
    func buildTaste(context: ModelContext) async -> Taste {
        // Made on a background thread on purpose: a model actor works on the thread type it was created on.
        let container = context.container
        let hidden = notInterested
        return await Task.detached(priority: .userInitiated) {
            await TasteReader(modelContainer: container).taste(notInterested: hidden)
        }.value
    }

    // MARK: Building (off the main actor)

    nonisolated private static func build(_ taste: Taste) async -> ForYouResult {
        var pool: [String: Candidate] = [:]
        func add(_ rawURL: String?, score: Double, reason: Reason, show: StoreShow? = nil, podroll: Bool = false) {
            guard let raw = rawURL, let url = FeedFetcher.normalize(raw), !taste.exclude.contains(url) else { return }
            var candidate = pool[url] ?? Candidate(feedURL: url)
            candidate.score += score
            candidate.reasons.append(reason)
            if podroll { candidate.fromPodroll = true }
            if let show {
                if candidate.name.isEmpty { candidate.name = show.name }
                if candidate.artist.isEmpty { candidate.artist = show.artist }
                candidate.artworkURL = candidate.artworkURL ?? show.artworkURL
                candidate.genre = candidate.genre ?? show.genre
                if show.id > 0 { candidate.storeID = candidate.storeID ?? show.id }
            }
            pool[url] = candidate
        }

        // 1. Podrolls: shows your shows recommend.
        for show in taste.liked {
            for url in show.podroll {
                add(url, score: 3 + min(show.weight, 4) * 0.4,
                    reason: Reason(priority: 5, text: "Recommended by \(show.title)", icon: "hand.thumbsup.fill"), podroll: true)
            }
        }

        // 2. Charts in the categories you listen to most.
        var categoryWeight: [String: Double] = [:]
        for show in taste.liked {
            let top = show.category.components(separatedBy: " · ").first ?? ""
            if !top.isEmpty { categoryWeight[top, default: 0] += show.weight }
        }
        let topCategories = categoryWeight.sorted { $0.value > $1.value }.prefix(3).compactMap { name, _ in
            StoreCategory.all.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        }

        // 3. Other shows by the people and networks behind your favorites.
        var authors: [String] = []
        for show in taste.liked where !show.author.isEmpty && !authors.contains(show.author) {
            authors.append(show.author)
            if authors.count == 4 { break }
        }

        // 4. People who keep coming up in your shows' episode titles.
        let names = recurringNames(in: taste.liked.prefix(6).flatMap(\.recentTitles),
                                   excluding: taste.liked.map(\.title))

        enum Source: Sendable { case category(StoreCategory), author(String), name(String) }
        let results = await withTaskGroup(of: (Source, [StoreShow]).self) { group in
            for category in topCategories {
                group.addTask { (.category(category), (try? await StoreAPI.topShows(in: category)) ?? []) }
            }
            for author in authors {
                group.addTask { (.author(author), (try? await StoreAPI.search(author, limit: 15)) ?? []) }
            }
            for name in names {
                group.addTask { (.name(name), (try? await StoreAPI.search(name, limit: 10)) ?? []) }
            }
            var collected: [(Source, [StoreShow])] = []
            for await result in group { collected.append(result) }
            return collected
        }
        for (source, shows) in results {
            switch source {
            case .category(let category):
                for (rank, show) in shows.prefix(30).enumerated() {
                    add(show.feedURL, score: 0.8 + Double(30 - rank) / 30,
                        reason: Reason(priority: 1, text: "Popular in \(category.name)", icon: "chart.line.uptrend.xyaxis"), show: show)
                }
            case .author(let author):
                for show in shows where show.artist.localizedCaseInsensitiveContains(author) || author.localizedCaseInsensitiveContains(show.artist) {
                    add(show.feedURL, score: 2, reason: Reason(priority: 3, text: "More from \(author)", icon: "person.fill"), show: show)
                }
            case .name(let name):
                for show in shows {
                    add(show.feedURL, score: 1.5, reason: Reason(priority: 2, text: "Features \(name)", icon: "person.wave.2.fill"), show: show)
                }
            }
        }

        // Read the feeds of the strongest candidates, for descriptions and episodes.
        let ranked = pool.values.sorted { $0.score > $1.score }
        let podrollPicks = ranked.filter(\.fromPodroll).prefix(12).map(\.feedURL)
        let strongest = ranked.filter { !$0.fromPodroll }.prefix(14).map(\.feedURL)
        let toFetch = Array(Set(podrollPicks + strongest))
        let feeds = await withTaskGroup(of: (String, ParsedFeed?).self) { group in
            var queue = toFetch.makeIterator()
            for _ in 0..<6 {
                if let url = queue.next() { group.addTask { (url, await Self.fetchFeed(url)) } }
            }
            var collected: [String: ParsedFeed] = [:]
            for await (url, feed) in group {
                if let feed { collected[url] = feed }
                if let next = queue.next() { group.addTask { (next, await Self.fetchFeed(next)) } }
            }
            return collected
        }
        for (url, feed) in feeds {
            guard var candidate = pool[url] else { continue }
            candidate.feed = feed
            if candidate.name.isEmpty { candidate.name = feed.title }
            if candidate.artist.isEmpty { candidate.artist = feed.author }
            if candidate.artworkURL == nil { candidate.artworkURL = feed.artworkURL }
            if candidate.genre == nil, !feed.category.isEmpty { candidate.genre = feed.category.components(separatedBy: " · ").first }
            pool[url] = candidate
        }

        // Rank by how close each one sounds to what you already like.
        let embedding = NLEmbedding.sentenceEmbedding(for: .english)
        func vector(_ text: String) -> [Double]? { embedding?.vector(for: String(text.prefix(1200))) }
        let likedVectors = taste.liked.compactMap { show in vector(show.text).map { (show, $0) } }
        let avoidVectors = taste.avoid.compactMap { vector($0.text) }

        for (url, var candidate) in pool where !candidate.name.isEmpty {
            guard let v = vector(candidate.text) else { continue }
            var best = 0.0
            var bestShow: TasteShow?
            for (show, liked) in likedVectors {
                let similarity = cosine(v, liked) * (0.6 + 0.4 * min(show.weight / 4, 1))
                if similarity > best { best = similarity; bestShow = show }
            }
            candidate.score += 5 * max(best - 0.3, 0)
            if let bestShow, best > 0.5 {
                candidate.reasons.append(Reason(priority: 4, text: "Because you listen to \(bestShow.title)", icon: "headphones"))
            }
            if avoidVectors.contains(where: { cosine(v, $0) > 0.82 }) { candidate.score -= 3 }
            pool[url] = candidate
        }

        let usable = pool.values.filter { !$0.name.isEmpty }.sorted { $0.score > $1.score }
        let picks = usable.prefix(15).map { $0.pick() }
        let podroll = usable.filter(\.fromPodroll).prefix(12).map { $0.pick() }

        // Episode picks: recent episodes from those shows that sound like what you finish.
        let profileTexts = taste.finished.isEmpty ? taste.liked.prefix(5).map(\.text) : taste.finished
        let profileVectors = profileTexts.compactMap { vector($0) }
        let profile = average(profileVectors)
        let yearAgo = Date().addingTimeInterval(-365 * 86_400)
        var scored: [(Double, EpisodePick)] = []
        for candidate in usable.prefix(14) {
            guard let feed = candidate.feed else { continue }
            for item in feed.items.prefix(10) where (item.pubDate ?? .distantPast) > yearAgo {
                let text = item.title + ". " + String(item.summary.prefix(220))
                let similarity = profile.flatMap { p in vector(text).map { cosine($0, p) } } ?? candidate.score / 10
                let pick = EpisodePick(feedURL: candidate.feedURL, guid: item.guid, title: item.title,
                                       summary: String(item.summary.prefix(300)), showName: candidate.name,
                                       artworkURL: item.artworkURL ?? candidate.artworkURL, duration: item.duration ?? 0,
                                       pubDate: item.pubDate, reason: candidate.bestReason.text)
                scored.append((similarity + candidate.score / 40, pick))
            }
        }
        var perShow: [String: Int] = [:]
        var episodes: [EpisodePick] = []
        for (_, pick) in scored.sorted(by: { $0.0 > $1.0 }) where (perShow[pick.feedURL] ?? 0) < 2 {
            episodes.append(pick)
            perShow[pick.feedURL, default: 0] += 1
            if episodes.count == 8 { break }
        }

        return ForYouResult(created: Date(), signature: taste.signature, picks: Array(picks), podroll: Array(podroll), episodes: episodes)
    }

    nonisolated private static func fetchFeed(_ url: String) async -> ParsedFeed? {
        guard case let .feed(parsed, _, _)? = try? await FeedFetcher.fetch(url) else { return nil }
        return parsed
    }

    /// Names that show up in at least two episode titles, like a guest who keeps coming back.
    nonisolated private static func recurringNames(in titles: [String], excluding showTitles: [String]) -> [String] {
        let tagger = NLTagger(tagSchemes: [.nameType])
        var counts: [String: Int] = [:]
        for title in titles {
            tagger.string = title
            var seen = Set<String>()
            tagger.enumerateTags(in: title.startIndex..<title.endIndex, unit: .word, scheme: .nameType,
                                 options: [.omitWhitespace, .omitPunctuation, .joinNames]) { tag, range in
                if tag == .personalName {
                    let name = String(title[range])
                    if name.split(separator: " ").count >= 2, !seen.contains(name) {
                        seen.insert(name)
                        counts[name, default: 0] += 1
                    }
                }
                return true
            }
        }
        let lowerTitles = showTitles.map { $0.lowercased() }
        return counts.filter { $0.value >= 2 && !lowerTitles.contains($0.key.lowercased()) }
            .sorted { $0.value > $1.value }
            .prefix(4)
            .map(\.key)
    }

    nonisolated private static func cosine(_ a: [Double], _ b: [Double]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var dot = 0.0, na = 0.0, nb = 0.0
        for i in 0..<a.count {
            dot += a[i] * b[i]
            na += a[i] * a[i]
            nb += b[i] * b[i]
        }
        return na > 0 && nb > 0 ? dot / (na.squareRoot() * nb.squareRoot()) : 0
    }

    nonisolated private static func average(_ vectors: [[Double]]) -> [Double]? {
        guard let first = vectors.first else { return nil }
        var sum = [Double](repeating: 0, count: first.count)
        for v in vectors where v.count == sum.count {
            for i in 0..<v.count { sum[i] += v[i] }
        }
        return sum.map { $0 / Double(vectors.count) }
    }

    nonisolated static func stableID(_ text: String) -> Int {
        var hash: UInt64 = 5381
        for byte in text.utf8 { hash = (hash &* 33) &+ UInt64(byte) }
        return -Int(hash % 1_000_000_000_000) - 1
    }

    // MARK: More like this

    /// Shows like one show: its podroll, its makers' other shows, and its category's chart.
    func similar(to podcast: Podcast, context: ModelContext) async -> [Pick] {
        if let cached = similarCache[podcast.feedURL] { return cached }
        let container = context.container
        var exclude = await Task.detached(priority: .userInitiated) {
            await TasteReader(modelContainer: container).excluded()
        }.value
        exclude.formUnion(notInterested)
        exclude.insert(podcast.feedURL)
        let seed = TasteShow(feedURL: podcast.feedURL, title: podcast.displayTitle, author: podcast.author,
                             category: podcast.category,
                             text: [podcast.title, podcast.category, String(podcast.summary.prefix(400))].joined(separator: ". "),
                             recentTitles: [], weight: 1,
                             podroll: podcast.podrollURLs.split(separator: "\n").map(String.init))
        let found = await Task.detached(priority: .utility) { await Self.buildSimilar(seed, exclude: exclude) }.value
        if !found.isEmpty { similarCache[podcast.feedURL] = found }
        return found
    }

    nonisolated private static func buildSimilar(_ seed: TasteShow, exclude: Set<String>) async -> [Pick] {
        var pool: [String: Candidate] = [:]
        func add(_ raw: String?, score: Double, reason: Reason, show: StoreShow? = nil, feed: ParsedFeed? = nil) {
            guard let raw, let url = FeedFetcher.normalize(raw), !exclude.contains(url) else { return }
            var candidate = pool[url] ?? Candidate(feedURL: url)
            candidate.score += score
            candidate.reasons.append(reason)
            if let show {
                if candidate.name.isEmpty { candidate.name = show.name }
                if candidate.artist.isEmpty { candidate.artist = show.artist }
                candidate.artworkURL = candidate.artworkURL ?? show.artworkURL
                candidate.genre = candidate.genre ?? show.genre
                if show.id > 0 { candidate.storeID = candidate.storeID ?? show.id }
            }
            if let feed {
                candidate.feed = feed
                if candidate.name.isEmpty { candidate.name = feed.title }
                if candidate.artist.isEmpty { candidate.artist = feed.author }
                candidate.artworkURL = candidate.artworkURL ?? feed.artworkURL
            }
            pool[url] = candidate
        }

        let podrollFeeds = await withTaskGroup(of: (String, ParsedFeed?).self) { group in
            for url in seed.podroll.prefix(8) { group.addTask { (url, await Self.fetchFeed(url)) } }
            var collected: [(String, ParsedFeed?)] = []
            for await result in group { collected.append(result) }
            return collected
        }
        for (url, feed) in podrollFeeds {
            add(url, score: 4, reason: Reason(priority: 5, text: "In its podroll", icon: "hand.thumbsup.fill"), feed: feed)
        }
        if !seed.author.isEmpty, let shows = try? await StoreAPI.search(seed.author, limit: 15) {
            for show in shows where show.artist.localizedCaseInsensitiveContains(seed.author) || seed.author.localizedCaseInsensitiveContains(show.artist) {
                add(show.feedURL, score: 2.5, reason: Reason(priority: 3, text: "Also by \(seed.author)", icon: "person.fill"), show: show)
            }
        }
        let top = seed.category.components(separatedBy: " · ").first ?? ""
        if let category = StoreCategory.all.first(where: { $0.name.caseInsensitiveCompare(top) == .orderedSame }),
           let shows = try? await StoreAPI.topShows(in: category) {
            for (rank, show) in shows.prefix(25).enumerated() {
                add(show.feedURL, score: 0.6 + Double(25 - rank) / 25,
                    reason: Reason(priority: 1, text: "Popular in \(category.name)", icon: "chart.line.uptrend.xyaxis"), show: show)
            }
        }

        let embedding = NLEmbedding.sentenceEmbedding(for: .english)
        if let seedVector = embedding?.vector(for: String(seed.text.prefix(1200))) {
            for (url, var candidate) in pool where !candidate.name.isEmpty {
                guard let v = embedding?.vector(for: String(candidate.text.prefix(1200))) else { continue }
                let similarity = cosine(v, seedVector)
                candidate.score += 5 * max(similarity - 0.3, 0)
                if similarity > 0.55 { candidate.reasons.append(Reason(priority: 2, text: "Similar topics", icon: "text.magnifyingglass")) }
                pool[url] = candidate
            }
        }
        return pool.values.filter { !$0.name.isEmpty }.sorted { $0.score > $1.score }.prefix(10).map { $0.pick() }
    }

    // MARK: Acting on picks

    func play(_ pick: EpisodePick, context: ModelContext, engine: PlayerEngine) async throws {
        let show = StoreShow(id: Self.stableID(pick.feedURL), name: pick.showName, artist: "", feedURL: pick.feedURL,
                             artworkURL: pick.artworkURL, genre: nil, episodeCount: nil)
        let podcast = try await FeedService.preview(show, context: context)
        let key = podcast.feedURL + "#" + pick.guid
        if let episode = podcast.episodes.first(where: { $0.key == key }) ?? podcast.episodes.first(where: { $0.title == pick.title }) {
            engine.play(episode)
        }
    }

    func follow(_ pick: Pick, context: ModelContext) async throws {
        let podcast = try await FeedService.preview(pick.storeShow, context: context)
        FeedService.follow(podcast)
        try? context.save()
        removeFromResult(pick.feedURL)
    }
}

// MARK: Background library reader

/// Walks every show and episode off the main thread. Returns plain values only.
@ModelActor
actor TasteReader {
    func taste(notInterested: Set<String>) -> Taste {
        var taste = Taste()
        let shows = (try? modelContext.fetch(FetchDescriptor<Podcast>(predicate: #Predicate { !$0.isAudiobook }))) ?? []
        let now = Date()
        var finished: [(Date, String)] = []

        for show in shows {
            let newest = show.episodes.sorted { $0.pubDate > $1.pubDate }
            let titles = newest.prefix(14).map(\.title)
            let text = [show.title, show.category, String(show.summary.prefix(400)), titles.joined(separator: ". ")]
                .filter { !$0.isEmpty }.joined(separator: ". ")
            let entry = TasteShow(feedURL: show.feedURL, title: show.displayTitle, author: show.author, category: show.category,
                                  text: text, recentTitles: titles, weight: 0,
                                  podroll: show.podrollURLs.split(separator: "\n").map(String.init))
            if show.rating == -1 {
                taste.avoid.append(entry)
                taste.exclude.insert(show.feedURL)
                continue
            }
            if show.isSubscribed { taste.exclude.insert(show.feedURL) }

            let hours = show.episodes.reduce(0.0) { $0 + ($1.isPlayed ? $1.duration : $1.position) } / 3600
            let lastPlayed = show.episodes.compactMap(\.lastPlayedAt).max()
            var weight = 0.0
            if show.isSubscribed { weight += 1 }
            if show.rating == 1 { weight += 1 }
            weight += log2(1 + hours) * 1.2
            if let lastPlayed, now.timeIntervalSince(lastPlayed) < 14 * 86_400 { weight += 0.6 }
            guard weight >= 0.5 else { continue }

            var liked = entry
            liked.weight = weight
            taste.liked.append(liked)
            for episode in show.episodes where episode.isPlayed || episode.position > 600 {
                finished.append((episode.lastPlayedAt ?? episode.pubDate, episode.title + ". " + String(episode.summary.prefix(160))))
            }
        }
        taste.liked.sort { $0.weight > $1.weight }
        taste.finished = finished.sorted { $0.0 > $1.0 }.prefix(40).map(\.1)
        taste.exclude.formUnion(notInterested)
        taste.signature = (taste.liked.map { "\($0.feedURL):\(Int($0.weight * 4))" } + taste.avoid.map { "-" + $0.feedURL })
            .sorted().joined(separator: "|")
        return taste
    }

    /// Followed and disliked shows, without touching any episodes.
    func excluded() -> Set<String> {
        let descriptor = FetchDescriptor<Podcast>(predicate: #Predicate { $0.isSubscribed || $0.rating == -1 })
        let shows = (try? modelContext.fetch(descriptor)) ?? []
        return Set(shows.map(\.feedURL))
    }
}
