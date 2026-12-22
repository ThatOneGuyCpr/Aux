import Accelerate
import AVFoundation
import CryptoKit
import Foundation
import Observation
import SwiftData

// MARK: Fingerprints

/// A compact sound print of an episode: one 32-bit value every 32 ms, from how energy shifts across
/// 33 frequency bands (the Haitsma-Kalker method). The same stretch of audio gives nearly the same values
/// wherever it turns up, which is how an ad inserted into many episodes gets spotted.
enum Fingerprinter {
    static let sampleRate = 8000.0
    static let frameSize = 1024
    static let hop = 256
    static var framesPerSecond: Double { sampleRate / Double(hop) }

    enum FingerprintError: Error { case noAudio, unreadable }

    static func fingerprint(file: URL) async throws -> [UInt32] {
        let asset = AVURLAsset(url: file)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { throw FingerprintError.noAudio }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw FingerprintError.unreadable }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? FingerprintError.unreadable }

        let analyzer = FrameAnalyzer()
        var pending: [Float] = []
        pending.reserveCapacity(frameSize * 8)
        var hashes: [UInt32] = []

        while let buffer = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let length = CMBlockBufferGetDataLength(block)
            let count = length / MemoryLayout<Float>.size
            guard count > 0 else { continue }
            let start = pending.count
            pending.append(contentsOf: repeatElement(0, count: count))
            pending.withUnsafeMutableBytes { raw in
                _ = CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count * MemoryLayout<Float>.size,
                                               destination: raw.baseAddress! + start * MemoryLayout<Float>.size)
            }
            var offset = 0
            while pending.count - offset >= frameSize {
                hashes.append(pending.withUnsafeBufferPointer { analyzer.hash(UnsafeBufferPointer(rebasing: $0[offset..<(offset + frameSize)])) })
                offset += hop
            }
            if offset > 0 { pending.removeFirst(offset) }
        }
        if reader.status == .failed { throw reader.error ?? FingerprintError.unreadable }
        return hashes
    }

    /// One frame's worth of FFT work, set up once and reused.
    final class FrameAnalyzer {
        private let log2n = vDSP_Length(10)
        private let setup: FFTSetup
        private var window = [Float](repeating: 0, count: Fingerprinter.frameSize)
        private var windowed = [Float](repeating: 0, count: Fingerprinter.frameSize)
        private var real = [Float](repeating: 0, count: Fingerprinter.frameSize / 2)
        private var imag = [Float](repeating: 0, count: Fingerprinter.frameSize / 2)
        private var power = [Float](repeating: 0, count: Fingerprinter.frameSize / 2)
        private var previous = [Float](repeating: 0, count: 33)
        private var bands = [Float](repeating: 0, count: 33)
        private let edges: [Int]

        init() {
            setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
            vDSP_hann_window(&window, vDSP_Length(Fingerprinter.frameSize), Int32(vDSP_HANN_NORM))
            // 34 edges, log-spaced from 300 Hz to 2 kHz, as FFT bin numbers.
            let binWidth = Fingerprinter.sampleRate / Double(Fingerprinter.frameSize)
            edges = (0...33).map { k in Int((300 * pow(2000.0 / 300.0, Double(k) / 33)) / binWidth) }
        }

        deinit { vDSP_destroy_fftsetup(setup) }

        func hash(_ samples: UnsafeBufferPointer<Float>) -> UInt32 {
            let n = vDSP_Length(Fingerprinter.frameSize)
            var rms: Float = 0
            vDSP_rmsqv(samples.baseAddress!, 1, &rms, n)
            vDSP_vmul(samples.baseAddress!, 1, window, 1, &windowed, 1, n)
            real.withUnsafeMutableBufferPointer { rp in
                imag.withUnsafeMutableBufferPointer { ip in
                    var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                    windowed.withUnsafeBufferPointer { wp in
                        wp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: Fingerprinter.frameSize / 2) {
                            vDSP_ctoz($0, 2, &split, 1, n / 2)
                        }
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    vDSP_zvmags(&split, 1, &power, 1, n / 2)
                }
            }
            for b in 0..<33 {
                var sum: Float = 0
                let lo = max(edges[b], 1), hi = max(edges[b + 1], lo + 1)
                for bin in lo..<min(hi, power.count) { sum += power[bin] }
                bands[b] = sum
            }
            var value: UInt32 = 0
            for m in 0..<32 {
                let diff = (bands[m] - bands[m + 1]) - (previous[m] - previous[m + 1])
                if diff > 0 { value |= 1 << UInt32(m) }
            }
            swap(&previous, &bands)
            // Near silence gives meaningless values; 0 marks a frame to ignore.
            return rms < 0.004 ? 0 : (value == 0 ? 1 : value)
        }
    }
}

