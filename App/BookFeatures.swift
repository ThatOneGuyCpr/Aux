import Foundation
import SwiftData
import SwiftUI
import UIKit

// MARK: Settings

enum BookSettings {
    static let rateKey = "aux.bookRate"
    static let longerRewindKey = "aux.bookLongerRewind"
    static let chapterScrubKey = "aux.bookChapterScrub"

    static var longerRewind: Bool { UserDefaults.standard.object(forKey: longerRewindKey) as? Bool ?? true }
}

struct BookSettingsView: View {
    @Environment(PlayerEngine.self) private var engine
    @AppStorage(BookSettings.longerRewindKey) private var longerRewind = true
    @AppStorage(BookSettings.chapterScrubKey) private var chapterScrub = true
    @State private var speed: Float = UserDefaults.standard.float(forKey: BookSettings.rateKey)

    var body: some View {
        Form {
            Section {
                Toggle("Own Speed for Books", isOn: Binding(get: { speed > 0 }, set: { change($0 ? engine.globalRate : 0) }))
                if speed > 0 { SpeedStepper(speed: Binding(get: { speed }, set: { change($0) })) }
            } header: {
                Text("Speed")
            } footer: {
                Text("Books keep their own speed. Changing speed while a book plays changes this too. A book can still have its own speed in its settings.")
            }

            Section {
                Toggle("Longer Rewind on Resume", isOn: $longerRewind)
            } footer: {
                Text("After a break, books back up further than podcasts: 15 seconds after a few minutes, 30 after an hour, a minute after a day. Needs Smart Resume in Settings > Playback.")
            }

            Section {
                Toggle("Scrub Within the Chapter", isOn: $chapterScrub)
            } footer: {
                Text("In Now Playing, the scrubber covers just the current chapter, with time left in the chapter. Tap Chapter or Book above the scrubber to switch.")
            }
        }
        .navigationTitle("Audiobooks")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// 0 means books follow the podcast speed.
    private func change(_ value: Float) {
        speed = value
        if value > 0 {
            UserDefaults.standard.set(value, forKey: BookSettings.rateKey)
        } else {
            UserDefaults.standard.removeObject(forKey: BookSettings.rateKey)
        }
        // setRate saves a book speed, so only send it along when books have one.
        if engine.isPlayingBook, !engine.usesShowSpeed, value > 0 { engine.setRate(value) }
    }
}

// MARK: Series

enum SeriesInfo {
    private static let patterns: [NSRegularExpression] = [
        // "Title (The Expanse, Book 2)" or "(Wheel of Time #4)"
        "\\(([^()]+?),?\\s*(?:Book|Volume|Vol\\.?|Part|#)\\s*(\\d+(?:\\.\\d+)?)\\)",
        // "The Expanse, Book 2: Caliban's War" or "Mistborn Book 1"
        "^([^:()]+?),?\\s+(?:Book|Volume|Vol\\.?)\\s+(\\d+(?:\\.\\d+)?)",
        // "Dune #2"
        "^([^:()#]+?)\\s*#\\s*(\\d+(?:\\.\\d+)?)",
        // "Caliban's War: The Expanse, Book 2"
        ":\\s*([^:()]+?),?\\s+(?:Book|Volume|Vol\\.?)\\s+(\\d+(?:\\.\\d+)?)"
    ].compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    /// Reads a series and number out of a title, if it has one.
    static func detect(in text: String) -> (name: String, index: Double)? {
        for pattern in patterns {
            let range = NSRange(text.startIndex..., in: text)
            guard let match = pattern.firstMatch(in: text, range: range), match.numberOfRanges >= 3,
                  let nameRange = Range(match.range(at: 1), in: text), let numberRange = Range(match.range(at: 2), in: text),
                  let number = Double(text[numberRange]) else { continue }
            let name = text[nameRange].trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            guard name.count >= 2, name.count < 80 else { continue }
            return (name, number)
        }
        return nil
    }

