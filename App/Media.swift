import AVFoundation
import CryptoKit
import ImageIO
import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit

// MARK: Artwork

/// Two sizes of every picture: small for lists and grids, large for big artwork.
enum ArtworkSize: Int, Sendable {
    case small = 360
    case large = 1000

    static func fitting(points: CGFloat) -> ArtworkSize {
        // At 3x, anything over about 130 points wide needs the large copy.
        points * 3 > 400 ? .large : .small
    }
}

@MainActor
final class ImageCache {
    static let shared = ImageCache()

    private let images: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        // About 150 MB of decoded artwork. Without a limit, a big library scrolled once could use
        // enough memory for iOS to end playback in the background.
        cache.totalCostLimit = 150_000_000
        cache.countLimit = 500
        return cache
    }()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private var tints: [String: Color] = [:]

    private func cacheKey(_ url: String, _ size: ArtworkSize) -> NSString { "\(size.rawValue)|\(url)" as NSString }

    /// The best copy already in memory: the asked-for size, or the large one if that's all there is.
    func cached(_ url: String, size: ArtworkSize = .small) -> UIImage? {
        images.object(forKey: cacheKey(url, size)) ?? (size == .small ? images.object(forKey: cacheKey(url, .large)) : nil)
    }

    func image(_ url: String, size: ArtworkSize = .large) async -> UIImage? {
        if let hit = images.object(forKey: cacheKey(url, size)) { return hit }
        let flightKey = "\(size.rawValue)|\(url)"
        if let task = inFlight[flightKey] { return await task.value }
        let task = Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let source = URL(string: url) else { return nil }
            let data: Data?
            if source.isFileURL {
                data = try? Data(contentsOf: source)
            } else {
                data = try? await URLSession.shared.data(from: source).0
            }
            guard let data else { return nil }
            return Self.downsample(data, maxPixels: size.rawValue)
        }
        inFlight[flightKey] = task
        let image = await task.value
        inFlight[flightKey] = nil
        if let image {
            let cost = Int(image.size.width * image.scale * image.size.height * image.scale * 4)
            images.setObject(image, forKey: cacheKey(url, size), cost: cost)
        }
        return image
    }

    /// Decodes straight to the needed size. Podcast art is often 3000 px square (36 MB decoded);
    /// this never holds the full-size picture in memory.
    nonisolated private static func downsample(_ data: Data, maxPixels: Int) -> UIImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions) else { return UIImage(data: data) }
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return UIImage(data: data) }
        return UIImage(cgImage: image)
    }

    /// A dark color pulled from the artwork, for backgrounds behind it.
    func tint(_ url: String?) async -> Color? {
        guard let url else { return nil }
        if let hit = tints[url] { return hit }
        guard let image = await image(url, size: .small) else { return nil }
        let color = await Task.detached { Self.backgroundTint(for: image) }.value
        if let color { tints[url] = color }
        return color
    }

    func cachedTint(_ url: String?) -> Color? {
        url.flatMap { tints[$0] }
    }

    /// A bright version of the artwork's color, for the Match Artwork accent.
    /// Nil for gray artwork, where any accent pulled from it would look muddy.
    func accent(_ url: String?) async -> Color? {
        guard let url, let image = await image(url, size: .small) else { return nil }
        return await Task.detached { () -> Color? in
            guard let average = Self.averageColor(of: image, in: nil) else { return nil }
            var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            average.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
            guard s > 0.12 else { return nil }
            return Color(uiColor: UIColor(hue: h, saturation: min(max(s * 1.3, 0.5), 0.9), brightness: 0.95, alpha: 1))
        }.value
    }

    /// Four dark colors from the artwork's corners, for the animated Now Playing background.
    func palette(_ url: String?) async -> [Color] {
        guard let url, let image = await image(url, size: .small) else { return [] }
        return await Task.detached { () -> [Color] in
            let w = image.size.width * image.scale, h = image.size.height * image.scale
            let rects = [CGRect(x: 0, y: h / 2, width: w / 2, height: h / 2), CGRect(x: w / 2, y: h / 2, width: w / 2, height: h / 2),
                         CGRect(x: 0, y: 0, width: w / 2, height: h / 2), CGRect(x: w / 2, y: 0, width: w / 2, height: h / 2)]
            return rects.compactMap { rect in Self.averageColor(of: image, in: rect).map { Self.darkened($0) } }
        }.value
    }

    nonisolated private static func backgroundTint(for image: UIImage) -> Color? {
        averageColor(of: image, in: nil).map(darkened)
    }

    nonisolated private static func darkened(_ color: UIColor) -> Color {
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        return Color(uiColor: UIColor(hue: hue,
                                      saturation: min(saturation * 1.15, 0.85),
                                      brightness: min(max(brightness * 0.6, 0.18), 0.4),
                                      alpha: 1))
    }

    /// Average color of the whole image, or of one part of it (Core Image coordinates).
    nonisolated private static func averageColor(of image: UIImage, in rect: CGRect?) -> UIColor? {
        guard let input = CIImage(image: image) else { return nil }
        let filter = CIFilter.areaAverage()
        filter.inputImage = input
        filter.extent = rect ?? input.extent
        guard let output = filter.outputImage else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        context.render(output, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBA8, colorSpace: nil)
        return UIColor(red: CGFloat(pixel[0]) / 255, green: CGFloat(pixel[1]) / 255,
                       blue: CGFloat(pixel[2]) / 255, alpha: 1)
    }
}

