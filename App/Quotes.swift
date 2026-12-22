import SwiftData
import SwiftUI
import UIKit

// MARK: Sentences

/// One sentence (or so) of a transcript, with when it's said.
struct SpokenLine: Identifiable, Hashable, Sendable {
    let id: Int
    /// nil when the transcript has no times.
    let start: Double?
    let end: Double?
    let speaker: String?
    let text: String
}

enum SpokenLines {
    private static let enders: Set<Character> = [".", "?", "!", "…"]
    private static let shortForms: Set<String> = ["mr.", "mrs.", "ms.", "dr.", "st.", "vs.", "jr.", "sr.", "u.s.", "sen.", "rep.", "gov.", "gen."]

    /// Cuts segments into sentences and joins ones that were split across captions. Times inside a segment are
    /// estimated from how far through its words a sentence starts.
    static func make(from segments: [TranscriptSegment]) -> [SpokenLine] {
        var lines: [SpokenLine] = []
        var words = ""
        var start: Double?
        var end: Double?
        var speaker: String?

        func flush() {
            let text = words.trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { lines.append(SpokenLine(id: lines.count, start: start, end: end, speaker: speaker, text: text)) }
            words = ""
            start = nil
        }

        for segment in segments {
            if let next = segment.speaker, next != speaker {
                flush()
                speaker = next
            }
            let timed = segment.start >= 0
            let length = max(segment.end - segment.start, 0)
            let total = max(segment.text.count, 1)
            var used = 0
            for piece in sentences(in: segment.text) {
                if words.isEmpty { start = timed ? segment.start + length * Double(used) / Double(total) : nil }
                used += piece.count
                end = timed ? segment.start + length * Double(min(used, total)) / Double(total) : nil
                words += (words.isEmpty ? "" : " ") + piece.trimmingCharacters(in: .whitespaces)
                if endsSentence(words) || words.count > 260 { flush() }
            }
        }
        flush()
        return lines
    }

    private static func endsSentence(_ text: String) -> Bool {
        guard let last = text.last(where: { $0 != "\"" && $0 != "\u{201D}" && $0 != "'" && $0 != ")" }), enders.contains(last) else { return false }
        guard last == ".", let word = text.split(separator: " ").last?.lowercased() else { return true }
        // "Dr." and single initials don't finish a sentence.
        return !shortForms.contains(word) && !(word.count == 2 && word.first?.isLetter == true)
    }