    static func books(in series: String, context: ModelContext) -> [Podcast] {
        guard !series.isEmpty else { return [] }
        let descriptor = FetchDescriptor<Podcast>(predicate: #Predicate { $0.isAudiobook && $0.seriesName == series })
        return ((try? context.fetch(descriptor)) ?? []).sorted { ($0.seriesIndex, $0.title) < ($1.seriesIndex, $1.title) }
    }

    /// The next unfinished book after this one in its series.
    static func next(after book: Podcast, context: ModelContext) -> Podcast? {
        books(in: book.seriesName, context: context).first {
            $0.feedURL != book.feedURL && $0.seriesIndex > book.seriesIndex && $0.episodes.first?.isPlayed != true
        }
    }

    static func label(_ book: Podcast, count: Int) -> String? {
        guard !book.seriesName.isEmpty else { return nil }
        let number = book.seriesIndex > 0 ? formatIndex(book.seriesIndex) : nil
        switch (number, count > 1) {
        case let (n?, true): return "Book \(n) of \(count) · \(book.seriesName)"
        case let (n?, false): return "Book \(n) · \(book.seriesName)"
        default: return book.seriesName
        }
    }

    static func formatIndex(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(value)
    }
}

// MARK: Catalog lookup

struct CatalogBook: Identifiable, Hashable, Sendable {
    var id: Int
    var title: String
    var author: String
    var narrator: String?
    var summary: String
    var artworkURL: String?
    var year: String?
    var genre: String?
}

enum BookCatalog {
    /// Apple's audiobook catalog, through the same public search the podcast directory uses.
    static func search(_ term: String) async throws -> [CatalogBook] {
        var components = URLComponents(string: "https://itunes.apple.com/search")!
        components.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "media", value: "audiobook"),
            URLQueryItem(name: "entity", value: "audiobook"),
            URLQueryItem(name: "limit", value: "20"),
            URLQueryItem(name: "country", value: Locale.current.region?.identifier.lowercased() ?? "us")
        ]
        let (data, _) = try await URLSession.shared.data(from: components.url!)
        struct Response: Decodable { var results: [Item] }
        struct Item: Decodable {
            var collectionId: Int?
            var collectionName: String?
            var artistName: String?
            var description: String?
            var artworkUrl100: String?
            var releaseDate: String?
            var primaryGenreName: String?
        }
        let items = try JSONDecoder().decode(Response.self, from: data).results
        return items.compactMap { item in
            guard let id = item.collectionId, let title = item.collectionName else { return nil }
            let raw = item.description ?? ""
            let summary = raw.plainFromHTML(trim: true)
            return CatalogBook(id: id, title: title, author: item.artistName ?? "", narrator: narrator(in: raw),
                               summary: summary,
                               artworkURL: item.artworkUrl100?.replacingOccurrences(of: "100x100bb", with: "1200x1200bb"),
                               year: item.releaseDate.map { String($0.prefix(4)) }, genre: item.primaryGenreName)
        }
    }

    /// Apple's descriptions usually say who reads the book.
    static func narrator(in description: String) -> String? {
        let text = description.plainFromHTML(trim: false)
        guard let regex = try? NSRegularExpression(pattern: "(?:narrated|read|performed) by:?\\s+([A-Z][\\w.'\\- ]{2,60}?)(?=[.,;<\\n]| and the| with |$)",
                                                   options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        let name = text[range].trimmingCharacters(in: .whitespaces)
        return name.split(separator: " ").count <= 5 ? name : nil
    }

    /// Fills a book in from a catalog match. Only blank fields change unless `replace` is on.
    @MainActor
    static func apply(_ match: CatalogBook, to book: Podcast, replace: Bool) async {
        if replace || book.title.isEmpty { book.title = match.title }
        if replace || book.author.isEmpty { book.author = match.author }
        if let narrator = match.narrator, replace || book.narrator.isEmpty { book.narrator = narrator }
        if !match.summary.isEmpty, replace || book.summary.isEmpty { book.summary = match.summary }
        if book.seriesName.isEmpty, let series = SeriesInfo.detect(in: match.title) {
            book.seriesName = series.name
            book.seriesIndex = series.index
        }
        if let episode = book.episodes.first {
            episode.title = book.title
            episode.summary = book.author
        }
        guard let artwork = match.artworkURL, let url = URL(string: artwork) else { return }
        guard let response = try? await URLSession.shared.data(from: url), let image = UIImage(data: response.0),
              let jpeg = image.jpegData(compressionQuality: 0.88) else { return }
        // A new file name each time, so cached copies of the old cover don't linger.
        let id = book.feedURL.replacingOccurrences(of: "aux-book://", with: "")
        let file = ArtworkFiles.directory.appendingPathComponent("book-\(id)-\(Int(Date().timeIntervalSince1970)).jpg")
        guard (try? jpeg.write(to: file, options: .atomic)) != nil else { return }
        if let old = book.artworkURL.flatMap(URL.init(string:)), old.isFileURL {
            try? FileManager.default.removeItem(at: ArtworkFiles.directory.appendingPathComponent(old.lastPathComponent))
        }
        book.artworkURL = file.absoluteString
    }
}

struct BookLookupSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    let book: Podcast

