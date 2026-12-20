import CryptoKit
import Foundation
import NaturalLanguage
import Observation
import SwiftData
import UIKit

// MARK: Stored transcripts

struct TranscriptSegment: Codable, Hashable, Sendable {
    /// Seconds from the start, or -1 when the source had no timings.
    var start: Double
    var end: Double
    var text: String
    var speaker: String?
}

struct AdRange: Codable, Hashable, Identifiable, Sendable {
    var id: Int { Int(start) }
    var start: Double
    var end: Double
    var reason: String
    var length: Double { end - start }
}

struct StoredChapter: Codable, Hashable, Sendable {
    var start: Double
    var title: String
}

struct StoredTranscript: Codable, Sendable {
    var key: String
    /// "feed" for the show's own transcript, "device" for one made on the phone.
    var source: String
    var created: Date
    var episodeTitle: String
    var showTitle: String
    var segments: [TranscriptSegment]
    var ads: [AdRange]
    var chapters: [StoredChapter]

    var isTimed: Bool { segments.contains { $0.start >= 0 } }

    /// Readable paragraphs for the transcript sheet.
    var cues: [TranscriptCue] {
        var result: [TranscriptCue] = []
        var start: Double?
        var speaker: String?
        var buffer = ""
        func flush() {
            guard !buffer.isEmpty else { return }
            result.append(TranscriptCue(id: result.count, start: start, speaker: speaker, text: buffer))
            buffer = ""
        }
        for segment in segments {
            if (segment.speaker != nil && segment.speaker != speaker) || buffer.count > 320 { flush() }
            if buffer.isEmpty {
                start = segment.start >= 0 ? segment.start : nil
                if let s = segment.speaker { speaker = s }
            }
            buffer += buffer.isEmpty ? segment.text : " " + segment.text
            if buffer.count > 160, segment.text.hasSuffix(".") || segment.text.hasSuffix("?") || segment.text.hasSuffix("!") { flush() }
        }
        flush()
        return result
    }
}

enum TranscriptStore {
    static var directory: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Transcripts", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func fileURL(_ key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(String(digest.prefix(32)) + ".json")
    }

    static func load(_ key: String) -> StoredTranscript? {
        guard let data = try? Data(contentsOf: fileURL(key)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(StoredTranscript.self, from: data)
    }

    static func save(_ transcript: StoredTranscript) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try? encoder.encode(transcript).write(to: fileURL(transcript.key), options: .atomic)
    }

    static func delete(_ key: String) {
        try? FileManager.default.removeItem(at: fileURL(key))
    }

    static func deleteAll() {
        try? FileManager.default.removeItem(at: directory)
    }

    static func totalSize() -> Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    static func allFiles() -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil))?
            .filter { $0.pathExtension == "json" } ?? []
    }
}

// MARK: Ads

/// What to do with ads in a show. A show can follow the app default (-1).
enum AdMode: Int, CaseIterable, Identifiable {
    case keep = 0, mark, tap, auto
    var id: Int { rawValue }

    var label: String {
        switch self {
        case .keep: "Keep Ads"
        case .mark: "Mark Ads"
        case .tap: "Skip on Tap"
        case .auto: "Skip Automatically"
        }
    }

    static let globalKey = "aux.adMode"
    static var global: AdMode {
        AdMode(rawValue: UserDefaults.standard.object(forKey: globalKey) as? Int ?? AdMode.tap.rawValue) ?? .tap
    }

    static func effective(for podcast: Podcast?) -> AdMode {
        if let podcast, podcast.adMode >= 0, let mode = AdMode(rawValue: podcast.adMode) { return mode }
        return global
    }

    /// 0.7's "Skip Ad Chapters" switch becomes automatic skipping.
    static func migrate() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: globalKey) == nil, defaults.bool(forKey: PlaybackSettings.skipAdChaptersKey) {
            defaults.set(AdMode.auto.rawValue, forKey: globalKey)
        }
    }
}

