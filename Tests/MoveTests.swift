import SwiftData
import UIKit
import XCTest
@testable import Aux

/// Moves a big, lived-in library to a brand new install, the way going from LiveContainer to a real app will.
@MainActor
final class MoveTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_798_000_000)

    private func picture(_ color: UIColor) -> String {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40)).image { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        }
        return BackupPicture.save(image.jpegData(compressionQuality: 0.9)!)!
    }

    private func feed(_ show: Int) -> String {
        // The last three are dead: nothing answers on that port.
        show >= 57 ? "http://127.0.0.1:9/feed\(show)" : "https://x.invalid/show\(show)"
    }

    private func fillOld(_ context: ModelContext) -> (custom: String, cover: String) {
        let custom = picture(.red), cover = picture(.blue)
        for s in 0..<60 {
            let show = Podcast(feedURL: feed(s))
            context.insert(show)
            show.title = "Show \(s)"
            show.author = "Author \(s)"
            show.isSubscribed = s % 10 != 9
            show.subscribedAt = now
            show.rating = s % 7 == 0 ? -1 : 1
            show.sortIndex = 60 - s
            if s == 3 {
                show.customArtworkFile = custom
                show.customTitle = "Mine"
                show.customSpeed = 1.4
                show.adMode = AdMode.auto.rawValue
                show.effectsOverride = true
                show.trimLevel = 2
            }
            for e in 0..<120 {
                let episode = Episode(key: show.feedURL + "#\(e)")
                context.insert(episode)
                episode.feedURL = show.feedURL
                episode.guid = "\(e)"
                episode.title = "Episode \(e)"
                episode.audioURL = "https://x.invalid/\(s)-\(e).mp3"
                episode.duration = 3000
                episode.pubDate = now.addingTimeInterval(-Double(e) * 86_400)
                if e > 60 {
                    episode.isPlayed = true
                    episode.lastPlayedAt = now.addingTimeInterval(-Double(e) * 3600)
                }
                if e == 5 { episode.position = 700 + Double(s); episode.lastPlayedAt = now }
                if e == 6 { episode.isStarred = true; episode.starredAt = now }
                if e == 7 { episode.isArchived = true }
                if e == 8 { episode.keepOutOfArchive = true }
                if e == 9 { episode.notAds = "60-90" }
                if e == 10, s < 12 { episode.queueOrder = s + 1 }
                if e == 11 { episode.localFileName = "gone-\(s).mp3" }
                episode.podcast = show
            }
        }
        let list = Playlist(name: "Road Trip", isSmart: false)
        list.episodeKeys = [feed(1) + "#20", feed(2) + "#21", feed(58) + "#22"]
        list.colorHex = 0x123456
        context.insert(list)
        let mark = Bookmark(episodeKey: feed(4) + "#30", time: 95)
        mark.quote = "Exactly what she said"
        mark.wantsQuote = false
        context.insert(mark)

        let book = Podcast(feedURL: "aux-book://old")
        context.insert(book)
        book.isAudiobook = true
        book.title = "Salt and Signal"
        book.customArtworkFile = cover
        let part = Episode(key: book.feedURL + "#book")
        context.insert(part)
        part.feedURL = book.feedURL
        part.duration = 5000
        part.position = 1234
        part.lastPlayedAt = now
        part.bookFiles = "old/001 salt.m4b"
        part.podcast = book
        let line = Bookmark(episodeKey: part.key, time: 60)
        line.quote = "The dates don't agree"
        context.insert(line)
        try? context.save()
        return (custom, cover)
    }

    func testFullLibraryMovesToANewInstall() async throws {
        let old = try makeContainer()
        _ = fillOld(old.mainContext)
        let started = Date()
        let data = try XCTUnwrap(LibraryTransfer().backupData(context: old.mainContext, rate: 1.2))
        print("Backup of 7,200 episodes: \(data.count / 1000) KB in \(String(format: "%.2f", Date().timeIntervalSince(started)))s")
        XCTAssertLessThan(data.count, 6_000_000)
        let backup = try XCTUnwrap(LibraryBackup.decode(data))

        // The new install has read every feed that still answers. Feeds only list their latest 50 episodes.
        let new = try makeContainer()
        let context = new.mainContext
        for s in 0..<57 {
            let show = Podcast(feedURL: feed(s))
            context.insert(show)
            show.title = "Show \(s)"
            for e in 0..<50 {
                let episode = Episode(key: show.feedURL + "#\(e)")
                context.insert(episode)
                episode.feedURL = show.feedURL
                episode.guid = "\(e)"
                episode.title = "Episode \(e)"
                episode.podcast = show
            }
        }
        try context.save()

        let engine = PlayerEngine(context: context)
        let transfer = LibraryTransfer()
        let restoring = Date()
        await transfer.restore(backup, context: context, engine: engine)
        print("Restore took \(String(format: "%.2f", Date().timeIntervalSince(restoring)))s: \(transfer.status ?? "")")
        XCTAssertFalse(transfer.busy)
        XCTAssertEqual(transfer.failures.count, 3)

        func episode(_ show: Int, _ index: Int) throws -> Episode {
            let key = feed(show) + "#\(index)"
            return try XCTUnwrap(try context.fetch(FetchDescriptor<Episode>(predicate: #Predicate { $0.key == key })).first, key)
        }
        let shows = try context.fetch(FetchDescriptor<Podcast>(predicate: #Predicate { !$0.isAudiobook }))
        XCTAssertEqual(shows.count, 60, "Shows whose feeds are gone still come back")
        XCTAssertEqual(shows.filter(\.isSubscribed).count, 54)
        XCTAssertEqual(shows.filter { $0.rating == -1 }.count, 9)

        for s in [0, 31, 58] {
            XCTAssertEqual(try episode(s, 5).position, 700 + Double(s))
            XCTAssertTrue(try episode(s, 6).isStarred)
            XCTAssertTrue(try episode(s, 7).isArchived)
            XCTAssertTrue(try episode(s, 8).keepOutOfArchive)
            XCTAssertEqual(try episode(s, 9).notAds, "60-90")
            // Long gone from the feed, still played, still playable.
            let dropped = try episode(s, 100)
            XCTAssertTrue(dropped.isPlayed)
            XCTAssertEqual(dropped.title, "Episode 100")
            XCTAssertEqual(dropped.audioURL, "https://x.invalid/\(s)-100.mp3")
            XCTAssertNotNil(dropped.podcast)
        }
        XCTAssertEqual(engine.queue().map(\.feedURL), (0..<12).map(feed), "Up Next keeps its order")

        let mine = try XCTUnwrap(shows.first { $0.feedURL == feed(3) })
        XCTAssertEqual(mine.displayTitle, "Mine")
        XCTAssertEqual(mine.customSpeed, 1.4)
        XCTAssertEqual(mine.adMode, AdMode.auto.rawValue)
        XCTAssertEqual(mine.trimLevel, 2)
        let art = try XCTUnwrap(mine.customArtworkFile)
        XCTAssertNotNil(UIImage(contentsOfFile: ArtworkFiles.directory.appendingPathComponent(art).path), "Your own artwork travels")

        let list = try XCTUnwrap(try context.fetch(FetchDescriptor<Playlist>()).first)
        XCTAssertEqual(list.colorHex, 0x123456)
        XCTAssertEqual(Library.episodes(for: list, context: context).count, 3, "Unplayed playlist episodes come along")
        let mark = try XCTUnwrap(try context.fetch(FetchDescriptor<Bookmark>()).first)
        XCTAssertEqual(mark.quote, "Exactly what she said")
        XCTAssertFalse(mark.wantsQuote)

        // The book waits for its audio, cover and quote included, even across another backup.
        let again = try XCTUnwrap(LibraryTransfer().backupData(context: context, rate: 1).flatMap(LibraryBackup.decode))
        XCTAssertNotNil(again.artwork?["aux-book://old"])
        let book = Podcast(feedURL: "aux-book://new")
        context.insert(book)
        book.isAudiobook = true
        book.title = "Salt and Signal"
        let part = Episode(key: book.feedURL + "#book")
        context.insert(part)
        part.feedURL = book.feedURL
        part.duration = 5000
        part.bookFiles = "new/001 salt.m4b"
        part.podcast = book
        BookMemory.claim(book, context: context)
        XCTAssertEqual(part.position, 1234)
        XCTAssertNotNil(book.customArtworkFile)
        XCTAssertTrue(try context.fetch(FetchDescriptor<Bookmark>()).contains { $0.quote == "The dates don't agree" })

        // Doing it twice changes nothing.
        let before = try context.fetchCount(FetchDescriptor<Episode>())
        await transfer.restore(backup, context: context, engine: engine)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Episode>()), before)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Playlist>()), 1)
        engine.unloadIfCurrent(engine.current ?? part)
    }

    func testABrokenNumberDoesNotCostTheBackup() throws {
        let container = try makeContainer()
        let show = Podcast(feedURL: "https://x.invalid/nan")
        container.mainContext.insert(show)
        show.isSubscribed = true
        let episode = Episode(key: "https://x.invalid/nan#1")
        container.mainContext.insert(episode)
        episode.feedURL = show.feedURL
        episode.guid = "1"
        episode.isStarred = true
        episode.duration = .infinity
        episode.podcast = show
        let data = try XCTUnwrap(LibraryTransfer().backupData(context: container.mainContext, rate: 1))
        XCTAssertEqual(LibraryBackup.decode(data)?.episodes.count, 1)
    }

    /// A backup from 0.13 has none of the newer fields.
    func testOlderBackupsStillRestore() async throws {
        let json = """
        {"app":"Aux","format":1,"created":"2026-12-01T00:00:00Z","playbackRate":1,
         "shows":[{"feedURL":"http://127.0.0.1:9/old","title":"Old","subscribed":true}],
         "episodes":[{"feedURL":"http://127.0.0.1:9/old","guid":"a","position":5,"isPlayed":false,"isNew":false}]}
        """
        let backup = try XCTUnwrap(LibraryBackup.decode(Data(json.utf8)))
        let container = try makeContainer()
        let transfer = LibraryTransfer()
        await transfer.restore(backup, context: container.mainContext, engine: PlayerEngine(context: container.mainContext))
        XCTAssertFalse(transfer.busy)
        XCTAssertEqual(try container.mainContext.fetch(FetchDescriptor<Podcast>()).first?.title, "Old")
    }
}
