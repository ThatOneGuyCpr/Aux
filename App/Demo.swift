#if DEBUG
import AVFoundation
import SwiftData
import SwiftUI
import UIKit

/// How the app was started, for tests and screenshots. Not part of release builds.
enum RunMode {
    private static let environment = ProcessInfo.processInfo.environment
    static let isTesting = environment["XCTestConfigurationFilePath"] != nil || NSClassFromString("XCTestCase") != nil
    static let screen = environment["AUX_SCREEN"]
    static let sheet = environment["AUX_SHEET"]
    static let usesDemoLibrary = isTesting || screen != nil

    /// Each run starts from the same place.
    static func clearFiles() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        for name in ["stats.json", "waitingbooks.json", "foryou.json", "Transcripts", "Repeats", "Fingerprints", "Downloads", "Books"] {
            try? FileManager.default.removeItem(at: support.appendingPathComponent(name))
        }
    }
}

/// An invented library: made-up shows, drawn covers and generated audio.
@MainActor
enum DemoLibrary {
    private struct Show {
        let name: String, author: String, category: String, symbol: String, top: Int, bottom: Int
        let about: String
        let episodes: [String]
    }

    private static let shows: [Show] = [
        Show(name: "Second Shift", author: "Harbor Audio", category: "Comedy", symbol: "moon.stars.fill", top: 0x5B2A86, bottom: 0x1B1035,
             about: "Two night nurses talk about everything except work.",
             episodes: ["The Vending Machine Incident", "My Landlord Has a Drone", "We Tried Curling", "An Honest Review of Every Break Room Chair in the Building"]),
        Show(name: "Statehouse Weekly", author: "Capitol Desk", category: "News · Politics", symbol: "building.columns.fill", top: 0x0F4C75, bottom: 0x06202F,
             about: "What passed, what stalled and who changed their vote, from capitols around the country.",
             episodes: ["Budget Night Runs Long", "The Water Bill Nobody Read", "Special Session, Explained", "Five Races to Watch"]),
        Show(name: "Deep Bench", author: "Ninth Inning", category: "Sports", symbol: "baseball.fill", top: 0xC0392B, bottom: 0x4A0E0A,
             about: "Backups, journeymen and the best stories from the end of the bench.",
             episodes: ["Forty Points off the Bench", "The Longest Road Trip", "Trade Deadline Mailbag"]),
        Show(name: "Tidal", author: "Lowtide Media", category: "Science · Nature", symbol: "water.waves", top: 0x1ABC9C, bottom: 0x064D40,
             about: "The ocean, one odd creature at a time.",
             episodes: ["The Eel Question", "Kelp Forests at Night", "A Whale Fall, Ten Years On"]),
        Show(name: "Paper Trail", author: "Longform Collective", category: "True Crime", symbol: "doc.text.magnifyingglass", top: 0xD4A017, bottom: 0x4B3603,
             about: "Investigations told through the documents people hoped nobody would read.",
             episodes: ["Chapter 1: The Ledger", "Chapter 2: Box 114", "Chapter 3: The Notary"]),
        Show(name: "Turnbuckle", author: "Ringside Radio", category: "Sports · Wrestling", symbol: "figure.wrestling", top: 0xE67E22, bottom: 0x5A2A05,
             about: "Shoot interviews and territory-days history.",
             episodes: ["Ribs, Roads and Rental Cars", "The Night the Ring Broke"]),
    ]

