import SwiftData
import XCTest
@testable import Aux

@MainActor
final class BackupTests: XCTestCase {
    func testSettingsLeaveOutPrivateKeys() throws {
        let suite = try XCTUnwrap(UserDefaults(suiteName: "aux-test"))
        defer { suite.removePersistentDomain(forName: "aux-test") }
        suite.set("light", forKey: "aux.themeID")
        suite.set(Float(1.5), forKey: "auxPlaybackRate")
        suite.set(true, forKey: "aux.volumeBoost")
        suite.set("secret", forKey: "aux.podcastindex.secret")
        suite.set(Data([1]), forKey: "auxAutoBackupFolder")
        let data = try XCTUnwrap(SettingsBackup.export(from: suite))

        let other = try XCTUnwrap(UserDefaults(suiteName: "aux-test-2"))
        defer { other.removePersistentDomain(forName: "aux-test-2") }
        SettingsBackup.restore(data, to: other)
        XCTAssertEqual(other.string(forKey: "aux.themeID"), "light")
        XCTAssertEqual(other.float(forKey: "auxPlaybackRate"), 1.5)
        XCTAssertTrue(other.bool(forKey: "aux.volumeBoost"))
        XCTAssertNil(other.object(forKey: "aux.podcastindex.secret"))
        XCTAssertNil(other.object(forKey: "auxAutoBackupFolder"))
    }

    private func addBook(_ context: ModelContext, id: String) -> (Podcast, Episode) {
        let book = Podcast(feedURL: "aux-book://\(id)")
        context.insert(book)
        book.isAudiobook = true
        book.title = "Salt and Signal"
        let part = Episode(key: book.feedURL + "#book")
        context.insert(part)
        part.feedURL = book.feedURL
        part.guid = "book"
        part.duration = 5000
        part.bookFiles = "\(id)/001 salt.m4b"
        part.podcast = book
        return (book, part)
    }

    func testAudiobookPicksUpAfterReinstall() throws {
        let old = try makeContainer()
        let (book, part) = addBook(old.mainContext, id: "old")
        book.author = "Mara Ellison"
        part.position = 1234
        part.lastPlayedAt = Date()
        let mark = Bookmark(episodeKey: part.key, time: 60)
        mark.note = "Remember this"
        old.mainContext.insert(mark)
        try old.mainContext.save()

        let data = try XCTUnwrap(LibraryTransfer().backupData(context: old.mainContext, rate: 1))
        let backup = try XCTUnwrap(LibraryBackup.decode(data))
        XCTAssertNotNil(backup.settings)
        XCTAssertNotNil(backup.stats)
        XCTAssertEqual(backup.books?.count, 1)

        // A fresh install: the book's audio isn't there yet, so its place waits.
        let new = try makeContainer()
        let result = BookMemory.restore(backup.books ?? [], context: new.mainContext)
        XCTAssertEqual(result.waiting, 1)
        let (again, partAgain) = addBook(new.mainContext, id: "new")
        BookMemory.claim(again, context: new.mainContext)
        XCTAssertEqual(partAgain.position, 1234)
        XCTAssertEqual(again.author, "Mara Ellison")
        XCTAssertEqual(try new.mainContext.fetch(FetchDescriptor<Bookmark>()).first?.note, "Remember this")
        XCTAssertTrue(BookMemory.waiting().isEmpty)
    }

    func testStatsKeepTheFullerDay() {
        let stats = ListeningStats.shared
        var day = DayStats()
        day.seconds = 500
        stats.merge(StatsData(days: ["2020-01-01": day], titles: [:], seeded: true))
        day.seconds = 100
        stats.merge(StatsData(days: ["2020-01-01": day], titles: [:], seeded: true))
        XCTAssertEqual(stats.data.days["2020-01-01"]?.seconds, 500)
    }

    func testRecapSurvivesNewYear() throws {
        var day = DayStats()
        day.seconds = 7200
        let data = StatsData(days: ["2026-06-01": day], titles: [:], seeded: true)
        let calendar = Calendar.current
        let december = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 31)))
        let january = try XCTUnwrap(calendar.date(from: DateComponents(year: 2027, month: 1, day: 1)))
        XCTAssertEqual(StatsSummary.recapYears(data, now: december), [2026])
        XCTAssertEqual(StatsSummary.recapYears(data, now: january), [2026])
        var both = data
        both.days["2027-01-01"] = day
        XCTAssertEqual(StatsSummary.recapYears(both, now: january), [2027, 2026])
        XCTAssertEqual(StatsSummary.recapYears(both, now: try XCTUnwrap(calendar.date(from: DateComponents(year: 2027, month: 2, day: 1)))), [2027])
        XCTAssertEqual(StatsSummary.recapYears(StatsData(), now: january), [])
    }
}