struct ArtworkView: View {
    let url: String?
    var cornerRadius: CGFloat = 10

    @State private var image: UIImage?
    /// Small until the view turns out to be big, so list thumbnails never decode large copies.
    @State private var size: ArtworkSize = .small

    init(url: String?, cornerRadius: CGFloat = 10) {
        self.url = url
        self.cornerRadius = cornerRadius
        _image = State(initialValue: url.flatMap { ImageCache.shared.cached($0, size: .small) })
    }

    var body: some View {
        Color.primary.opacity(0.08)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "waveform").font(.title2).foregroundStyle(.tertiary)
                }
            }
            .clipShape(.rect(cornerRadius: cornerRadius))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
            .onGeometryChange(for: ArtworkSize.self) { ArtworkSize.fitting(points: $0.size.width) } action: { size = $0 }
            .task(id: "\(size.rawValue)|\(url ?? "")") {
                guard let url else { image = nil; return }
                if let hit = ImageCache.shared.cached(url, size: size), size == .small || hit.size.width * hit.scale > 500 {
                    image = hit
                    return
                }
                if let loaded = await ImageCache.shared.image(url, size: size) { image = loaded }
            }
            .accessibilityHidden(true)
    }
}

// MARK: Chapters

struct Chapter: Identifiable, Hashable, Sendable {
    let id: Int
    let start: Double
    let title: String
    /// Made from the transcript rather than supplied by the show.
    var generated = false
    /// The chapter's own picture, when the show made one.
    var image: String?
}

enum ChapterLoader {
    private struct JSONChapters: Decodable {
        struct Item: Decodable {
            let startTime: Double
            let title: String?
            let toc: Bool?
            let img: String?
        }
        let chapters: [Item]
    }

    /// Pictures inside the audio file go to a cache folder iOS can empty whenever it needs the room.
    private static func save(_ data: Data) -> String? {
        let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("ChapterArt", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined()
        let file = folder.appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: file.path), (try? data.write(to: file, options: .atomic)) == nil { return nil }
        return file.absoluteString
    }

    /// Podcasting 2.0 chapters JSON first, then chapters embedded in the audio file.
    static func load(jsonURL: String?, asset: AVAsset?) async -> [Chapter] {
        if let jsonURL, let url = URL(string: jsonURL),
           let response = try? await URLSession.shared.data(from: url),
           let decoded = try? JSONDecoder().decode(JSONChapters.self, from: response.0) {
            let items = decoded.chapters.filter { $0.toc != false }.sorted { $0.startTime < $1.startTime }
            if !items.isEmpty {
                return items.enumerated().map { Chapter(id: $0.offset, start: $0.element.startTime,
                                                        title: $0.element.title ?? "Chapter \($0.offset + 1)",
                                                        image: $0.element.img.flatMap { $0.isEmpty ? nil : $0 }) }
            }
        }
        guard let asset,
              let groups = try? await asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: Locale.preferredLanguages),
              !groups.isEmpty else { return [] }
        var chapters: [Chapter] = []
        for (index, group) in groups.enumerated() {
            let titleItem = AVMetadataItem.metadataItems(from: group.items, filteredByIdentifier: .commonIdentifierTitle).first
            let title = (try? await titleItem?.load(.stringValue)) ?? nil
            var image: String?
            if let art = AVMetadataItem.metadataItems(from: group.items, filteredByIdentifier: .commonIdentifierArtwork).first,
               let data = (try? await art.load(.dataValue)) ?? nil {
                image = save(data)
            }
            chapters.append(Chapter(id: index, start: group.timeRange.start.seconds, title: title ?? "Chapter \(index + 1)", image: image))
        }
        return chapters
    }
}

// MARK: Transcripts

struct TranscriptCue: Identifiable, Sendable {
    let id: Int
    let start: Double?
    let speaker: String?
    let text: String
}

enum TranscriptLoader {
    private struct JSONTranscript: Decodable {
        struct Segment: Decodable {
            let startTime: Double?
            let speaker: String?
            let body: String
        }
        let segments: [Segment]
    }