    @State private var query = ""
    @State private var results: [CatalogBook] = []
    @State private var searching = false
    @State private var failed = false
    @State private var applying: Int?
    @State private var replace = true

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("Replace What's There", isOn: $replace)
                } footer: {
                    Text(replace ? "Title, author, narrator, description and cover all come from the match."
                                 : "Only fills in what's missing. The cover is still replaced.")
                }
                if searching && results.isEmpty {
                    ProgressView().frame(maxWidth: .infinity)
                } else if failed {
                    Text("Couldn't reach Apple's catalog.").foregroundStyle(.secondary)
                } else if results.isEmpty, !query.isEmpty {
                    Text("No matches. Try fewer words, or the author's name.").foregroundStyle(.secondary)
                }
                ForEach(results) { match in
                    Button {
                        Task { await choose(match) }
                    } label: {
                        HStack(spacing: 12) {
                            ArtworkView(url: match.artworkURL?.replacingOccurrences(of: "1200x1200bb", with: "200x200bb"), cornerRadius: 6)
                                .frame(width: 54, height: 54)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(match.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                                Text([match.author, match.year].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary)
                                if let narrator = match.narrator {
                                    Text("Narrated by \(narrator)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
                            Spacer(minLength: 0)
                            if applying == match.id { ProgressView() }
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(applying != nil)
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Title or author")
            .onSubmit(of: .search) { Task { await search() } }
            .navigationTitle("Find Book Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .task {
                query = [book.title, book.author].filter { !$0.isEmpty }.joined(separator: " ")
                await search()
            }
        }
    }

    private func search() async {
        let term = query.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty else { return }
        searching = true
        failed = false
        do {
            results = try await BookCatalog.search(term)
        } catch {
            failed = true
            results = []
        }
        searching = false
    }

    private func choose(_ match: CatalogBook) async {
        applying = match.id
        await BookCatalog.apply(match, to: book, replace: replace)
        try? context.save()
        applying = nil
        dismiss()
    }
}

// MARK: Editing details

struct BookDetailsEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    let book: Podcast

    @State private var title = ""
    @State private var author = ""
    @State private var narrator = ""
    @State private var series = ""
    @State private var number = ""
    @State private var summary = ""
    @Query(filter: #Predicate<Podcast> { $0.isAudiobook && $0.seriesName != "" }) private var inSeries: [Podcast]

    private var knownSeries: [String] {
        Array(Set(inSeries.map(\.seriesName))).sorted().filter { $0 != series }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Book") {
                    TextField("Title", text: $title)
                    TextField("Author", text: $author)
                    TextField("Narrator", text: $narrator)
                }
                Section {
                    TextField("Series name", text: $series)
                    TextField("Book number", text: $number).keyboardType(.decimalPad)
                    if !knownSeries.isEmpty {
                        Menu("Pick a Series You Have") {
                            ForEach(knownSeries, id: \.self) { name in Button(name) { series = name } }
                        }
                    }
                    if series.isEmpty, let found = SeriesInfo.detect(in: title) {
                        Button("Use \"\(found.name)\", Book \(SeriesInfo.formatIndex(found.index))") {
                            series = found.name
                            number = SeriesInfo.formatIndex(found.index)
                        }
                    }
                } header: {
                    Text("Series")
                } footer: {
                    Text("Books with the same series name are grouped, and the next one is offered when you finish.")
                }
                Section("Description") {
                    TextField("Description", text: $summary, axis: .vertical).lineLimit(3...10)
                }
            }
            .navigationTitle("Edit Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                title = book.title
                author = book.author
                narrator = book.narrator
                series = book.seriesName
                number = book.seriesIndex > 0 ? SeriesInfo.formatIndex(book.seriesIndex) : ""
                summary = book.summary
            }
        }
    }

    private func save() {
        let clean = { (s: String) in s.trimmingCharacters(in: .whitespacesAndNewlines) }
        book.title = clean(title)
        book.author = clean(author)
        book.narrator = clean(narrator)
        book.seriesName = clean(series)
        book.seriesIndex = Double(clean(number).replacingOccurrences(of: ",", with: ".")) ?? 0
        book.summary = clean(summary)
        if let episode = book.episodes.first {
            episode.title = book.title
            episode.summary = book.author
        }
        try? context.save()
        dismiss()
    }
}

