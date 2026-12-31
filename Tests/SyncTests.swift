import SwiftData
import XCTest
@testable import Aux

/// Two pretend devices passing changes to each other, without iCloud in between.
@MainActor
final class SyncTests: XCTestCase {
    /// One device: its library, its ledger, and the records it last saw.
    private final class Device {
        let name: String
        let container: ModelContainer
        var ledger = SyncLedger()
        var groups = SyncGroups(extras: false)
        @MainActor var context: ModelContext { container.mainContext }

        @MainActor init(_ name: String) throws {
            self.name = name
            container = try makeContainer()
        }

        @MainActor func read() async -> [String: SyncItem] {
            try? context.save()
            let container = container, known = Set(ledger.entries.keys), name = name
            return await Task.detached { await SyncReader(modelContainer: container).read(known: known, device: name, stats: StatsData(), settings: nil) }.value
        }

        /// Sends what changed. Returns items and deletions.
        @MainActor func send() async -> ([SyncItem], [String]) {
            let items = await read()
            let changes = ledger.update(with: items, groups: groups)
            return (changes.save.compactMap { items[$0] }, changes.delete)
        }

        @MainActor func take(_ change: ([SyncItem], [String])) async {
            _ = SyncApplier.apply(change.0, deleted: change.1, context: context, engine: nil, groups: groups)
            for id in change.1 { ledger.entries[id] = nil }
            let now = await read()
            for item in change.0 { if let here = now[item.id] { ledger.entries[item.id] = .init(fingerprint: here.fingerprint, modified: item.modified) } }
        }

        @MainActor func episode(_ n: Int) -> Episode? { AuxLibrary.episode("https://x.invalid/s#\(n)", in: context) }
    }

    private func fill(_ device: Device) {
        let show = Podcast(feedURL: "https://x.invalid/s")
        device.context.insert(show)
        show.title = "Show"
        show.isSubscribed = true
        show.lastRefreshed = .now
        for n in 0..<10 {
            let episode = Episode(key: show.feedURL + "#\(n)")
            device.context.insert(episode)
            episode.feedURL = show.feedURL
            episode.guid = "\(n)"
            episode.title = "Episode \(n)"
            episode.audioURL = "https://x.invalid/\(n).mp3"
            episode.podcast = show
        }
    }

    func testAWholeLibraryArrivesOnANewDevice() async throws {
        let phone = try Device("phone"), pad = try Device("pad")
        fill(phone)
        phone.episode(1)?.position = 321
        phone.episode(1)?.lastPlayedAt = .now
        phone.episode(2)?.isStarred = true
        phone.episode(3)?.queueOrder = 2
        phone.episode(4)?.queueOrder = 1
        let show = try XCTUnwrap(FeedService.existing("https://x.invalid/s", in: phone.context))
        show.customSpeed = 1.3
        let list = Playlist(name: "Road Trip", isSmart: false)
        list.episodeKeys = ["https://x.invalid/s#5"]
        phone.context.insert(list)
        let mark = Bookmark(episodeKey: "https://x.invalid/s#1", time: 12)
        mark.quote = "Hello"
        phone.context.insert(mark)

        await pad.take(await phone.send())
        XCTAssertEqual(FeedService.existing("https://x.invalid/s", in: pad.context)?.customSpeed, 1.3)
        XCTAssertEqual(FeedService.existing("https://x.invalid/s", in: pad.context)?.isSubscribed, true)
        XCTAssertEqual(pad.episode(1)?.position, 321)
        XCTAssertEqual(pad.episode(2)?.isStarred, true)
        XCTAssertEqual(AuxLibrary.upNext(in: pad.context).map(\.guid), ["4", "3"])
        XCTAssertEqual(AuxLibrary.playlists(in: pad.context).first?.episodeKeys, ["https://x.invalid/s#5"])
        XCTAssertNotNil(pad.episode(5), "Playlist episodes come along")
        XCTAssertEqual(try pad.context.fetch(FetchDescriptor<Bookmark>()).first?.quote, "Hello")

        // Nothing bounces back.
        let echo = await pad.send()
        XCTAssertTrue(echo.0.isEmpty, "Sent back: \(echo.0.map(\.kind))")
        XCTAssertTrue(echo.1.isEmpty)
        let quiet = await phone.send()
        XCTAssertTrue(quiet.0.isEmpty)
    }

