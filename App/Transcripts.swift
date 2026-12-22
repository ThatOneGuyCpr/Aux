import AVFoundation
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
    /// Which version of ad and chapter finding made `ads` and `chapters`. Missing on 0.9.0 transcripts.
    var analysisVersion: Int?
    /// Size of the audio file transcribed on the phone, to tell whether a later download is the same copy.
    var audioBytes: Int64?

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

    /// Loads a transcript, redoing its ads and chapters if they came from an older version of Aux.
    static func loadCurrent(_ key: String, duration: Double) -> StoredTranscript? {
        guard var transcript = load(key) else { return nil }
        if (transcript.analysisVersion ?? 1) < TranscriptAnalysis.version {
            transcript.ads = TranscriptAnalysis.ads(in: transcript.segments, duration: duration)
            transcript.chapters = TranscriptAnalysis.chapters(from: transcript.segments, duration: duration, ads: transcript.ads)
            transcript.analysisVersion = TranscriptAnalysis.version
            save(transcript)
        }
        return transcript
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
        if podcast?.isAudiobook == true { return .keep }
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
    /// Bump when ad or chapter finding changes, so saved transcripts get looked at again.
    static let version = 2

    // Closing cues: the web address or code at the end of a read. Weight 4.
    private static let closing = [
        "[a-z0-9]+ ?(\\.|dot) ?com ?(/|slash) ?[a-z]+", "promo code", "offer code", "discount code", "coupon code",
        "use (the )?code", "with (the )?code", "enter (the )?code", "code [a-z]+ at checkout"
    ]
    // Opening cues: how reads start. Weight 3.
    private static let opening = [
        "brought to you by", "sponsored by", "(is|are|was) sponsored", "today's sponsor", "our sponsor", "this week's sponsor",
        "support for (this|the) (show|podcast|episode)", "(is|are) supported by", "partnered with", "presented by",
        "a word from our", "thanks to [a-z ]{2,30} for (sponsoring|supporting)"
    ]
    // Sales language. Weight 1 each.
    private static let sales = [
        "free trial", "first (month|order|box|purchase) free", "\\d+ ?(%|percent) off", "terms (and conditions )?apply",
        "free shipping", "new customers", "money.back guarantee", "no contract", "cancel anytime", "limited time",
        "special offer", "exclusive offer", "listeners (of|to) (this|the) (show|podcast)", "sign up (today|now|at)",
        "download the [a-z]+ app", "(go|head) (over )?to [a-z0-9]+ ?(\\.|dot) ?com", "visit [a-z0-9]+ ?(\\.|dot) ?com",
        "(\\$|dollars? )\\d+ (a|per) month", "per month", "unlimited (talk|text|data)", "wireless", "premium",
        "link in the (show notes|description)", "check (them|it) out", "get started", "save (up to )?\\d+", "risk.free",
        "dot com", "\\.com"
    ]
    // Advertisers heard all over podcasts. Weight 2: a mention alone isn't an ad, but it adds up.
    private static let brands = [
        "mint ?mobile", "squarespace", "betterhelp", "hellofresh", "manscaped", "expressvpn", "nordvpn", "surfshark",
        "athletic greens", "ag1", "ziprecruiter", "zip recruiter", "factor( meals)?", "shopify", "rocket money", "liquid i\\.?v",
        "draftkings", "fanduel", "prizepicks", "underdog", "stamps\\.com", "quip", "blue apron", "mack weldon", "harry's",
        "dollar shave", "bombas", "rocket mortgage", "progressive", "geico", "liberty mutual", "lume", "ritual", "the ridge",
        "true classic", "magic spoon", "cash app", "chime", "masterclass", "babbel", "rosetta stone", "calm app", "headspace",
        "noom", "simplisafe", "indeed", "linkedin jobs", "netsuite", "monday\\.com", "grammarly", "zocdoc", "doordash",
        "aura", "incogni", "deleteme", "helix", "saatva", "brooklinen", "cozy earth", "quince", "omaha steaks", "hims",
        "keeps", "home chef", "green chef", "thrive market", "lmnt", "huel", "mud ?wtr", "vuori", "wix", "godaddy",
        "1password", "policygenius", "ethos", "rakuten", "audible", "uber eats", "lyft", "coinbase", "robinhood",
        "nutrafol", "everlywell", "function health", "ro\\.co", "henson", "meundies", "chubbies", "pela", "olipop",
        "celsius", "rhone", "cuts clothing", "fum", "ka.?chava", "eight sleep", "oura", "whoop", "boll ?& ?branch"
    ]
    // Lines that lead into a break or come back from one.
    private static let lead = [
        "right back", "quick break", "short break", "word from our", "after (this|the break)", "take a (quick )?break",
        "pay the bills", "ad break", "commercial", "speaking of", "all right,? (everybody|folks|listen)"
    ]
    private static let back = ["back to the (show|episode|conversation|interview|game|podcast)", "and we're back",
                               "welcome back", "now back to", "anyway,? (back|where was i)"]

    private static func regex(_ list: [String]) -> NSRegularExpression {
        try! NSRegularExpression(pattern: "\\b(" + list.joined(separator: "|") + ")", options: [.caseInsensitive])
    }
    private static let closingRx = regex(closing)
    private static let openingRx = regex(opening)
    private static let salesRx = regex(sales)
    private static let brandRx = regex(brands)
    private static let leadRx = regex(lead)
    private static let backRx = regex(back)
    private static let urlBrandRx = try! NSRegularExpression(pattern: "\\b([a-z0-9]{3,})(?:\\s?(?:\\.|dot)\\s?com)", options: [.caseInsensitive])
    private static let byBrandRx = try! NSRegularExpression(
        pattern: "(?:brought to you by|sponsored by|supported by|support for (?:this|the) (?:show|podcast|episode) comes from|presented by|partnered with|thanks to) ([a-z0-9][a-z0-9'&]+(?: [a-z0-9][a-z0-9'&]+)?)",
        options: [.caseInsensitive])

    private static func hits(_ rx: NSRegularExpression, _ text: String) -> Int {
        rx.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
    }

    private static func captures(_ rx: NSRegularExpression, _ text: String) -> [String] {
        rx.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard match.numberOfRanges > 1, let range = Range(match.range(at: 1), in: text) else { return nil }
            return String(text[range])
        }
    }

    /// Letters and digits only, so "Mint Mobile", "mintmobile.com" and "mint mobile dot com" all match.
    private static func squash(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    private static let notBrands: Set<String> = ["www", "the", "your", "this", "that", "and", "free", "code", "slash", "show", "podcast"]

    private static func score(_ text: String) -> Int {
        hits(closingRx, text) * 4 + hits(openingRx, text) * 3 + hits(brandRx, text) * 2 + hits(salesRx, text)
    }

    /// Finds ad reads. A read is anchored on its closing address or code, or its "brought to you by",
    /// then stretched back and forward to wherever the same brand is mentioned, so the whole read is covered.
    static func ads(in segments: [TranscriptSegment], duration: Double) -> [AdRange] {
        let timed = segments.filter { $0.start >= 0 && !$0.text.isEmpty }
        guard timed.count > 3 else { return [] }
        let texts = timed.map(\.text)
        let squashed = texts.map(squash)
        let scores = texts.map(score)
        let anchors = texts.indices.filter { hits(closingRx, texts[$0]) > 0 || hits(openingRx, texts[$0]) > 0 }

        var ranges: [AdRange] = []
        for anchor in anchors {
            // The brand behind this read.
            var names = captures(urlBrandRx, texts[anchor]) + captures(byBrandRx, texts[anchor])
            let brandMatches = brandRx.matches(in: texts[anchor], range: NSRange(texts[anchor].startIndex..., in: texts[anchor]))
            names += brandMatches.compactMap { Range($0.range, in: texts[anchor]).map { String(texts[anchor][$0]) } }
            let keys = Set(names.map(squash).filter { $0.count >= 3 && !notBrands.contains($0) })

            func mentions(_ index: Int) -> Bool {
                keys.contains { key in
                    squashed[index].contains(key) || (key.count > 6 && squashed[index].contains(String(key.prefix(key.count - 3))))
                }
            }

            // Back: up to 150 seconds, to the earliest brand mention or the run of sales talk before the anchor.
            var first = anchor
            var k = anchor - 1
            while k >= 0, timed[anchor].start - timed[k].start < 150 {
                if hits(backRx, texts[k]) > 0 { break }
                if mentions(k) || scores[k] >= 2 { first = k }
                k -= 1
            }
            if first > 0, timed[first].start - timed[first - 1].start < 30, hits(leadRx, texts[first - 1]) > 0 { first -= 1 }

            // Forward: up to 150 seconds, while the brand or sales talk continues, stopping at "back to the show".
            var last = anchor
            var j = anchor + 1
            while j < timed.count, timed[j].start - timed[anchor].start < 150 {
                if hits(backRx, texts[j]) > 0 { break }
                if mentions(j) || scores[j] >= 2 { last = j }
                else if timed[j].start - timed[last].end > 30 { break }
                j += 1
            }

            let total = (first...last).reduce(0) { $0 + scores[$1] }
            let hasClosing = (first...last).contains { hits(closingRx, texts[$0]) > 0 }
            let hasBrand = !keys.isEmpty && (first...last).filter(mentions).count >= 2
            guard total >= 6 || (hasClosing && total >= 4) || (hasBrand && total >= 5) else { continue }

            let start = timed[first].start
            var end = timed[last].end > timed[last].start ? timed[last].end : timed[last].start + 8
            if end - start < 20 { end = start + 20 }
            if duration > 0 { end = min(end, duration) }
            guard end > start, end - start < 300 else { continue }
            ranges.append(AdRange(start: max(start - 1, 0), end: end, reason: "Ad read"))
        }

        // Reads back to back (one sponsor straight into the next) become one break.
        var merged: [AdRange] = []
        for range in ranges.sorted(by: { $0.start < $1.start }) {
            if let previous = merged.last, range.start - previous.end < 20 {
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

    /// Whether a transcript's last words land near the end of the audio. When ads were added after the transcript
    /// was made, the audio runs longer and every time past the first ad is wrong.
    static func linesUp(_ segments: [TranscriptSegment], duration: Double) -> Bool {
        guard duration > 0, let last = segments.map(\.start).max(), last >= 0 else { return true }
        return last <= duration + 5 && duration - last <= 50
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
        // Already underway: don't queue a second run behind it.
        if let phase = phases[episode.key], phase != .queued {
            if case .failed = phase {} else { return }
        }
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
        // The episode playing now, even if it's streaming: that means fetching the whole file, so only on Wi-Fi
        // (or when it's downloaded already).
        if let current = engine?.current, Self.canTranscribe(current), !current.hasLocalTranscript,
           AdMode.effective(for: current.podcast) != .keep,
           current.isDownloaded || current.transcriptURL != nil || NetworkStatus.shared.isOnWiFi {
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
        // Sound prints for repeated-ad matching: unplayed downloads in shows that mark or skip ads.
        var printable = FetchDescriptor<Episode>(predicate: #Predicate { $0.localFileName != nil && !$0.isPlayed },
                                                 sortBy: [SortDescriptor(\.pubDate, order: .reverse)])
        printable.fetchLimit = 20
        let printCandidates = ((try? context.fetch(printable)) ?? []).filter {
            Self.canTranscribe($0) && AdMode.effective(for: $0.podcast) != .keep
        }
        AdMatcher.shared.schedule(Array(printCandidates.prefix(10)))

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

    private func fail(_ key: String, _ message: String) {
        phases[key] = .failed(message)
        AuxLog.warning("Transcription failed for \(episode(key)?.title ?? key): \(message)")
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
        var audioBytes: Int64?

        // The real length of the download, since the feed's own figure usually leaves out inserted ads.
        var realDuration = duration
        if let local = episode.localURL, let loaded = try? await AVURLAsset(url: local).load(.duration), loaded.isNumeric, loaded.seconds > 0 {
            realDuration = loaded.seconds
        }
        var fallback: [TranscriptSegment] = []

        // 1. The show's own transcript, if it has a timed one.
        if let url = episode.transcriptURL {
            phases[key] = .downloading
            if let cues = try? await TranscriptLoader.load(url: url, type: episode.transcriptType) {
                let fromFeed = TranscriptAnalysis.segments(from: cues, duration: duration)
                if fromFeed.contains(where: { $0.start >= 0 }) {
                    // One that doesn't line up with this copy is fine to read but wrong for ads, so listen to the audio instead.
                    if episode.isDownloaded, !TranscriptAnalysis.linesUp(fromFeed, duration: realDuration) {
                        fallback = fromFeed
                    } else {
                        segments = fromFeed
                        source = "feed"
                    }
                }
            }
        }

        // 2. Otherwise transcribe the audio on the phone.
        if segments.isEmpty {
            var file = episode.localURL
            var temporary: URL?
            if file == nil {
                phases[key] = .downloading
                guard let remote = URL(string: episode.audioURL) else { fail(key, "No audio to transcribe"); return }
                do {
                    temporary = try await Self.downloadTemporary(remote)
                    file = temporary
                } catch {
                    fail(key, "Couldn't download the audio")
                    return
                }
            }
            guard let file else { return }
            audioBytes = AdMatcher.fileSize(file)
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
                guard !fallback.isEmpty else {
                    fail(key, (error as? LocalizedError)?.errorDescription ?? "Transcription failed")
                    return
                }
                segments = fallback
                source = "feed"
            }
            // Keep the copy that was transcribed as the episode's download, so what plays later is the same
            // audio the times were worked out from (shows that insert ads on the fly vary them per copy).
            if let temporary {
                if let episode = self.episode(key), episode.localFileName == nil {
                    let name = String(UInt64(bitPattern: Int64(key.hashValue))) + "-\(Int(Date().timeIntervalSince1970))." + temporary.pathExtension
                    let destination = DownloadPaths.directory.appendingPathComponent(name)
                    if (try? FileManager.default.moveItem(at: temporary, to: destination)) != nil {
                        episode.localFileName = name
                    } else {
                        try? FileManager.default.removeItem(at: temporary)
                    }
                } else {
                    try? FileManager.default.removeItem(at: temporary)
                }
            }
            guard !segments.isEmpty else { fail(key, "No speech found"); return }
        }

        phases[key] = .analyzing
        let finalSegments = segments
        let finalSource = source
        let finalBytes = audioBytes
        let stored = await Task.detached(priority: .utility) {
            let ads = TranscriptAnalysis.ads(in: finalSegments, duration: duration)
            let chapters = TranscriptAnalysis.chapters(from: finalSegments, duration: duration, ads: ads)
            let transcript = StoredTranscript(key: key, source: finalSource, created: Date(), episodeTitle: titles.0,
                                              showTitle: titles.1, segments: finalSegments, ads: ads, chapters: chapters,
                                              analysisVersion: TranscriptAnalysis.version, audioBytes: finalBytes)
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
        if let episode = self.episode(key), AdMode.effective(for: episode.podcast) != .keep {
            AdMatcher.shared.schedule([episode])
        }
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
                                                  showTitle: titles.1, segments: segments, ads: ads, chapters: chapters,
                                                  analysisVersion: TranscriptAnalysis.version)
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
    private struct Entry {
        var key: String
        var episode: String
        var show: String
        var created: Date
        var segments: [TranscriptSegment]
    }
    private var cache: [Entry]?

    func invalidate() { cache = nil }

    /// Newest transcripts first, so results come back in the same order every time.
    private func load() -> [Entry] {
        if let cache { return cache }
        var built: [Entry] = []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        for file in TranscriptStore.allFiles() {
            guard let data = try? Data(contentsOf: file), let transcript = try? decoder.decode(StoredTranscript.self, from: data) else { continue }
            built.append(Entry(key: transcript.key, episode: transcript.episodeTitle, show: transcript.showTitle,
                               created: transcript.created, segments: transcript.segments))
        }
        built.sort { $0.created > $1.created }
        cache = built
        return built
    }

    func search(_ term: String, limit: Int = 60) -> [TranscriptHit] {
        let needle = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard needle.count >= 3 else { return [] }
        var hits: [TranscriptHit] = []
        let spansWords = needle.contains(" ")
        for entry in load() {
            var perEpisode = 0
            for (index, segment) in entry.segments.enumerated() {
                var text = segment.text
                var range = text.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive])
                if range == nil, spansWords, index + 1 < entry.segments.count {
                    // A phrase can start at the end of one line and finish on the next.
                    let joined = text + " " + entry.segments[index + 1].text
                    if let found = joined.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]),
                       joined.distance(from: joined.startIndex, to: found.lowerBound) < text.count {
                        text = joined
                        range = found
                    }
                }
                guard let range else { continue }
                let lower = text.index(range.lowerBound, offsetBy: -60, limitedBy: text.startIndex) ?? text.startIndex
                let upper = text.index(range.upperBound, offsetBy: 80, limitedBy: text.endIndex) ?? text.endIndex
                var snippet = String(text[lower..<upper]).trimmingCharacters(in: .whitespaces)
                if lower > text.startIndex { snippet = "…" + snippet }
                if upper < text.endIndex { snippet += "…" }
                hits.append(TranscriptHit(key: entry.key, episodeTitle: entry.episode, showTitle: entry.show,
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