enum TranscriptAnalysis {
    private static let strong = [
        "brought to you by", "sponsored by", "is sponsored", "are sponsored", "today's sponsor", "our sponsor",
        "support for (this|the) (show|podcast|episode)", "supported by", "promo code", "offer code", "discount code",
        "use (the )?code", "with code", "(dot com|\\.com) ?(/|slash)", "free trial", "first (month|order|box) free",
        "\\d+ ?(%|percent) off", "terms (and conditions )?apply", "visit [a-z]+ ?(dot|\\.) ?com", "go to [a-z]+ ?(dot|\\.) ?com",
        "download the [a-z]+ app", "head (over )?to [a-z]+ ?(dot|\\.) ?com", "money.back guarantee",
        "betterhelp", "squarespace", "hellofresh", "manscaped", "expressvpn", "nordvpn", "athletic greens",
        "ziprecruiter", "factor meals", "shopify\\.com", "rocket money", "liquid i\\.?v"
    ]
    private static let weak = [
        "sign up", "check (them|it) out", "link in the (show notes|description)", "limited time", "special offer",
        "exclusive offer", "listeners of (this|the) (show|podcast)", "for a limited", "get started", "save \\d+"
    ]
    private static let lead = [
        "right back", "quick break", "short break", "word from our", "after (this|the break)", "take a (quick )?break",
        "pay the bills", "ad break"
    ]
    private static let back = ["back to the (show|episode|conversation|interview|game)", "and we're back", "welcome back", "now back to"]

    private static func regex(_ list: [String]) -> NSRegularExpression {
        try! NSRegularExpression(pattern: "\\b(" + list.joined(separator: "|") + ")", options: [.caseInsensitive])
    }
    private static let strongRx = regex(strong)
    private static let weakRx = regex(weak)
    private static let leadRx = regex(lead)
    private static let backRx = regex(back)

    private static func hits(_ rx: NSRegularExpression, _ text: String) -> Int {
        rx.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
    }