// MARK: Goals

struct BookGoal {
    let date: Date
    let daysLeft: Int
    /// Listening time a day (at the book's speed) to finish on time.
    let perDay: Double
    /// Listening time on this book today.
    let today: Double
    let finished: Bool
    let missed: Bool

    @MainActor
    init?(book: Podcast, engine: PlayerEngine) {
        guard let date = book.goalDate, let episode = book.episodes.first else { return nil }
        self.date = date
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: Date()), to: calendar.startOfDay(for: date)).day ?? 0
        daysLeft = max(days, 0)
        missed = days < 0
        finished = episode.isPlayed
        let speed = Double(book.customSpeed ?? engine.bookRate)
        let length = engine.isCurrent(episode) && engine.duration > 0 ? engine.duration : episode.duration
        let remaining = max(length - engine.position(of: episode), 0) / max(speed, 0.5)
        // Today counts as a day to listen, so the pace includes it.
        perDay = remaining / Double(daysLeft + 1)
        today = ListeningStats.shared.data.days[ListeningStats.dayKey(Date())]?.shows[book.feedURL] ?? 0
    }

    var line: String {
        if finished { return "Finished. Goal was \(date.formatted(.dateTime.month(.abbreviated).day()))" }
        if missed { return "Goal was \(date.formatted(.dateTime.month(.abbreviated).day())) · \(formatLength(max(perDay, 60))) left" }
        let by = "Finish by \(date.formatted(.dateTime.month(.abbreviated).day()))"
        if daysLeft == 0 && perDay > 0 { return "\(by) · \(formatLength(perDay)) to go today" }
        return "\(by) · \(formatLength(max(perDay, 60))) a day"
    }

    var progressToday: Double { perDay > 0 ? min(today / perDay, 1) : 1 }
}

struct GoalSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(PlayerEngine.self) private var engine
    let book: Podcast
    @State private var date = Calendar.current.date(byAdding: .day, value: 14, to: Date()) ?? Date()

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("Finish by", selection: $date, in: Date()..., displayedComponents: .date)
                    .datePickerStyle(.graphical)
                Section {
                    let preview = pace(for: date)
                    LabeledContent("Each day", value: formatLength(max(preview, 60)))
                } footer: {
                    Text("Worked out from what's left at your book speed, counting today.")
                }
                if book.goalDate != nil {
                    Button("Remove Goal", role: .destructive) {
                        book.goalDate = nil
                        try? context.save()
                        dismiss()
                    }
                }
            }
            .navigationTitle("Listening Goal")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Set") {
                        book.goalDate = Calendar.current.startOfDay(for: date)
                        try? context.save()
                        dismiss()
                    }
                }
            }
            .onAppear { if let goal = book.goalDate { date = goal } }
        }
        .presentationDetents([.large])
    }

    private func pace(for date: Date) -> Double {
        guard let episode = book.episodes.first else { return 0 }
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: Date()), to: calendar.startOfDay(for: date)).day ?? 0
        let speed = Double(book.customSpeed ?? engine.bookRate)
        let length = engine.isCurrent(episode) && engine.duration > 0 ? engine.duration : episode.duration
        return max(length - engine.position(of: episode), 0) / max(speed, 0.5) / Double(max(days, 0) + 1)
    }
}