    static func load(url: String, type: String?) async throws -> [TranscriptCue] {
        guard let source = URL(string: url) else { throw FeedError.badURL }
        let (data, response) = try await URLSession.shared.data(from: source)
        // A "not found" page is not a transcript.
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { throw FeedError.http(http.statusCode) }
        let kind = (type ?? "").lowercased()

        if kind.contains("json"), let decoded = try? JSONDecoder().decode(JSONTranscript.self, from: data) {
            return merge(decoded.segments.map { ($0.startTime, $0.speaker, $0.body) })
        }
        let text = String(decoding: data, as: UTF8.self)
        if kind.contains("vtt") || kind.contains("srt") || kind.contains("subrip") || text.contains("-->") {
            return merge(parseTimed(text))
        }
        let paragraphs = text.strippingHTML.components(separatedBy: "\n\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        return paragraphs.filter { !$0.isEmpty }.enumerated().map { TranscriptCue(id: $0.offset, start: nil, speaker: nil, text: $0.element) }
    }

    /// WebVTT and SRT: blocks separated by blank lines, each with a "start --> end" line.
    private static func parseTimed(_ text: String) -> [(Double?, String?, String)] {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        var cues: [(Double?, String?, String)] = []
        for block in normalized.components(separatedBy: "\n\n") {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            guard let timing = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let start = parseTimestamp(String(lines[timing].components(separatedBy: "-->")[0]))
            var body = lines[(timing + 1)...].joined(separator: " ")
            var speaker: String?
            if let range = body.range(of: "<v\\s+([^>]+)>", options: .regularExpression) {
                speaker = String(body[range]).replacingOccurrences(of: "<v", with: "")
                    .replacingOccurrences(of: ">", with: "").trimmingCharacters(in: .whitespaces)
            }
            body = body.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            if let colon = body.firstIndex(of: ":"), speaker == nil, body.distance(from: body.startIndex, to: colon) < 30,
               body[..<colon].allSatisfy({ $0.isLetter || $0 == " " || $0 == "." }) {
                speaker = String(body[..<colon])
                body = String(body[body.index(after: colon)...])
            }
            body = body.trimmingCharacters(in: .whitespaces)
            if !body.isEmpty { cues.append((start, speaker, body)) }
        }
        return cues
    }

    private static func parseTimestamp(_ raw: String) -> Double? {
        let cleaned = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let parts = cleaned.split(separator: ":").compactMap { Double($0) }
        guard !parts.isEmpty else { return nil }
        return parts.reduce(0) { $0 * 60 + $1 }
    }

    /// Joins short captions into sentences, breaking on speaker changes. Phrases like "brought to you by" often
    /// straddle two captions, so nothing should read them one caption at a time.
    private static func merge(_ cues: [(Double?, String?, String)]) -> [TranscriptCue] {
        var result: [TranscriptCue] = []
        var start: Double?
        var speaker: String?
        var buffer = ""
        func flush() {
            guard !buffer.isEmpty else { return }
            result.append(TranscriptCue(id: result.count, start: start, speaker: speaker, text: buffer))
            buffer = ""
        }
        for (cueStart, cueSpeaker, text) in cues {
            if let cueSpeaker, cueSpeaker != speaker {
                flush()
                speaker = cueSpeaker
            }
            if buffer.isEmpty { start = cueStart }
            buffer += buffer.isEmpty ? text : " " + text
            if let last = buffer.last, ".?!".contains(last), buffer.count > 24 { flush() } else if buffer.count > 220 { flush() }
        }
        flush()
        return result
    }
}

// MARK: Formatting

func formatClock(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds > 0 else { return "0:00" }
    let total = Int(seconds.rounded(.down))
    let h = total / 3600, m = (total % 3600) / 60, s = total % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
}

/// "2 hr 41 min", "24 min"
func formatLength(_ seconds: Double) -> String {
    let minutes = max(Int((seconds / 60).rounded()), 1)
    let h = minutes / 60, m = minutes % 60
    if h == 0 { return "\(m) min" }
    return m == 0 ? "\(h) hr" : "\(h) hr \(m) min"
}

func formatSpeed(_ rate: Float) -> String {
    rate == rate.rounded() ? String(format: "%.0f×", rate) : String(format: "%.1f×", rate)
}

/// "TODAY", "YESTERDAY", "NOV 14", "NOV 14, 2024"
func episodeDateLabel(_ date: Date) -> String {
    let calendar = Calendar.current
    if date == .distantPast { return "" }
    if calendar.isDateInToday(date) { return "Today" }
    if calendar.isDateInYesterday(date) { return "Yesterday" }
    if calendar.isDate(date, equalTo: .now, toGranularity: .year) {
        return date.formatted(.dateTime.month(.abbreviated).day())
    }
    return date.formatted(.dateTime.month(.abbreviated).day().year())
}