    static func cover(_ symbol: String, _ top: Int, _ bottom: Int, name: String) -> String {
        let size = CGSize(width: 900, height: 900)
        let image = UIGraphicsImageRenderer(size: size).image { context in
            let colors = [UIColor(Color(hex: top)).cgColor, UIColor(Color(hex: bottom)).cgColor] as CFArray
            let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
            context.cgContext.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 900, y: 900), options: [])
            let configuration = UIImage.SymbolConfiguration(pointSize: 360, weight: .bold)
            if let glyph = UIImage(systemName: symbol, withConfiguration: configuration)?
                .withTintColor(.white.withAlphaComponent(0.92), renderingMode: .alwaysOriginal) {
                glyph.draw(at: CGPoint(x: 450 - glyph.size.width / 2, y: 450 - glyph.size.height / 2))
            }
        }
        let file = ArtworkFiles.directory.appendingPathComponent("demo-\(name).jpg")
        try? image.jpegData(compressionQuality: 0.9)?.write(to: file)
        return file.absoluteString
    }

    /// A quiet tone with short gaps, as a WAV.
    static func makeAudio(named name: String, seconds: Double) -> URL {
        let url = DownloadPaths.directory.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let count = Int(seconds * 8000)
        // Four seconds repeat exactly, so work those out once.
        let block = (0..<32_000).map { i -> Int16 in
            let t = Double(i) / 8000
            return Int16(t < 3.4 ? sin(t * 2 * .pi * 220) * 2500 : 0).littleEndian
        }.withUnsafeBytes { Data($0) }
        var samples = Data(capacity: count * 2 + block.count)
        while samples.count < count * 2 { samples.append(block) }
        samples = samples.prefix(count * 2)
        var header = Data("RIFF".utf8)
        func add32(_ v: Int) { var x = UInt32(v).littleEndian; withUnsafeBytes(of: &x) { header.append(contentsOf: $0) } }
        func add16(_ v: Int) { var x = UInt16(v).littleEndian; withUnsafeBytes(of: &x) { header.append(contentsOf: $0) } }
        add32(36 + samples.count); header.append(Data("WAVEfmt ".utf8)); add32(16); add16(1); add16(1)
        add32(8000); add32(16000); add16(2); add16(16); header.append(Data("data".utf8)); add32(samples.count)
        try? (header + samples).write(to: url)
        return url
    }

    static func fill(_ context: ModelContext) {
        let now = Date()
        for (s, show) in shows.enumerated() {
            let podcast = Podcast(feedURL: "https://demo.invalid/\(s)")
            context.insert(podcast)
            podcast.title = show.name
            podcast.author = show.author
            podcast.category = show.category
            podcast.summary = show.about
            podcast.cadence = "Weekly"
            podcast.isSubscribed = true
            podcast.rating = 1
            podcast.sortIndex = s
            podcast.subscribedAt = now.addingTimeInterval(Double(-s) * 86_400)
            podcast.artworkURL = cover(show.symbol, show.top, show.bottom, name: "\(s)")
            podcast.episodeCount = show.episodes.count
            podcast.lastRefreshed = now
            for (e, title) in show.episodes.enumerated() {
                let episode = Episode(key: podcast.feedURL + "#\(e)")
                context.insert(episode)
                episode.feedURL = podcast.feedURL
                episode.guid = "\(e)"
                episode.title = title
                episode.summary = "This week: \(title.lowercased()), plus listener mail and a correction we owe you from last time. Recorded live."
                episode.notesHTML = "<p>\(episode.summary)</p><p>02:15 The setup<br>14:40 Listener mail</p><p>Read more at <a href=\"https://example.com\">example.com</a>.</p>"
                episode.pubDate = now.addingTimeInterval(-Double(s) * 9_000 - Double(e) * 7 * 86_400)
                episode.duration = Double(1500 + (s * 613 + e * 977) % 4200)
                episode.audioURL = "https://demo.invalid/\(s)-\(e).mp3"
                episode.isNew = e == 0
                episode.podcast = podcast
            }
            podcast.latestEpisodeDate = now.addingTimeInterval(-Double(s) * 9_000)
        }

        func episode(_ show: Int, _ index: Int) -> Episode? {
            let key = "https://demo.invalid/\(show)#\(index)"
            return try? context.fetch(FetchDescriptor<Episode>(predicate: #Predicate { $0.key == key })).first
        }
        // The one that plays: real audio, chapters, a transcript and an ad.
        if let playing = episode(0, 0) {
            let seconds = RunMode.isTesting ? 90.0 : 600
            _ = makeAudio(named: "demo.wav", seconds: seconds)
            playing.localFileName = "demo.wav"
            playing.duration = seconds
            playing.position = seconds * 0.35
            playing.lastPlayedAt = now
            playing.isNew = false
            playing.hasLocalTranscript = true
            TranscriptStore.save(transcript(for: playing, seconds: seconds))
        }
        episode(1, 1)?.position = 900
        episode(1, 1)?.lastPlayedAt = now.addingTimeInterval(-4000)
        episode(2, 1)?.isPlayed = true
        episode(2, 1)?.lastPlayedAt = now.addingTimeInterval(-90_000)
        episode(3, 1)?.isStarred = true
        for (order, pair) in [(1, 0), (4, 0), (2, 0)].enumerated() { episode(pair.0, pair.1)?.queueOrder = order + 1 }

        let books = [("The Lighthouse Accounts", "Mara Ellison", "The Coastline", 1.0, "sailboat.fill", 0x2C3E50, 0x0B1118),
                     ("Salt and Signal", "Mara Ellison", "The Coastline", 2.0, "antenna.radiowaves.left.and.right", 0x8E44AD, 0x2A0E38),
                     ("How to Read a River", "Tom Adeyemi", "", 0, "drop.fill", 0x2980B9, 0x0B2A40)]
        for (b, item) in books.enumerated() {
            let book = Podcast(feedURL: "aux-book://demo\(b)")
            context.insert(book)
            book.isAudiobook = true
            book.title = item.0
            book.author = item.1
            book.narrator = "June Park"
            book.seriesName = item.2
            book.seriesIndex = item.3
            book.summary = "A keeper's logbook turns up a century late, and the dates in it don't agree with anyone's memory."
            book.artworkURL = cover(item.4, item.5, item.6, name: "book\(b)")
            book.subscribedAt = now
            if b == 1 { book.goalDate = now.addingTimeInterval(10 * 86_400) }
            let part = Episode(key: book.feedURL + "#book")
            context.insert(part)
            part.feedURL = book.feedURL
            part.guid = "book"
            part.title = item.0
            part.duration = Double(28_000 + b * 6_000)
            part.bookFiles = "demo\(b)/001 book.m4b"
            part.position = b == 1 ? 9_000 : 0
            part.isPlayed = b == 0
            part.lastPlayedAt = b == 2 ? nil : now.addingTimeInterval(-Double(b + 1) * 40_000)
            part.podcast = book
        }
        let mark = Bookmark(episodeKey: "https://demo.invalid/0#0", time: 130)
        mark.note = "Good line about the drone"
        mark.episodeTitle = "The Vending Machine Incident"
        mark.showTitle = "Second Shift"
        context.insert(mark)
        try? context.save()
    }

    private static func transcript(for episode: Episode, seconds: Double) -> StoredTranscript {
        let lines = [
            "Welcome back to the show, I'm still tired from last week.",
            "You say that every single week.",
            "The vending machine on four took my dollar again and I have started keeping a list.",
            "A list of what, grievances?",
            "Dates, times and denominations. I'm building a case.",
            "This episode is brought to you by Harbor Mattress.",
            "They ship it in a box, you cut it open, it scares the cat.",
            "Go to harbormattress.com slash shift and use code SHIFT for twenty percent off.",
            "Anyway, back to the show.",
            "So maintenance finally came by, and the guy opens it up and just goes quiet.",
            "How quiet?",
            "He called a second guy. That's never good.",
            "What was in there?",
            "About forty dollars in singles and a note that said please stop.",
        ]
        let step = seconds / Double(lines.count)
        let segments = lines.enumerated().map { index, text in
            TranscriptSegment(start: Double(index) * step, end: Double(index + 1) * step, text: text, speaker: index % 2 == 0 ? "Dana" : "Priya")
        }
        return StoredTranscript(key: episode.key, source: "feed", created: Date(), episodeTitle: episode.title, showTitle: "Second Shift",
                                segments: segments, ads: [AdRange(start: 5 * step, end: 8 * step, reason: "Ad read")],
                                chapters: [StoredChapter(start: 0, title: "The Case Against the Machine"),
                                           StoredChapter(start: 5 * step, title: "Break"),
                                           StoredChapter(start: 8 * step, title: "Forty Dollars in Singles")],
                                analysisVersion: TranscriptAnalysis.version)
    }

    /// Goes straight to the screen a screenshot asked for.
    static func open(router: Router, engine: PlayerEngine, context: ModelContext) {
        guard let screen = RunMode.screen else { return }
        func show(_ index: Int) -> Podcast? { FeedService.existing("https://demo.invalid/\(index)", in: context) }
        // A week of listening, for the stats page.
        for (index, minutes) in [48.0, 95, 20, 130, 66, 12, 84].enumerated() {
            var day = DayStats()
            day.seconds = minutes * 60
            day.finished = Int(minutes / 45)
            day.savedSpeed = minutes * 9
            day.savedSilence = minutes * 3
            day.shows = ["https://demo.invalid/\(index % 3)": minutes * 40, "https://demo.invalid/3": minutes * 20]
            day.hours[8] = minutes * 25
            day.hours[17] = minutes * 35
            let key = ListeningStats.dayKey(Date().addingTimeInterval(-Double(index) * 86_400))
            ListeningStats.shared.merge(StatsData(days: [key: day], titles: [:], seeded: true))
        }
        switch screen {
        case "new": router.tab = .new
        case "browse": router.tab = .browse
        case "search": router.tab = .search
        case "books": router.tab = .books
        case "book":
            router.tab = .books
            if let book = FeedService.existing("aux-book://demo1", in: context) { router.booksPath = [.podcast(book)] }
        case "show":
            router.tab = .shows
            if let podcast = show(1) { router.showsPath = [.podcast(podcast)] }
        case "episode":
            router.tab = .shows
            if let episode = show(1)?.episodes.first(where: { $0.guid == "1" }) { router.showsPath = [.episode(episode)] }
        case "player", "playerAd":
            if screen == "playerAd" { engine.seek(to: 600 * 6.2 / 14) }
            engine.resume()
            router.nowPlayingPresented = true
        case "select", "upnext":
            router.tab = .new
        case "downloads":
            router.tab = .new
            for index in 1...5 { if let episode = show(index)?.episodes.first { DownloadManager.current?.download(episode) } }
        case "undo":
            router.tab = .new
            if let episode = show(3)?.episodes.first { Undoable.markPlayed(episode, engine: engine) }
        default: router.tab = .shows
        }
    }
}
#endif