struct FingerprintMeta: Codable, Sendable {
    var key: String
    var feedURL: String
    var created: Date
    var frames: Int
    /// Size of the audio file it came from, to tell whether a later download is the same copy.
    var audioBytes: Int64
}

enum FingerprintStore {
    static let keep = 60

    static var directory: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Fingerprints", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    private static var indexURL: URL { directory.appendingPathComponent("index.json") }

    static func fileURL(_ key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(digest + ".fp")
    }

    static func index() -> [FingerprintMeta] {
        guard let data = try? Data(contentsOf: indexURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([FingerprintMeta].self, from: data)) ?? []
    }

    private static func writeIndex(_ metas: [FingerprintMeta]) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try? encoder.encode(metas).write(to: indexURL, options: .atomic)
    }

    static func meta(_ key: String) -> FingerprintMeta? { index().first { $0.key == key } }

    static func save(_ hashes: [UInt32], meta: FingerprintMeta) {
        let data = hashes.withUnsafeBufferPointer { Data(buffer: $0) }
        try? data.write(to: fileURL(meta.key), options: .atomic)
        var metas = index().filter { $0.key != meta.key }
        metas.append(meta)
        metas.sort { $0.created > $1.created }
        for old in metas.dropFirst(keep) { try? FileManager.default.removeItem(at: fileURL(old.key)) }
        writeIndex(Array(metas.prefix(keep)))
    }

    static func load(_ key: String) -> [UInt32]? {
        guard let data = try? Data(contentsOf: fileURL(key)), data.count % 4 == 0 else { return nil }
        return data.withUnsafeBytes { Array($0.bindMemory(to: UInt32.self)) }
    }

    static func deleteAll() {
        try? FileManager.default.removeItem(at: directory)
        RepeatStore.deleteAll()
    }
}

// MARK: Repeats found

struct RepeatInfo: Codable, Sendable {
    var ranges: [AdRange]
    var audioBytes: Int64
}

enum RepeatStore {
    static var directory: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Repeats", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func fileURL(_ key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(digest + ".json")
    }

    static func load(_ key: String) -> RepeatInfo? {
        guard let data = try? Data(contentsOf: fileURL(key)) else { return nil }
        return try? JSONDecoder().decode(RepeatInfo.self, from: data)
    }

    static func save(_ info: RepeatInfo, key: String) {
        try? JSONEncoder().encode(info).write(to: fileURL(key), options: .atomic)
    }

    /// Adds ranges to an episode's list, joining any that overlap.
    static func merge(_ ranges: [AdRange], into key: String, audioBytes: Int64) {
        var info = load(key) ?? RepeatInfo(ranges: [], audioBytes: audioBytes)
        info.ranges = AdMatcher.joined(info.ranges + ranges)
        save(info, key: key)
    }

    static func deleteAll() {
        try? FileManager.default.removeItem(at: directory)
    }
}

// MARK: Matching

enum RepeatFinder {
    struct Other: Sendable {
        var meta: FingerprintMeta
        var hashes: [UInt32]
    }

    struct Found: Sendable {
        var otherIndex: Int
        var start: Int
        var end: Int
        var offset: Int
    }