    func testChangesGoBothWays() async throws {
        let phone = try Device("phone"), pad = try Device("pad")
        fill(phone)
        phone.episode(1)?.isStarred = true
        phone.episode(2)?.position = 100
        phone.episode(2)?.lastPlayedAt = .now
        let list = Playlist(name: "Gone Soon", isSmart: false)
        phone.context.insert(list)
        await pad.take(await phone.send())

        pad.episode(2)?.isPlayed = true
        pad.episode(2)?.position = 0
        pad.episode(1)?.isStarred = false
        for list in AuxLibrary.playlists(in: pad.context) { pad.context.delete(list) }
        let change = await pad.send()
        XCTAssertEqual(change.0.count, 2, "Only what changed: \(change.0.map(\.kind))")
        XCTAssertEqual(change.1.count, 1)
        await phone.take(change)
        XCTAssertEqual(phone.episode(2)?.isPlayed, true)
        XCTAssertEqual(phone.episode(1)?.isStarred, false, "Taking a star away travels too")
        XCTAssertTrue(AuxLibrary.playlists(in: phone.context).isEmpty)
    }

    func testUnfollowingAndTurningOffASpeedTravel() async throws {
        let phone = try Device("phone"), pad = try Device("pad")
        fill(phone)
        FeedService.existing("https://x.invalid/s", in: phone.context)?.customSpeed = 2
        await pad.take(await phone.send())
        let show = try XCTUnwrap(FeedService.existing("https://x.invalid/s", in: phone.context))
        show.customSpeed = nil
        show.isSubscribed = false
        show.rating = 0
        await pad.take(await phone.send())
        let there = try XCTUnwrap(FeedService.existing("https://x.invalid/s", in: pad.context))
        XCTAssertNil(there.customSpeed)
        XCTAssertFalse(there.isSubscribed)
    }

    /// A new or wiped device has an empty library. That must never read as "delete everything".
    func testAnEmptyDeviceDeletesNothing() async throws {
        let phone = try Device("phone"), empty = try Device("empty")
        fill(phone)
        phone.context.insert(Playlist(name: "Keep", isSmart: false))
        let first = await phone.send()
        XCTAssertFalse(first.0.isEmpty)
        let nothing = await empty.send()
        XCTAssertTrue(nothing.1.isEmpty)
        // Losing track of episodes isn't deleting them either.
        phone.episode(3).map { phone.context.delete($0) }
        let later = await phone.send()
        XCTAssertTrue(later.1.isEmpty)
    }

    func testSwitchedOffGroupsStayPut() async throws {
        let phone = try Device("phone"), pad = try Device("pad")
        fill(phone)
        phone.episode(1)?.queueOrder = 1
        phone.groups.upNext = false
        let change = await phone.send()
        XCTAssertFalse(change.0.contains { $0.kind == .queue })
        pad.groups.position = false
        await pad.take(change)
        XCTAssertNil(pad.episode(1), "Positions are off on this one")
    }

    func testTwoDevicesStatsAddUp() {
        var a = DayStats(), b = DayStats()
        a.seconds = 600
        a.shows = ["x": 600]
        b.seconds = 300
        b.shows = ["x": 200, "y": 100]
        XCTAssertEqual(a.adding(b).seconds, 900)
        XCTAssertEqual(a.adding(b).shows["x"], 800)
        a.estimated = true
        XCTAssertEqual(a.adding(b).seconds, 300, "A real day beats a guess")
        b.estimated = true
        XCTAssertEqual(a.adding(b).seconds, 600, "Two guesses don't add")
    }
}

/// The rest of 1.0 that can be checked without a phone.
@MainActor
final class OneTests: XCTestCase {
    func testNotificationsGroup() {
        func note(_ n: Int, downloaded: Bool = false) -> Notifier.Note {
            Notifier.Note(key: "k\(n)", feedURL: "f\(n)", show: "Show \(n)", title: "Title \(n)", art: nil, downloading: false, downloaded: downloaded)
        }
        let three = Notifier.messages([note(1, downloaded: true), note(2), note(3)])
        XCTAssertEqual(three.map(\.body), ["\u{201C}Title 1\u{201D} is out and downloaded.", "\u{201C}Title 2\u{201D} is out.", "\u{201C}Title 3\u{201D} is out."])
        let many = Notifier.messages((1...5).map { note($0) })
        XCTAssertEqual(many.count, 3)
        XCTAssertEqual(many.last?.title, "3 more new episodes")
        XCTAssertEqual(many.last?.body, "Show 3, Show 4, and Show 5")
        XCTAssertTrue(Notifier.messages([]).isEmpty)
        XCTAssertTrue(Notifier.goalLine(seconds: 2280, hour: 19, by: .now).hasPrefix("38 min tonight keeps you on track"))
    }