    private static func sentences(in text: String) -> [String] {
        var result: [String] = []
        var current = ""
        for word in text.split(separator: " ", omittingEmptySubsequences: true) {
            current += (current.isEmpty ? "" : " ") + word
            if endsSentence(current) {
                result.append(current)
                current = ""
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    /// The line being said at a time.
    static func index(at time: Double, in lines: [SpokenLine]) -> Int? {
        var low = 0, high = lines.count
        while low < high {
            let middle = (low + high) / 2
            if (lines[middle].start ?? .infinity) <= time { low = middle + 1 } else { high = middle }
        }
        return low > 0 ? low - 1 : nil
    }

    /// What someone reaching for the bookmark button probably meant: the line just said, and the one before if it was short.
    static func likelyQuote(at time: Double, in lines: [SpokenLine]) -> ClosedRange<Int>? {
        // Hearing it, deciding and tapping takes a couple of seconds.
        guard let now = index(at: max(time - 2, 0), in: lines) else { return nil }
        var first = now
        while first > 0, lines[first...now].reduce(0, { $0 + $1.text.count }) < 90, now - first < 2,
              (lines[now].start ?? 0) - (lines[first - 1].start ?? 0) < 20 { first -= 1 }
        return first...now
    }
}

enum QuoteText {
    /// The words alone. When more than one person speaks, each part says who.
    static func words(_ lines: some Collection<SpokenLine>) -> String {
        let speakers = Set(lines.compactMap(\.speaker))
        guard speakers.count > 1 else { return lines.map(\.text).joined(separator: " ") }
        var parts: [String] = []
        var last: String?
        for line in lines {
            if line.speaker != last || parts.isEmpty {
                parts.append((line.speaker.map { "\($0): " } ?? "") + line.text)
                last = line.speaker
            } else {
                parts[parts.count - 1] += " " + line.text
            }
        }
        return parts.joined(separator: "\n")
    }

    /// Where it's from: Dana, on Second Shift, "The Vending Machine Incident" (12:34, Dec 14, 2026)
    static func source(speaker: String?, show: String, episode: String, time: Double?, date: Date?) -> String {
        var place: [String] = []
        if let time { place.append(formatClock(time)) }
        if let date, date > .distantPast { place.append(date.formatted(.dateTime.month(.abbreviated).day().year())) }
        let who = speaker.map { "\($0), on " } ?? ""
        return "\(who)\(show), \u{201C}\(episode)\u{201D}" + (place.isEmpty ? "" : " (\(place.joined(separator: ", ")))")
    }

    static func full(_ lines: some Collection<SpokenLine>, episode: Episode) -> String {
        let speakers = Set(lines.compactMap(\.speaker))
        let text = words(lines)
        let quoted = speakers.count > 1 ? text : "\u{201C}\(text)\u{201D}"
        return quoted + "\n" + source(speaker: speakers.count == 1 ? speakers.first : nil, show: episode.showTitle,
                                      episode: episode.title, time: lines.first?.start, date: episode.pubDate)
    }
}

// MARK: Bookmarks

enum BookmarkQuotes {
    /// Fills in the words for bookmarks made before the episode had a transcript.
    @MainActor
    static func fill(from transcript: StoredTranscript, duration: Double, context: ModelContext) {
        guard transcript.source == "device" || TranscriptAnalysis.linesUp(transcript.segments, duration: duration) else { return }
        let key = transcript.key
        let marks = ((try? context.fetch(FetchDescriptor<Bookmark>(predicate: #Predicate { $0.episodeKey == key }))) ?? [])
            .filter { $0.quote.isEmpty && $0.wantsQuote }
        guard !marks.isEmpty else { return }
        let lines = SpokenLines.make(from: transcript.segments)
        for mark in marks {
            if let range = SpokenLines.likelyQuote(at: mark.time, in: lines) { mark.quote = QuoteText.words(lines[range]) }
        }
        try? context.save()
    }
}

struct BookmarkCopyButton: View {
    @Environment(\.modelContext) private var context
    let bookmark: Bookmark

    var body: some View {
        Button("Copy Quote", systemImage: "doc.on.doc") {
            let key = bookmark.episodeKey
            let date = (try? context.fetch(FetchDescriptor<Episode>(predicate: #Predicate { $0.key == key })))?.first?.pubDate
            UIPasteboard.general.string = "\u{201C}\(bookmark.quote)\u{201D}\n" + QuoteText.source(
                speaker: nil, show: bookmark.showTitle, episode: bookmark.episodeTitle, time: bookmark.time, date: date)
        }
    }
}

/// A moment caught when Bookmark was tapped.
struct BookmarkDraft: Identifiable {
    let id = UUID()
    let episode: Episode
    let time: Double
    let lines: [SpokenLine]
}

/// Saves a moment with the words being said, or edits one you saved.
struct BookmarkEditor: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    private let bookmark: Bookmark?
    private let episodeTitle: String
    private let lines: [SpokenLine]
    @State private var time: Double
    @State private var note: String
    @State private var quote: String
    @State private var range: ClosedRange<Int>?
    @FocusState private var noteFocused: Bool

    /// A new bookmark in the episode that's playing.
    init(episode: Episode, time: Double, lines: [SpokenLine]) {
        bookmark = nil
        episodeTitle = episode.title
        self.lines = lines
        let guess = SpokenLines.likelyQuote(at: time, in: lines)
        _time = State(initialValue: guess.flatMap { lines[$0.lowerBound].start } ?? time)
        _note = State(initialValue: "")
        _range = State(initialValue: guess)
        _quote = State(initialValue: guess.map { QuoteText.words(lines[$0]) } ?? "")
    }

    init(bookmark: Bookmark) {
        self.bookmark = bookmark
        episodeTitle = bookmark.episodeTitle
        lines = []
        _time = State(initialValue: bookmark.time)
        _note = State(initialValue: bookmark.note)
        _quote = State(initialValue: bookmark.quote)
        _range = State(initialValue: nil)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent(episodeTitle) { Text(formatClock(time)).monospacedDigit() }.lineLimit(1)
                }
                Section {
                    if quote.isEmpty && lines.isEmpty && bookmark == nil {
                        Text("No transcript yet. If this episode gets one, Aux fills in the words.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        TextField("What was said", text: $quote, axis: .vertical).lineLimit(2...10)
                    }
                    if let range {
                        HStack {
                            Button("Add Line Before", systemImage: "arrow.up") { extend(range.lowerBound - 1...range.upperBound) }
                                .disabled(range.lowerBound == 0)
                            Spacer()
                            Button("Add Line After", systemImage: "arrow.down") { extend(range.lowerBound...range.upperBound + 1) }
                                .disabled(range.upperBound >= lines.count - 1)
                        }
                        .font(.subheadline)
                        .buttonStyle(.borderless)
                        .tint(Color.auxRed)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    }
                } header: {
                    Text("Quote")
                } footer: {
                    if !quote.isEmpty { Text("Taken from the transcript, which can have mistakes. Listen again before you quote it.") }
                }
                Section("Note") {
                    TextField("Optional", text: $note, axis: .vertical).lineLimit(1...6).focused($noteFocused)
                }
            }
            .navigationTitle(bookmark == nil ? "New Bookmark" : "Bookmark")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save() } }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func extend(_ new: ClosedRange<Int>) {
        range = new
        quote = QuoteText.words(lines[new])
        if let start = lines[new.lowerBound].start { time = start }
    }

    private func save() {
        let words = quote.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if let bookmark {
            if words.isEmpty, !bookmark.quote.isEmpty { bookmark.wantsQuote = false }
            bookmark.quote = words
            bookmark.note = text
            try? context.save()
        } else {
            let mark = engine.addBookmark(note: text, quote: words, at: time)
            // Emptied on purpose, so a later transcript shouldn't fill it back in.
            if words.isEmpty, !lines.isEmpty { mark?.wantsQuote = false }
        }
        dismiss()
    }
}