    /// Stretches of `target` that also occur in other episodes, at least `minFrames` long.
    static func repeats(in target: [UInt32], others: [Other], minFrames: Int) -> [Found] {
        guard !target.isEmpty, !others.isEmpty else { return [] }

        // Index every 2nd frame of the others: hash in the top 32 bits, which episode and frame below.
        var entries: [UInt64] = []
        entries.reserveCapacity(others.reduce(0) { $0 + $1.hashes.count / 2 })
        for (index, other) in others.enumerated() where index < 255 {
            var frame = 0
            while frame < other.hashes.count {
                let hash = other.hashes[frame]
                if hash != 0 { entries.append(UInt64(hash) << 32 | UInt64(index) << 24 | UInt64(frame / 2)) }
                frame += 2
            }
        }
        entries.sort()

        func range(of hash: UInt32) -> Range<Int> {
            let low = UInt64(hash) << 32, high = low | 0xFFFF_FFFF
            var a = 0, b = entries.count
            while a < b { let m = (a + b) / 2; if entries[m] < low { a = m + 1 } else { b = m } }
            var c = a, d = entries.count
            while c < d { let m = (c + d) / 2; if entries[m] <= high { c = m + 1 } else { d = m } }
            return a..<c
        }

        // Vote on (episode, time offset) pairs: real repeats pile up votes at one offset.
        var votes: [Int64: Int] = [:]
        for t in 0..<target.count {
            let hash = target[t]
            guard hash != 0 else { continue }
            for flip in -1..<32 {
                let probe = flip < 0 ? hash : hash ^ (1 << UInt32(flip))
                let hits = range(of: probe)
                // Very common values (steady tones, music beds) say nothing.
                guard !hits.isEmpty, hits.count <= 40 else { continue }
                for i in hits {
                    let entry = entries[i]
                    let other = Int((entry >> 24) & 0xFF)
                    let frame = Int(entry & 0xFF_FFFF) * 2
                    let key = Int64(other) << 32 | Int64(Int32(truncatingIfNeeded: frame - t)) & 0xFFFF_FFFF
                    votes[key, default: 0] += 1
                }
            }
        }

        let candidates = votes.filter { $0.value >= 5 }.sorted { $0.value > $1.value }.prefix(40)
        var found: [Found] = []
        var checked = Set<Int64>()
        for (key, _) in candidates {
            let other = Int(key >> 32)
            let offset = Int(Int32(truncatingIfNeeded: key & 0xFFFF_FFFF))
            // Neighboring offsets are the same match.
            let bucket = Int64(other) << 32 | Int64(offset / 3)
            guard checked.insert(bucket).inserted else { continue }
            found += verify(target, others[other].hashes, offset: offset, otherIndex: other, minFrames: minFrames)
        }
        return found
    }

    /// Walks the two prints side by side at one offset and keeps the stretches where they agree.
    private static func verify(_ a: [UInt32], _ b: [UInt32], offset: Int, otherIndex: Int, minFrames: Int) -> [Found] {
        let start = max(0, -offset), end = min(a.count, b.count - offset)
        guard end - start > minFrames else { return [] }
        let window = 62
        var errors = [Int](repeating: 16, count: end - start)
        for t in start..<end {
            let x = a[t], y = b[t + offset]
            if x != 0, y != 0 { errors[t - start] = (x ^ y).nonzeroBitCount }
        }
        // Average bit errors over two seconds; random audio sits near 16 of 32.
        var good = [Bool](repeating: false, count: errors.count)
        var sum = errors.prefix(window).reduce(0, +)
        for i in 0..<errors.count {
            if i + window < errors.count { sum += errors[i + window] - errors[i] }
            good[i] = Double(sum) / Double(window) < 10.5
        }
        var runs: [Found] = []
        var runStart: Int?
        var gap = 0
        for i in 0..<good.count {
            if good[i] {
                if runStart == nil { runStart = i }
                gap = 0
            } else if let s = runStart {
                gap += 1
                if gap > 62 {
                    let e = i - gap
                    if e - s >= minFrames { runs.append(Found(otherIndex: otherIndex, start: s + start, end: e + start + window, offset: offset)) }
                    runStart = nil
                    gap = 0
                }
            }
        }
        if let s = runStart, good.count - gap - s >= minFrames {
            runs.append(Found(otherIndex: otherIndex, start: s + start, end: min(good.count - gap + start + window, a.count), offset: offset))
        }
        return runs
    }
}