    func testSpokenNames() {
        let shows = ["The Daily", "Second Shift", "Bill Burr's Monday Morning Podcast", "Statehouse Weekly", "Tidal"]
        func said(_ words: String) -> String? { Spoken.best(words, in: shows) { $0 }.first }
        XCTAssertEqual(said("the daily"), "The Daily")
        XCTAssertEqual(said("second shift podcast"), "Second Shift")
        XCTAssertEqual(said("state house weekly"), "Statehouse Weekly")
        XCTAssertEqual(said("bill burr"), "Bill Burr's Monday Morning Podcast")
        XCTAssertNil(said("some other thing"))
    }

    func testWidgetsReloadOnlyWhenTheyShouldLookDifferent() {
        var old = WidgetSnapshot.sample
        old.updated = .now
        XCTAssertEqual(WidgetFeed.kinds(from: old, to: old), [])
        var new = old
        new.isPlaying = true
        XCTAssertEqual(WidgetFeed.kinds(from: old, to: new), ["resume"])
        new = old
        new.upNext.removeFirst()
        XCTAssertEqual(WidgetFeed.kinds(from: old, to: new), ["upnext"])
        // Two minutes on while playing is what the widget already expects.
        old.isPlaying = true
        old.updated = Date().addingTimeInterval(-120)
        new = old
        new.current?.position += 120
        XCTAssertEqual(WidgetFeed.kinds(from: old, to: new), [])
    }

    func testDownloadActivityAddsUp() {
        let started = Date().addingTimeInterval(-10)
        let state = ActivityKeeper.state(["a": .init(bytes: 100, fraction: 1, done: true), "b": .init(bytes: 100, fraction: 0.5),
                                          "c": .init(bytes: 500, failed: true)], started: started, waiting: false)
        XCTAssertEqual(state.done, 1)
        XCTAssertEqual(state.total, 3)
        XCTAssertEqual(state.fraction, 0.75, accuracy: 0.01)
        XCTAssertFalse(state.finished)
        XCTAssertEqual(state.ends?.timeIntervalSinceNow ?? 0, 3.3, accuracy: 0.6)
    }

    func testWhatYouPlayOnTheWatchCountsHere() throws {
        let container = try makeContainer()
        let episode = Episode(key: "https://x.invalid/w#1")
        container.mainContext.insert(episode)
        episode.position = 10
        episode.lastPlayedAt = .now.addingTimeInterval(-600)
        let progress = WatchProgress(key: episode.key, position: 900, played: false, at: .now, listened: 0)
        let back = try XCTUnwrap(WatchLink.unpack(WatchProgress.self, WatchLink.pack(progress)))
        WatchBridge.take(back, context: container.mainContext, engine: nil)
        XCTAssertEqual(episode.position, 900)
        // An older report that arrives late changes nothing.
        WatchBridge.take(WatchProgress(key: episode.key, position: 5, played: false, at: .now.addingTimeInterval(-3600), listened: 0),
                         context: container.mainContext, engine: nil)
        XCTAssertEqual(episode.position, 900)
        for command in [WatchLink.Command.playPause, .play(key: "a#b"), .speed(1.4), .sleep(minutes: 15)] {
            XCTAssertEqual(WatchLink.unpack(WatchLink.Command.self, WatchLink.pack(command)), command)
        }
    }

    func testBackgroundDownloadLabels() throws {
        let task = URLSession.shared.downloadTask(with: try XCTUnwrap(URL(string: "https://x.invalid/a.mp3")))
        task.taskDescription = "https://x.invalid/feed#guid\nwith a break\nfile.mp3"
        let parts = try XCTUnwrap(DownloadRelay.parts(task))
        XCTAssertEqual(parts.key, "https://x.invalid/feed#guid\nwith a break")
        XCTAssertEqual(parts.name, "file.mp3")
        task.cancel()
    }
}
