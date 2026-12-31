import SwiftData
import XCTest
@testable import Aux

@MainActor
func makeContainer() throws -> ModelContainer {
    try ModelContainer(for: Podcast.self, Episode.self, Playlist.self, Bookmark.self,
                       configurations: ModelConfiguration(UUID().uuidString, isStoredInMemoryOnly: true, cloudKitDatabase: .none))
}

func feedXML(_ items: String, title: String = "Test Show") -> Data {
    Data("""
    <?xml version="1.0"?><rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"><channel><title>\(title)</title>
    <itunes:author>Tester</itunes:author>\(items)</channel></rss>
    """.utf8)
}

func item(_ guid: String, date: String?, title: String? = nil) -> String {
    let when = date.map { "<pubDate>\($0)</pubDate>" } ?? ""
    return "<item><title>\(title ?? "Episode \(guid)")</title><guid>\(guid)</guid>\(when)<enclosure url=\"https://x.invalid/\(guid).mp3\" type=\"audio/mpeg\"/></item>"
}

final class FeedTests: XCTestCase {
    func testDates() {
        let expected = Date(timeIntervalSince1970: 1_796_279_400) // 3 Dec 2026 06:30:00 GMT
        for raw in ["Thu, 03 Dec 2026 06:30:00 GMT", "Thu, 3 Dec 2026 06:30:00 +0000", "3 Dec 2026 06:30:00 Z", "Thu, 03 Dec 2026 01:30:00 EST",
                    "Thu, 03 Dec 2026 01:30:00 -0500", "Thu, 03 December 2026 06:30 GMT", "2026-12-03T06:30:00Z", "Thu,03 Dec 2026 12:00:00 +0530",
                    "2026-12-03T06:30:00.000Z", "Thu, 03 Dec 26 06:30:00 GMT"] {
            XCTAssertEqual(FeedParser.parseDate(raw), expected, raw)
        }
        XCTAssertNil(FeedParser.parseDate("soon"))
        XCTAssertNil(FeedParser.parseDate(""))
    }

    /// Feeds are read several at a time. This used to share one formatter between them.
    func testDatesHoldUpInParallel() async {
        let raws = ["Thu, 03 Dec 2026 06:30:00 GMT", "3 Dec 2026 06:30:00 +0000", "Thu, 03 Dec 2026 01:30 -0500", "2026-12-03T06:30:00Z"]
        let wrong = await withTaskGroup(of: Int.self) { group in
            for worker in 0..<8 {
                group.addTask {
                    (0..<400).filter { FeedParser.parseDate(raws[($0 + worker) % 4])?.timeIntervalSince1970 != 1_796_279_400 }.count
                }
            }
            return await group.reduce(0, +)
        }
        XCTAssertEqual(wrong, 0)
    }

    func testEntitiesDecodeOnce() {
        XCTAssertEqual("Q&amp;A &amp;lt;live&amp;gt;".strippingHTML, "Q&A &lt;live&gt;")
        XCTAssertEqual("Tom&#39;s &quot;show&quot;".strippingHTML, "Tom's \"show\"")
    }

    func testBrokenFeedKeepsWhatItRead() throws {
        let whole = feedXML(item("1", date: "Thu, 03 Dec 2026 06:30:00 GMT") + item("2", date: nil))
        let cut = whole.prefix(whole.count - 40)
        let parser = FeedParser()
        let feed = try parser.parse(cut)
        XCTAssertTrue(parser.endedEarly)
        XCTAssertFalse(feed.items.isEmpty)
        XCTAssertThrowsError(try FeedParser().parse(Data("<html><body>Not found</body></html>".utf8)))
    }

    @MainActor
    func testRefreshAddsUpdatesAndMarksNew() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let podcast = Podcast(feedURL: "https://x.invalid/feed")
        context.insert(podcast)
        podcast.isSubscribed = true

        let first = try FeedParser().parse(feedXML(item("1", date: "Thu, 03 Dec 2026 06:30:00 GMT")))
        await FeedService.apply(first, to: podcast, context: context)
        try context.save()
        XCTAssertEqual(podcast.episodes.count, 1)
        XCTAssertFalse(podcast.episodes[0].isNew, "The back catalog isn't new")
        podcast.episodes[0].position = 321