// MARK: Notes export

enum BookNotes {
    /// A book's bookmarks and notes as plain text, in order, with chapter names.
    static func text(for book: Podcast, chapters: [Chapter], context: ModelContext) -> String {
        guard let episode = book.episodes.first else { return "" }
        let key = episode.key
        let descriptor = FetchDescriptor<Bookmark>(predicate: #Predicate { $0.episodeKey == key }, sortBy: [SortDescriptor(\.time)])
        let marks = (try? context.fetch(descriptor)) ?? []
        var lines = [book.displayTitle]
        if !book.author.isEmpty { lines.append("by \(book.author)") }
        if !book.narrator.isEmpty { lines.append("Narrated by \(book.narrator)") }
        lines.append("")
        for mark in marks {
            let chapter = chapters.last { $0.start <= mark.time + 0.5 }
            var heading = formatClock(mark.time)
            if let chapter { heading = "\(chapter.title) · \(heading)" }
            lines.append(heading)
            if !mark.quote.isEmpty { lines.append("\u{201C}\(mark.quote)\u{201D}") }
            if !mark.note.isEmpty { lines.append(mark.note) }
            if mark.quote.isEmpty && mark.note.isEmpty { lines.append("(bookmark)") }
            lines.append("")
        }
        lines.append("Exported from Aux, \(Date().formatted(date: .abbreviated, time: .omitted))")
        return lines.joined(separator: "\n")
    }

    static func count(for book: Podcast, context: ModelContext) -> Int {
        guard let key = book.episodes.first?.key else { return 0 }
        return (try? context.fetchCount(FetchDescriptor<Bookmark>(predicate: #Predicate { $0.episodeKey == key }))) ?? 0
    }
}

// MARK: Shared pieces

/// "Chapter 7 of 32 · 12 min left in chapter" for the book playing now.
struct ChapterProgressLine: View {
    @Environment(PlayerEngine.self) private var engine

    var body: some View {
        if let chapter = engine.currentChapter, let index = engine.chapters.firstIndex(of: chapter) {
            let end = index + 1 < engine.chapters.count ? engine.chapters[index + 1].start : engine.duration
            Text("Chapter \(index + 1) of \(engine.chapters.count) · \(formatLength(max(end - engine.currentTime, 0) / Double(max(engine.rate, 0.5)))) left in chapter")
        }
    }
}

/// Offered after a series book ends.
struct SeriesOfferCard: View {
    @Environment(PlayerEngine.self) private var engine
    let next: Podcast

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(url: next.displayArtwork, cornerRadius: 8).frame(width: 52, height: 52)
            VStack(alignment: .leading, spacing: 2) {
                Text("NEXT IN \(next.seriesName.uppercased())").font(.caption2.weight(.heavy)).foregroundStyle(Color.auxRed).lineLimit(1)
                Text(next.displayTitle).font(.subheadline.weight(.semibold)).lineLimit(2)
            }
            Spacer(minLength: 4)
            Button {
                if let episode = next.episodes.first { engine.play(episode) }
            } label: {
                Image(systemName: "play.fill").font(.subheadline.weight(.bold)).foregroundStyle(.white)
                    .frame(width: 36, height: 36).background(Circle().fill(Color.auxRed))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Play \(next.displayTitle)")
            Button {
                engine.dismissSeriesOffer()
            } label: {
                Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss")
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.auxSurface))
    }
}
