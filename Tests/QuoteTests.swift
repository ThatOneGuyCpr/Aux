import SwiftData
import XCTest
@testable import Aux

final class QuoteTests: XCTestCase {
    private func segment(_ start: Double, _ end: Double, _ text: String, _ speaker: String? = nil) -> TranscriptSegment {
        TranscriptSegment(start: start, end: end, text: text, speaker: speaker)
    }

    func testSentencesSplitAndJoin() {
        let lines = SpokenLines.make(from: [
            segment(0, 10, "It passed the House. Then it stalled in"), segment(10, 14, "the Senate."),
            segment(14, 20, "Dr. Lee said no. Who voted for it?"),
        ])
        XCTAssertEqual(lines.map(\.text), ["It passed the House.", "Then it stalled in the Senate.", "Dr. Lee said no.", "Who voted for it?"])
        XCTAssertEqual(lines[0].start, 0)
        XCTAssertEqual(lines[1].start ?? 0, 5.1, accuracy: 0.8)
        XCTAssertEqual(lines[1].end ?? 0, 14, accuracy: 0.1)
        XCTAssertEqual(SpokenLines.index(at: 12, in: lines), 1)
        XCTAssertNil(SpokenLines.index(at: 1, in: []))
    }

    func testSpeakersAreNamedOnlyWhenThereAreSeveral() {
        let lines = SpokenLines.make(from: [segment(0, 3, "How quiet?", "Priya"), segment(3, 6, "He called a second guy.", "Dana"),
                                            segment(6, 9, "That's never good.", "Dana")])
        XCTAssertEqual(QuoteText.words(lines), "Priya: How quiet?\nDana: He called a second guy. That's never good.")
        XCTAssertEqual(QuoteText.words(lines[1...2]), "He called a second guy. That's never good.")
        let source = QuoteText.source(speaker: "Dana", show: "Second Shift", episode: "Pilot", time: 754, date: nil)
        XCTAssertEqual(source, "Dana, on Second Shift, \u{201C}Pilot\u{201D} (12:34)")
    }

    func testBookmarkGrabsWhatWasJustSaid() {
        let lines = SpokenLines.make(from: (0..<20).map { segment(Double($0) * 5, Double($0 + 1) * 5, "This is sentence number \($0) of the show.") })
        let range = SpokenLines.likelyQuote(at: 52, in: lines)
        XCTAssertEqual(range?.upperBound, 10)
        XCTAssertLessThanOrEqual(range?.count ?? 9, 3)
    }

    @MainActor
    func testOldBookmarksGetTheirWords() throws {
        let container = try makeContainer()
        let context = container.mainContext
        let mark = Bookmark(episodeKey: "k", time: 12)
        context.insert(mark)
        let cleared = Bookmark(episodeKey: "k", time: 12)
        cleared.wantsQuote = false
        context.insert(cleared)
        try context.save()
        let stored = StoredTranscript(key: "k", source: "device", created: Date(), episodeTitle: "", showTitle: "",
                                      segments: [segment(0, 5, "First things first."), segment(5, 15, "The bill is dead and everyone knows it.")],
                                      ads: [], chapters: [])
        BookmarkQuotes.fill(from: stored, duration: 15, context: context)
        XCTAssertTrue(mark.quote.contains("The bill is dead"))
        XCTAssertEqual(cleared.quote, "")
    }

    func testNotAnAdRanges() {
        let refused = PlaybackMath.ranges(from: "100-160,300-330,junk,9-2")
        XCTAssertEqual(refused.count, 2)
        XCTAssertGreaterThan(PlaybackMath.overlap(refused[0], 98...150), 0.5)
        XCTAssertEqual(PlaybackMath.overlap(refused[0], 200...260), 0)
    }

    @MainActor
    func testSpeedsStayOnTenths() {
        XCTAssertEqual(PlayerEngine.cleanSpeed(1.2999), 1.3)
        XCTAssertEqual(PlayerEngine.cleanSpeed(9), 3)
        XCTAssertEqual(PlayerEngine.cleanSpeed(0.1), 0.5)
        XCTAssertEqual(PlayerEngine.speeds.count, 26)
    }

    @MainActor
    func testNewEpisodesJoinUpNextInOrder() async throws {
        let container = try makeContainer()
        let context = container.mainContext
        let podcast = Podcast(feedURL: "https://x.invalid/auto")
        context.insert(podcast)
        podcast.isSubscribed = true
        podcast.autoQueue = 1
        let waiting = Episode(key: "other#1")
        context.insert(waiting)
        waiting.queueOrder = 7
        await FeedService.apply(try FeedParser().parse(feedXML(item("1", date: "Thu, 03 Dec 2026 06:30:00 GMT"))), to: podcast, context: context)
        try context.save()
        await FeedService.apply(try FeedParser().parse(feedXML(item("3", date: "Sat, 05 Dec 2026 06:30:00 GMT")
            + item("2", date: "Fri, 04 Dec 2026 06:30:00 GMT") + item("1", date: "Thu, 03 Dec 2026 06:30:00 GMT"))), to: podcast, context: context)
        try context.save()
        let queue = try context.fetch(FetchDescriptor<Episode>(predicate: #Predicate { $0.queueOrder != nil }))
            .sorted { ($0.queueOrder ?? 0) < ($1.queueOrder ?? 0) }
        XCTAssertEqual(queue.map(\.key), ["other#1", "https://x.invalid/auto#2", "https://x.invalid/auto#3"])
    }
}