    /// Finds ad reads from the words around them: promo codes, "brought to you by", URLs and the like.
    static func ads(in segments: [TranscriptSegment], duration: Double) -> [AdRange] {
        let timed = segments.filter { $0.start >= 0 }
        guard timed.count > 3 else { return [] }
        let scores = timed.map { hits(strongRx, $0.text) * 3 + hits(weakRx, $0.text) }
        var ranges: [AdRange] = []
        var i = 0
        while i < timed.count {
            guard scores[i] >= 3 else { i += 1; continue }
            // Walk back over a lead-in ("we'll be right back", "a word from our sponsor").
            var first = i
            while first > 0, timed[i].start - timed[first - 1].start < 40,
                  scores[first - 1] > 0 || hits(leadRx, timed[first - 1].text) > 0 {
                first -= 1
            }
            // Walk forward while the ad language keeps coming, up to four minutes.
            var last = i
            var total = scores[i]
            var j = i + 1
            var lastHitEnd = timed[i].end
            while j < timed.count, timed[j].start - timed[first].start < 240 {
                if hits(backRx, timed[j].text) > 0 { break }
                if scores[j] > 0 {
                    total += scores[j]
                    last = j
                    lastHitEnd = timed[j].end
                } else if timed[j].start - lastHitEnd > 35 {
                    break
                }
                j += 1
            }
            let start = timed[first].start
            var end = max(timed[last].end, lastHitEnd)
            if end - start < 20 { end = min(start + 30, duration > 0 ? duration : start + 30) }
            if total >= 5, end > start {
                let reason = scores[i] >= 3 ? "Ad read" : "Possible ad"
                ranges.append(AdRange(start: max(start - 1, 0), end: end, reason: reason))
            }
            i = j
        }
        // Join ads that sit back to back.
        var merged: [AdRange] = []
        for range in ranges.sorted(by: { $0.start < $1.start }) {
            if let previous = merged.last, range.start - previous.end < 15 {
                merged[merged.count - 1].end = max(previous.end, range.end)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    // MARK: Chapters

    /// Splits a transcript where the subject changes, and names each part from what it talks about.
    static func chapters(from segments: [TranscriptSegment], duration: Double, ads: [AdRange]) -> [StoredChapter] {
        let timed = segments.filter { $0.start >= 0 }
        guard let lastEnd = timed.last?.end, lastEnd > 900 else { return [] }
        let total = max(duration, lastEnd)

        // ~45 second windows of text.
        var windows: [(start: Double, text: String)] = []
        var buffer = ""
        var windowStart = timed.first?.start ?? 0
        for segment in timed {
            if segment.start - windowStart >= 45, !buffer.isEmpty {
                windows.append((windowStart, buffer))
                buffer = ""
                windowStart = segment.start
            }
            if !ads.contains(where: { segment.start >= $0.start && segment.start < $0.end }) {
                buffer += " " + segment.text
            }
        }
        if !buffer.isEmpty { windows.append((windowStart, buffer)) }
        guard windows.count >= 8, let embedding = NLEmbedding.sentenceEmbedding(for: .english) else { return [] }

        let vectors = windows.map { embedding.vector(for: String($0.text.prefix(1500))) ?? [] }
        func mean(_ range: Range<Int>) -> [Double] {
            let valid = range.map { vectors[$0] }.filter { !$0.isEmpty }
            guard let first = valid.first else { return [] }
            var sum = [Double](repeating: 0, count: first.count)
            for v in valid { for k in 0..<v.count { sum[k] += v[k] } }
            return sum
        }
        func cosine(_ a: [Double], _ b: [Double]) -> Double {
            guard a.count == b.count, !a.isEmpty else { return 1 }
            var dot = 0.0, na = 0.0, nb = 0.0
            for k in 0..<a.count { dot += a[k] * b[k]; na += a[k] * a[k]; nb += b[k] * b[k] }
            return na > 0 && nb > 0 ? dot / (na.squareRoot() * nb.squareRoot()) : 1
        }
        // How different the three windows before each point are from the three after.
        var gaps: [(index: Int, score: Double)] = []
        for index in 2..<(windows.count - 2) {
            let before = mean(max(0, index - 3)..<index)
            let after = mean(index..<min(windows.count, index + 3))
            gaps.append((index, 1 - cosine(before, after)))
        }
        let sorted = gaps.map(\.score).sorted()
        let threshold = sorted[Int(Double(sorted.count) * 0.8)]
        let maxChapters = max(2, min(12, Int(total / 360)))

        var cuts: [Double] = []
        for gap in gaps.sorted(by: { $0.score > $1.score }) where gap.score >= threshold {
            let time = windows[gap.index].start
            if time < 180 || total - time < 180 { continue }
            if cuts.contains(where: { abs($0 - time) < 240 }) { continue }
            cuts.append(time)
            if cuts.count >= maxChapters - 1 { break }
        }
        let starts = [0.0] + cuts.sorted()
        guard starts.count >= 2 else { return [] }

        var chapters: [StoredChapter] = []
        for (n, start) in starts.enumerated() {
            let end = n + 1 < starts.count ? starts[n + 1] : total
            let text = timed.filter { $0.start >= start && $0.start < end }.map(\.text).joined(separator: " ")
            let title = n == 0 && start == 0 && keywords(in: text).isEmpty ? "Opening" : chapterTitle(text, index: n)
            chapters.append(StoredChapter(start: start, title: title))
        }
        return chapters
    }

    private static let stopwords: Set<String> = [
        "thing", "things", "way", "lot", "time", "kind", "something", "anything", "everything", "people", "guy", "guys",
        "stuff", "yeah", "year", "years", "day", "days", "week", "point", "question", "episode", "show", "podcast",
        "today", "part", "bit", "sort", "right", "man", "person", "fact", "case", "idea", "number", "place", "end",
        "minute", "minutes", "moment", "world", "story", "life", "deal", "lots", "folks", "everybody", "anybody", "somebody"
    ]

    static func keywords(in text: String) -> [String] {
        let tagger = NLTagger(tagSchemes: [.lexicalClass, .nameType, .lemma])
        tagger.string = text
        var counts: [String: Double] = [:]
        var display: [String: String] = [:]
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType,
                             options: [.omitWhitespace, .omitPunctuation, .joinNames]) { tag, range in
            let word = String(text[range])
            if let tag, [.personalName, .placeName, .organizationName].contains(tag), word.count > 2 {
                counts[word.lowercased(), default: 0] += 2.5
                display[word.lowercased()] = word
            }
            return true
        }
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .lexicalClass,
                             options: [.omitWhitespace, .omitPunctuation, .omitOther]) { tag, range in
            guard tag == .noun else { return true }
            let word = String(text[range])
            let lemma = tagger.tag(at: range.lowerBound, unit: .word, scheme: .lemma).0?.rawValue.lowercased() ?? word.lowercased()
            guard lemma.count > 3, !stopwords.contains(lemma), word.first?.isLetter == true else { return true }
            counts[lemma, default: 0] += 1
            if display[lemma] == nil { display[lemma] = lemma }
            return true
        }
        return counts.filter { $0.value >= 2 }.sorted { $0.value > $1.value }.prefix(3).compactMap { display[$0.key] }
    }

    private static func chapterTitle(_ text: String, index: Int) -> String {
        let words = keywords(in: text)
        guard !words.isEmpty else { return "Part \(index + 1)" }
        let capped = words.map { $0.prefix(1).uppercased() + $0.dropFirst() }
        switch capped.count {
        case 1: return capped[0]
        case 2: return "\(capped[0]) and \(capped[1])"
        default: return "\(capped[0]), \(capped[1]) and \(capped[2])"
        }
    }

    /// Turns feed transcript cues into segments with end times.
    static func segments(from cues: [TranscriptCue], duration: Double) -> [TranscriptSegment] {
        var result: [TranscriptSegment] = []
        for (n, cue) in cues.enumerated() {
            let start = cue.start ?? -1
            let nextStart = cues[(n + 1)...].first(where: { $0.start != nil })?.start
            let end = start < 0 ? -1 : (nextStart ?? max(duration, start + 10))
            result.append(TranscriptSegment(start: start, end: end, text: cue.text, speaker: cue.speaker))
        }
        return result
    }
}

// MARK: Transcription queue

enum TranscriptSettings {
    static let autoKey = "aux.autoTranscribe"
    static let chargingKey = "aux.transcribeCharging"