/// Fingerprints downloaded episodes in the background and marks audio that repeats across them:
/// ads inserted by the host's ad server, which don't always mention a code or website.
@MainActor
@Observable
final class AdMatcher {
    static let shared = AdMatcher()
    static let enabledKey = "aux.matchRepeatedAds"
    static var enabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    private(set) var working: String?
    @ObservationIgnored private var queue: [String] = []
    @ObservationIgnored private var running = false
    /// Files that couldn't be read this session, or are too short to bother with.
    @ObservationIgnored private var failed: Set<String> = []
    @ObservationIgnored private var container: ModelContainer?
    @ObservationIgnored private weak var engine: PlayerEngine?

    func configure(container: ModelContainer, engine: PlayerEngine) {
        self.container = container
        self.engine = engine
    }

    nonisolated static func joined(_ ranges: [AdRange]) -> [AdRange] {
        var merged: [AdRange] = []
        for range in ranges.sorted(by: { $0.start < $1.start }) {
            if let last = merged.last, range.start - last.end < 3 {
                merged[merged.count - 1].end = max(last.end, range.end)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    nonisolated static func fileSize(_ url: URL?) -> Int64 {
        guard let url else { return 0 }
        return Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    /// Queues unplayed downloads in shows that mark or skip ads.
    func schedule(_ episodes: [Episode]) {
        guard Self.enabled else { return }
        let known = Dictionary(FingerprintStore.index().map { ($0.key, $0.audioBytes) }, uniquingKeysWith: { a, _ in a })
        for episode in episodes where episode.isDownloaded && !failed.contains(episode.key) && !queue.contains(episode.key) {
            // Done already, unless this download is a different copy from the one that was matched.
            if let bytes = known[episode.key] {
                let size = Self.fileSize(episode.localURL)
                if size == 0 || bytes == 0 || abs(Double(size - bytes)) / Double(bytes) < 0.01 { continue }
            }
            queue.append(episode.key)
        }
        guard !running, !queue.isEmpty else { return }
        running = true
        Task { await drain() }
    }

    private func drain() async {
        while !queue.isEmpty {
            let key = queue.removeFirst()
            await process(key, file: nil)
        }
        working = nil
        running = false
    }

    private func episode(_ key: String) -> Episode? {
        guard let context = container?.mainContext else { return nil }
        var descriptor = FetchDescriptor<Episode>(predicate: #Predicate { $0.key == key })
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    /// Fingerprints one episode (from its download, or a file handed in), then looks for repeats.
    func process(_ key: String, file given: URL?) async {
        guard Self.enabled, let episode = episode(key), let file = given ?? episode.localURL else { return }
        working = episode.title
        let feedURL = episode.feedURL
        let duration = episode.duration
        let bytes = Self.fileSize(file)
        let started = Date()
        do {
            let hashes = try await Task.detached(priority: .utility) { try await Fingerprinter.fingerprint(file: file) }.value
            guard hashes.count > Int(Fingerprinter.framesPerSecond * 60) else {
                failed.insert(key)
                return
            }
            let meta = FingerprintMeta(key: key, feedURL: feedURL, created: Date(), frames: hashes.count, audioBytes: bytes)
            let result = await Task.detached(priority: .utility) { () -> (target: [AdRange], mirrored: [(String, [AdRange], Int64)]) in
                FingerprintStore.save(hashes, meta: meta)
                return Self.match(hashes, meta: meta, duration: duration)
            }.value
            RepeatStore.save(RepeatInfo(ranges: result.target, audioBytes: bytes), key: key)
            for (otherKey, ranges, otherBytes) in result.mirrored {
                RepeatStore.merge(ranges, into: otherKey, audioBytes: otherBytes)
                engine?.repeatsUpdated(otherKey)
            }
            engine?.repeatsUpdated(key)
            AuxLog.info(String(format: "Matched audio for %@ in %.1fs: %d repeated stretch%@", episode.title,
                               Date().timeIntervalSince(started), result.target.count, result.target.count == 1 ? "" : "es"))
        } catch {
            failed.insert(key)
            AuxLog.warning("Couldn't fingerprint \(episode.title): \(error.localizedDescription)")
        }
    }

    /// Compares a new print with recent ones from the same show and others, and decides which repeats are ads.
    nonisolated private static func match(_ hashes: [UInt32], meta: FingerprintMeta, duration: Double)
        -> (target: [AdRange], mirrored: [(String, [AdRange], Int64)]) {
        let all = FingerprintStore.index().filter { $0.key != meta.key }
        let sameShow = all.filter { $0.feedURL == meta.feedURL }.prefix(12)
        let otherShows = all.filter { $0.feedURL != meta.feedURL }.prefix(28)
        let others: [RepeatFinder.Other] = (Array(sameShow) + Array(otherShows)).compactMap { other in
            FingerprintStore.load(other.key).map { RepeatFinder.Other(meta: other, hashes: $0) }
        }
        guard !others.isEmpty else { return ([], []) }

        let fps = Fingerprinter.framesPerSecond
        let found = RepeatFinder.repeats(in: hashes, others: others, minFrames: Int(10 * fps))
        let sameCompared = others.filter { $0.meta.feedURL == meta.feedURL }.count
        let length = duration > 0 ? duration : Double(hashes.count) / fps

        // Group matches that cover the same stretch of this episode.
        struct Group { var start: Int; var end: Int; var sameShow: Set<String>; var otherShow: Set<String>; var hits: [RepeatFinder.Found] }
        var groups: [Group] = []
        for hit in found.sorted(by: { $0.start < $1.start }) {
            let other = others[hit.otherIndex].meta
            let same = other.feedURL == meta.feedURL
            if let i = groups.firstIndex(where: { hit.start < $0.end && hit.end > $0.start }) {
                groups[i].start = min(groups[i].start, hit.start)
                groups[i].end = max(groups[i].end, hit.end)
                if same { groups[i].sameShow.insert(other.key) } else { groups[i].otherShow.insert(other.key) }
                groups[i].hits.append(hit)
            } else {
                groups.append(Group(start: hit.start, end: hit.end, sameShow: same ? [other.key] : [],
                                    otherShow: same ? [] : [other.key], hits: [hit]))
            }
        }

        var target: [AdRange] = []
        var mirrored: [String: [AdRange]] = [:]
        for group in groups {
            let start = Double(group.start) / fps
            let end = Double(group.end) / fps
            let seconds = end - start
            guard seconds >= 10, seconds <= 360 else { continue }
            let nearEdge = start < 120 || end > length - 120
            // Theme music, intros and outros sit in the same place every time, measured from the start or the end.
            // Inserted ads move around from episode to episode.
            let tolerance = Int(20 * fps)
            let sameHits = group.hits.filter { others[$0.otherIndex].meta.feedURL == meta.feedURL }
            let fixedPlace = !sameHits.isEmpty && sameHits.allSatisfy { hit in
                let fromStart = abs(hit.offset) < tolerance
                let fromEnd = abs(hit.offset - (others[hit.otherIndex].hashes.count - hashes.count)) < tolerance
                return fromStart || fromEnd
            }
            let common = sameCompared >= 3 && Double(group.sameShow.count) >= 0.7 * Double(sameCompared)
            let isAd: Bool
            if !group.otherShow.isEmpty {
                // Heard in another show too: network ads and promos.
                isAd = true
            } else if fixedPlace && (common || sameCompared < 3 || nearEdge) {
                // Same spot in this show's episodes: part of the show, not an ad. A pre-roll ad that looks like
                // this is still caught by its transcript cues.
                isAd = false
            } else {
                isAd = seconds >= 15
            }
            guard isAd else { continue }
            target.append(AdRange(start: start, end: end, reason: "Repeated ad"))
            for hit in group.hits {
                let other = others[hit.otherIndex].meta
                let range = AdRange(start: Double(hit.start + hit.offset) / fps, end: Double(hit.end + hit.offset) / fps, reason: "Repeated ad")
                mirrored[other.key, default: []].append(range)
            }
        }
        let mirroredList = mirrored.map { key, ranges in
            (key, ranges, others.first { $0.meta.key == key }?.meta.audioBytes ?? 0)
        }
        return (joined(target), mirroredList)
    }
}