        let second = try FeedParser().parse(feedXML(item("2", date: "Fri, 04 Dec 2026 06:30:00 GMT")
            + item("1", date: "Thu, 03 Dec 2026 06:30:00 GMT", title: "Renamed") + item("0", date: "Tue, 01 Dec 2026 06:30:00 GMT")))
        await FeedService.apply(second, to: podcast, context: context)
        try context.save()
        let byGuid = Dictionary(uniqueKeysWithValues: podcast.episodes.map { ($0.guid, $0) })
        XCTAssertEqual(byGuid.count, 3)
        XCTAssertEqual(byGuid["1"]?.title, "Renamed")
        XCTAssertEqual(byGuid["1"]?.position, 321, "Progress survives a refresh")
        XCTAssertEqual(byGuid["2"]?.isNew, true)
        XCTAssertEqual(byGuid["0"]?.isNew, false, "An old episode added late isn't new")

        // Same feed again: nothing changes.
        await FeedService.apply(second, to: podcast, context: context)
        XCTAssertEqual(podcast.episodes.count, 3)
    }

    @MainActor
    func testBigFeedLeavesTheScreenResponsive() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let podcast = Podcast(feedURL: "https://x.invalid/big")
        context.insert(podcast)
        let items = (0..<1500).map { item("\($0)", date: "Thu, 03 Dec 2020 06:30:00 GMT") }.joined()
        let parsed = try FeedParser().parse(feedXML(items))
        await FeedService.apply(parsed, to: podcast, context: context)
        try context.save()
        XCTAssertEqual(podcast.episodes.count, 1500)

        // Rereading it with nothing new should barely touch the main thread.
        // Counts the main thread's own work, not time on the clock: a busy build server can park a thread for ages.
        func worked() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9 }
        var longest = 0.0
        var last = worked()
        let watcher = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(5))
                let now = worked()
                longest = max(longest, now - last)
                last = now
            }
        }
        await FeedService.apply(parsed, to: podcast, context: context)
        watcher.cancel()
        print("Longest main-thread work rereading 1,500 episodes: \(longest)s")
        XCTAssertLessThan(longest, 0.25)
    }

    @MainActor
    func testBackgroundReadersLeaveTheMainThread() async throws {
        let container = try makeContainer()
        let onMain = await Task.detached { await BadgeCounter(modelContainer: container).isOnMainThread() }.value
        XCTAssertFalse(onMain)
    }

    @MainActor
    func testLaunchCleanupKeepsWhatYouSaved() throws {
        let container = try makeContainer()
        let context = container.mainContext
        func preview(_ name: String) -> Episode {
            let podcast = Podcast(feedURL: "https://x.invalid/\(name)")
            context.insert(podcast)
            let episode = Episode(key: podcast.feedURL + "#1")
            context.insert(episode)
            episode.feedURL = podcast.feedURL
            episode.podcast = podcast
            return episode
        }
        preview("starred").isStarred = true
        let listed = preview("listed")
        let list = Playlist(name: "Mine", isSmart: false)
        context.insert(list)
        list.episodeKeys = [listed.key]
        let marked = preview("marked")
        context.insert(Bookmark(episodeKey: marked.key, time: 5))
        _ = preview("untouched")
        try context.save()

        FeedService.cleanUpPreviews(context: context, keeping: nil)
        let left = Set(try context.fetch(FetchDescriptor<Podcast>()).map(\.feedURL))
        XCTAssertEqual(left, ["https://x.invalid/starred", "https://x.invalid/listed", "https://x.invalid/marked"])
    }

    @MainActor
    func testArchiveRulesRespectYourChoice() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let podcast = Podcast(feedURL: "https://x.invalid/keep")
        context.insert(podcast)
        podcast.isSubscribed = true
        podcast.keepLatest = 1
        for index in 0..<3 {
            let episode = Episode(key: podcast.feedURL + "#\(index)")
            context.insert(episode)
            episode.feedURL = podcast.feedURL
            episode.guid = "\(index)"
            episode.pubDate = Date().addingTimeInterval(Double(-index) * 86_400)
            episode.podcast = podcast
        }
        Library.autoArchive(context: context, playingKey: podcast.feedURL + "#2")
        let byGuid = Dictionary(uniqueKeysWithValues: podcast.episodes.map { ($0.guid, $0) })
        XCTAssertEqual(byGuid["1"]?.isArchived, true)
        XCTAssertEqual(byGuid["2"]?.isArchived, false, "What's playing stays")
        Library.unarchive(byGuid["1"]!)
        Library.autoArchive(context: context, playingKey: nil)
        XCTAssertEqual(byGuid["1"]?.isArchived, false, "Unarchiving sticks")
    }
}

extension BadgeCounter {
    func isOnMainThread() -> Bool { pthread_main_np() != 0 }
}