    /// "ads": shows that mark or skip ads. "all": every download. "off".
    static var auto: String { UserDefaults.standard.string(forKey: autoKey) ?? "ads" }
    static var onlyWhileCharging: Bool { UserDefaults.standard.bool(forKey: chargingKey) }
}

/// Makes transcripts one episode at a time: the show's own when it has one, otherwise on the phone.
@MainActor
@Observable
final class Transcriber {
    static let shared = Transcriber()

    enum Phase: Equatable {
        case queued
        case downloading
        case transcribing(Double)
        case analyzing
        case failed(String)

        var label: String {
            switch self {
            case .queued: "Waiting to transcribe"
            case .downloading: "Getting the audio"
            case .transcribing(let p): p > 0 ? "Transcribing · \(Int(p * 100))%" : "Transcribing"
            case .analyzing: "Finding chapters and ads"
            case .failed(let message): message
            }
        }
    }

    private(set) var phases: [String: Phase] = [:]
    /// Bumped when a transcript is saved, so open views reload.
    private(set) var savedCount = 0

    @ObservationIgnored private var queue: [(key: String, automatic: Bool)] = []
    @ObservationIgnored private var running = false
    @ObservationIgnored private var container: ModelContainer?
    @ObservationIgnored private weak var engine: PlayerEngine?

    private init() {}

    func configure(container: ModelContainer, engine: PlayerEngine) {
        self.container = container
        self.engine = engine
        UIDevice.current.isBatteryMonitoringEnabled = true
    }

    func phase(_ episode: Episode) -> Phase? { phases[episode.key] }

    static func canTranscribe(_ episode: Episode) -> Bool {
        !episode.isBook && episode.podcast?.isAudiobook != true
    }

    /// You asked for this one: it goes first.
    func request(_ episode: Episode) {
        guard Self.canTranscribe(episode) else { return }
        queue.removeAll { $0.key == episode.key }
        queue.insert((episode.key, false), at: 0)
        phases[episode.key] = .queued
        start()
    }

    func cancel(_ episode: Episode) {
        queue.removeAll { $0.key == episode.key }
        if phases[episode.key] == .queued { phases[episode.key] = nil }
    }

    func clearFailure(_ episode: Episode) {
        if case .failed = phases[episode.key] { phases[episode.key] = nil }
    }

    private var automaticAllowed: Bool {
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return false }
        if TranscriptSettings.onlyWhileCharging {
            let state = UIDevice.current.batteryState
            return state == .charging || state == .full
        }
        return true
    }

