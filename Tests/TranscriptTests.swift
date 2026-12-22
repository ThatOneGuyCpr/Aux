import XCTest
@testable import Aux

final class TranscriptTests: XCTestCase {
    private func segments(_ lines: [String], from start: Double = 600) -> [TranscriptSegment] {
        var time = start
        return lines.map { line in
            let length = max(6, Double(line.count) / 14)
            defer { time += length + 1 }
            return TranscriptSegment(start: time, end: time + length, text: line, speaker: nil)
        }
    }

    func testBackToBackReads() {
        let lines = segments([
            "So I'm watching the game the other day and the refs are just blind.",
            "Anyway, the Celtics lost and I threw the remote.",
            "Alright everybody, Squarespace. Look, you want a website, I don't know why you'd want one.",
            "They got templates, you drag stuff around, it looks good.",
            "Go to squarespace.com slash burr for a free trial.",
            "And when you're ready to launch, use offer code burr to save 10% off your first purchase.",
            "And then Mint Mobile. He's got the wireless company.",
            "Unlimited talk and text, it's like fifteen bucks a month.",
            "They're on the same towers, it's the same thing.",
            "Go to mintmobile.com slash burr.",
            "Anyway, back to the show. So my wife says to me, we need a new couch.",
            "And I'm like what's wrong with the one we got?",
        ])
        let ads = TranscriptAnalysis.ads(in: lines, duration: 3600)
        XCTAssertEqual(ads.count, 1)
        guard let ad = ads.first else { return }
        XCTAssertEqual(ad.start, lines[2].start, accuracy: 10)
        XCTAssertGreaterThanOrEqual(ad.end, lines[9].start)
        XCTAssertLessThanOrEqual(ad.end, lines[10].start + 1)
    }

    func testOrdinaryTalkIsNotAnAd() {
        let lines = segments([
            "I bought a phone last month and the store was a mess.", "The guy told me the premium plan was forty dollars.",
            "I said forty dollars per month for what?", "He said unlimited, and I just walked out.",
            "My brother has the same phone and he hates it.", "We should get lunch sometime, that place on the corner is good.",
            "They changed the menu and I got mad about it.", "Everybody gets mad about menus.",
        ])
        XCTAssertTrue(TranscriptAnalysis.ads(in: lines, duration: 3600).isEmpty)
    }

    func testTranscriptMustMatchTheAudio() {
        let lines = (0..<60).map { TranscriptSegment(start: Double($0) * 30, end: Double($0 + 1) * 30, text: "Line", speaker: nil) }
        XCTAssertTrue(TranscriptAnalysis.linesUp(lines, duration: 1800))
        XCTAssertFalse(TranscriptAnalysis.linesUp(lines, duration: 1920), "Two minutes of ads were added")
        XCTAssertFalse(TranscriptAnalysis.linesUp(lines, duration: 1500))
    }

    func testSearchCrossesLines() async {
        let stored = StoredTranscript(key: "search-test", source: "device", created: Date(), episodeTitle: "E", showTitle: "S",
                                      segments: segments(["He walked into the capitol", "building at noon and sat down."]), ads: [], chapters: [])
        TranscriptStore.save(stored)
        defer { TranscriptStore.delete("search-test") }
        let index = TranscriptIndex()
        let hits = await index.search("Capitol Building").filter { $0.key == "search-test" }
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits.first?.time, 600)
    }

    func testSeriesFromTitles() {
        XCTAssertEqual(SeriesInfo.detect(in: "Caliban's War (The Expanse, Book 2)")?.name, "The Expanse")
        XCTAssertEqual(SeriesInfo.detect(in: "Dune #2")?.index, 2)
        XCTAssertNil(SeriesInfo.detect(in: "The Lighthouse Accounts"))
    }
}