    /// Queues downloads (and the episode playing now) that need a transcript for ad handling, or all downloads.
    func scheduleAutomatic() {
        guard TranscriptSettings.auto != "off", automaticAllowed, let context = container?.mainContext else { return }
        var picks: [Episode] = []
        if let current = engine?.current, Self.canTranscribe(current), !current.hasLocalTranscript,
           AdMode.effective(for: current.podcast) != .keep {
            picks.append(current)
        }
        var descriptor = FetchDescriptor<Episode>(predicate: #Predicate { $0.localFileName != nil && !$0.isPlayed && !$0.hasLocalTranscript },
                                                  sortBy: [SortDescriptor(\.pubDate, order: .reverse)])
        descriptor.fetchLimit = 30
        let downloaded = (try? context.fetch(descriptor)) ?? []
        for episode in downloaded where Self.canTranscribe(episode) {
            if TranscriptSettings.auto == "ads", AdMode.effective(for: episode.podcast) == .keep { continue }
            picks.append(episode)
            if picks.count >= 10 { break }
        }
        for episode in picks where phases[episode.key] == nil && !queue.contains(where: { $0.key == episode.key }) {
            queue.append((episode.key, true))
            phases[episode.key] = .queued
        }
        start()
    }

    private func start() {
        guard !running else { return }
        running = true
        Task { await drain() }
    }

    private func drain() async {
        while !queue.isEmpty {
            let job = queue.removeFirst()
            if job.automatic, !automaticAllowed {
                phases[job.key] = nil
                continue
            }
            await process(job.key)
        }
        running = false
    }

    private func episode(_ key: String) -> Episode? {
        guard let context = container?.mainContext else { return nil }
        var descriptor = FetchDescriptor<Episode>(predicate: #Predicate { $0.key == key })
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    private func process(_ key: String) async {
        guard let episode = episode(key) else { phases[key] = nil; return }
        let duration = episode.duration
        let titles = (episode.title, episode.showTitle)
        var source = "device"
        var segments: [TranscriptSegment] = []

        // 1. The show's own transcript, if it has a timed one.
        if let url = episode.transcriptURL {
            phases[key] = .downloading
            if let cues = try? await TranscriptLoader.load(url: url, type: episode.transcriptType) {
                let fromFeed = TranscriptAnalysis.segments(from: cues, duration: duration)
                if fromFeed.contains(where: { $0.start >= 0 }) {
                    segments = fromFeed
                    source = "feed"
                }
            }
        }

        // 2. Otherwise transcribe the audio on the phone.
        if segments.isEmpty {
            var file = episode.localURL
            var temporary: URL?
            if file == nil {
                phases[key] = .downloading
                guard let remote = URL(string: episode.audioURL) else { phases[key] = .failed("No audio to transcribe"); return }
                do {
                    temporary = try await Self.downloadTemporary(remote)
                    file = temporary
                } catch {
                    phases[key] = .failed("Couldn't download the audio")
                    return
                }
            }
            guard let file else { return }
            phases[key] = .transcribing(0)
            do {
                segments = try await Task.detached(priority: .utility) {
                    try await SpeechTranscription.transcribe(file: file, duration: duration) { progress in
                        Task { @MainActor in
                            if case .transcribing = Transcriber.shared.phases[key] {
                                Transcriber.shared.phases[key] = .transcribing(progress)
                            }
                        }
                    }
                }.value
            } catch {
                if let temporary { try? FileManager.default.removeItem(at: temporary) }
                phases[key] = .failed((error as? LocalizedError)?.errorDescription ?? "Transcription failed")
                return
            }
            if let temporary { try? FileManager.default.removeItem(at: temporary) }
            guard !segments.isEmpty else { phases[key] = .failed("No speech found"); return }
        }

        phases[key] = .analyzing
        let finalSegments = segments
        let finalSource = source
        let stored = await Task.detached(priority: .utility) {
            let ads = TranscriptAnalysis.ads(in: finalSegments, duration: duration)
            let chapters = TranscriptAnalysis.chapters(from: finalSegments, duration: duration, ads: ads)
            let transcript = StoredTranscript(key: key, source: finalSource, created: Date(), episodeTitle: titles.0,
                                              showTitle: titles.1, segments: finalSegments, ads: ads, chapters: chapters)
            TranscriptStore.save(transcript)
            return transcript
        }.value

        if let episode = self.episode(key) {
            episode.hasLocalTranscript = true
            try? container?.mainContext.save()
        }
        phases[key] = nil
        savedCount += 1
        TranscriptSearch.shared.invalidate()
        engine?.transcriptSaved(stored)
    }

    /// A feed transcript opened in the sheet gets kept too, for search, chapters and ads.
    func keepFeedTranscript(_ cues: [TranscriptCue], for episode: Episode) {
        guard !episode.hasLocalTranscript, cues.contains(where: { $0.start != nil }) else { return }
        let key = episode.key
        let duration = episode.duration
        let titles = (episode.title, episode.showTitle)
        Task {
            let stored = await Task.detached(priority: .utility) {
                let segments = TranscriptAnalysis.segments(from: cues, duration: duration)
                let ads = TranscriptAnalysis.ads(in: segments, duration: duration)
                let chapters = TranscriptAnalysis.chapters(from: segments, duration: duration, ads: ads)
                let transcript = StoredTranscript(key: key, source: "feed", created: Date(), episodeTitle: titles.0,
                                                  showTitle: titles.1, segments: segments, ads: ads, chapters: chapters)
                TranscriptStore.save(transcript)
                return transcript
            }.value
            if let episode = self.episode(key) {
                episode.hasLocalTranscript = true
                try? container?.mainContext.save()
            }
            savedCount += 1
            TranscriptSearch.shared.invalidate()
            engine?.transcriptSaved(stored)
        }
    }

    func delete(_ episode: Episode) {
        TranscriptStore.delete(episode.key)
        episode.hasLocalTranscript = false
        savedCount += 1
        TranscriptSearch.shared.invalidate()
    }

    func deleteAll() {
        TranscriptStore.deleteAll()
        if let context = container?.mainContext,
           let episodes = try? context.fetch(FetchDescriptor<Episode>(predicate: #Predicate { $0.hasLocalTranscript })) {
            for episode in episodes { episode.hasLocalTranscript = false }
            try? context.save()
        }
        savedCount += 1
        TranscriptSearch.shared.invalidate()
    }

    nonisolated private static func downloadTemporary(_ url: URL) async throws -> URL {
        let (downloaded, response) = try await URLSession.shared.download(from: url)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw URLError(.badServerResponse)
        }
        var ext = url.pathExtension.lowercased()
        if ext.isEmpty || ext.count > 4 {
            ext = (response.mimeType ?? "").contains("mp4") || (response.mimeType ?? "").contains("m4a") ? "m4a" : "mp3"
        }
        let target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext)
        try FileManager.default.moveItem(at: downloaded, to: target)
        return target
    }
}

// MARK: Transcript search

struct TranscriptHit: Identifiable, Hashable, Sendable {
    var id: String { key + "@\(Int(time))" }
    var key: String
    var episodeTitle: String
    var showTitle: String
    var time: Double
    var snippet: String
}

/// Searches every saved transcript. Files are read once, off the main thread.
actor TranscriptIndex {
    private var cache: [String: (episode: String, show: String, segments: [TranscriptSegment])]?

    func invalidate() { cache = nil }

    private func load() -> [String: (episode: String, show: String, segments: [TranscriptSegment])] {
        if let cache { return cache }
        var built: [String: (episode: String, show: String, segments: [TranscriptSegment])] = [:]
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        for file in TranscriptStore.allFiles() {
            guard let data = try? Data(contentsOf: file), let transcript = try? decoder.decode(StoredTranscript.self, from: data) else { continue }
            built[transcript.key] = (transcript.episodeTitle, transcript.showTitle, transcript.segments)
        }
        cache = built
        return built
    }

    func search(_ term: String, limit: Int = 60) -> [TranscriptHit] {
        let needle = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard needle.count >= 3 else { return [] }
        var hits: [TranscriptHit] = []
        for (key, entry) in load() {
            var perEpisode = 0
            for segment in entry.segments {
                guard let range = segment.text.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) else { continue }
                let lower = segment.text.index(range.lowerBound, offsetBy: -60, limitedBy: segment.text.startIndex) ?? segment.text.startIndex
                let upper = segment.text.index(range.upperBound, offsetBy: 80, limitedBy: segment.text.endIndex) ?? segment.text.endIndex
                var snippet = String(segment.text[lower..<upper]).trimmingCharacters(in: .whitespaces)
                if lower > segment.text.startIndex { snippet = "…" + snippet }
                if upper < segment.text.endIndex { snippet += "…" }
                hits.append(TranscriptHit(key: key, episodeTitle: entry.episode, showTitle: entry.show,
                                          time: max(segment.start, 0), snippet: snippet))
                perEpisode += 1
                if perEpisode >= 3 { break }
            }
            if hits.count >= limit { break }
        }
        return hits
    }
}

@MainActor
final class TranscriptSearch {
    static let shared = TranscriptSearch()
    let index = TranscriptIndex()

    func invalidate() {
        Task { await index.invalidate() }
    }
}
