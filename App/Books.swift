import AVFoundation
import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: Audio helpers

struct StitchedBook {
    let asset: AVComposition
    let chapters: [Chapter]
    let duration: Double
}

enum BookAssets {
    /// Every format AVFoundation can play, plus a few it can't, so those get a clear message.
    static let audioExtensions: Set<String> = ["mp3", "m4a", "m4b", "aac", "wav", "aif", "aiff", "aifc", "caf",
                                               "flac", "mp4", "alac", "opus", "ogg", "oga", "aax", "aa", "wma"]

    struct Metadata {
        var title: String?
        var album: String?
        var author: String?
        var artwork: Data?
    }

    static func metadata(of url: URL) async -> Metadata {
        let asset = AVURLAsset(url: url)
        let items = (try? await asset.load(.commonMetadata)) ?? []
        func text(_ id: AVMetadataIdentifier) async -> String? {
            guard let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: id).first else { return nil }
            let loaded: String? = (try? await item.load(.stringValue)) ?? nil
            guard let value = loaded?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
            return value
        }
        var result = Metadata()
        result.title = await text(.commonIdentifierTitle)
        result.album = await text(.commonIdentifierAlbumName)
        var author = await text(.commonIdentifierArtist)
        if author == nil { author = await text(.commonIdentifierAuthor) }
        if author == nil { author = await text(.commonIdentifierCreator) }
        result.author = author
        if let art = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: .commonIdentifierArtwork).first {
            result.artwork = try? await art.load(.dataValue)
        }
        return result
    }

    static func duration(of url: URL) async -> Double {
        guard let time = try? await AVURLAsset(url: url).load(.duration), time.isNumeric else { return 0 }
        return time.seconds
    }

    /// Joins a book's files into one track, with a chapter at the start of each file.
    static func stitch(_ files: [URL]) async -> StitchedBook? {
        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            return nil
        }
        var cursor = CMTime.zero
        var chapters: [Chapter] = []
        for (index, url) in files.enumerated() {
            let asset = AVURLAsset(url: url)
            guard let source = try? await asset.loadTracks(withMediaType: .audio).first,
                  let length = try? await asset.load(.duration), length.isNumeric else { continue }
            do {
                try track.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: source, at: cursor)
            } catch {
                continue
            }
            let title = await metadata(of: url).title ?? cleanName(url)
            chapters.append(Chapter(id: index, start: cursor.seconds, title: title))
            cursor = CMTimeAdd(cursor, length)
        }
        guard !chapters.isEmpty else { return nil }
        return StitchedBook(asset: composition, chapters: chapters, duration: cursor.seconds)
    }

    /// Chapters for a book page: file boundaries for multi-file books, embedded chapters otherwise.
    static func chapters(for episode: Episode) async -> [Chapter] {
        let files = episode.bookFileURLs
        if files.count > 1 { return await stitch(files)?.chapters ?? [] }
        guard let file = files.first else { return [] }
        return await ChapterLoader.load(jsonURL: nil, asset: AVURLAsset(url: file))
    }

    static func cleanName(_ url: URL) -> String {
        var name = url.deletingPathExtension().lastPathComponent
        // Drop the "001 " prefix Aux adds to keep files in order.
        if let range = name.range(of: "^\\d{3} ", options: .regularExpression) { name.removeSubrange(range) }
        return name
    }
}

// MARK: Importing

enum BookError: LocalizedError {
    case noAudio
    case protected(String)
    case unsupported(String)

    var errorDescription: String? {
        switch self {
        case .noAudio:
            "No audio files were found there."
        case .protected(let name):
            "\(name) is copy-protected (from Audible, Apple Books or a library app), so it can only play in that app."
        case .unsupported(let name):
            "\(name) is in a format iPhone can't play. MP3, M4B, M4A, AAC, FLAC, WAV and AIFF all work."
        }
    }
}

@MainActor
enum BookImporter {
    /// One file is one book. A folder is one book. Several files picked together are one book,
    /// unless they're all .m4b, which usually hold a whole book each.
    static func importBooks(_ urls: [URL], context: ModelContext) async throws -> [Podcast] {
        let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
        defer { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }

        var groups: [(files: [URL], folderName: String?)] = []
        var loose: [URL] = []
        for url in urls {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                let files = audioFiles(in: url)
                if !files.isEmpty { groups.append((files: files, folderName: url.lastPathComponent)) }
            } else {
                loose.append(url)
            }
        }
        if !loose.isEmpty {
            let sorted = loose.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            if sorted.count > 1, sorted.allSatisfy({ $0.pathExtension.lowercased() == "m4b" }) {
                for file in sorted { groups.append((files: [file], folderName: nil)) }
            } else {
                groups.append((files: sorted, folderName: nil))
            }
        }
        guard !groups.isEmpty else { throw BookError.noAudio }

        var books: [Podcast] = []
        for group in groups {
            books.append(try await importBook(group.files, folderName: group.folderName, context: context))
        }
        try? context.save()
        return books
    }

    private static func audioFiles(in folder: URL) -> [URL] {
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                                          options: [.skipsHiddenFiles]) else { return [] }
        var files: [URL] = []
        for case let url as URL in walker where BookAssets.audioExtensions.contains(url.pathExtension.lowercased()) {
            files.append(url)
        }
        return files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    private static func importBook(_ files: [URL], folderName: String?, context: ModelContext) async throws -> Podcast {
        guard let first = files.first else { throw BookError.noAudio }
        let ext = first.pathExtension.lowercased()
        if ext == "aax" || ext == "aa" { throw BookError.protected(first.lastPathComponent) }

        let probe = AVURLAsset(url: first)
        if (try? await probe.load(.hasProtectedContent)) == true { throw BookError.protected(first.lastPathComponent) }
        guard (try? await probe.load(.isPlayable)) == true else { throw BookError.unsupported(first.lastPathComponent) }

        // Copy into Aux, so the book keeps working after the original moves.
        let id = UUID().uuidString
        let folder = BookFiles.directory.appendingPathComponent(id, isDirectory: true)
        let names: [String] = try await Task.detached {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var names: [String] = []
            for (index, file) in files.enumerated() {
                let name = String(format: "%03d ", index + 1) + file.lastPathComponent
                try FileManager.default.copyItem(at: file, to: folder.appendingPathComponent(name))
                names.append(name)
            }
            return names
        }.value
        let copied = names.map { folder.appendingPathComponent($0) }

        let meta = await BookAssets.metadata(of: copied[0])
        var total = 0.0
        for file in copied { total += await BookAssets.duration(of: file) }

        let title: String
        if copied.count == 1 {
            title = meta.title ?? meta.album ?? BookAssets.cleanName(copied[0])
        } else {
            title = meta.album ?? folderName ?? meta.title ?? "Audiobook"
        }

        let book = Podcast(feedURL: "aux-book://\(id)")
        context.insert(book)
        book.isAudiobook = true
        book.title = title
        book.author = meta.author ?? ""
        book.category = "Audiobook"
        book.subscribedAt = .now
        book.episodeCount = 1
        if let art = meta.artwork, let image = UIImage(data: art), let jpeg = image.jpegData(compressionQuality: 0.88) {
            // The embedded cover counts as the book's own artwork, so Reset Look keeps it.
            let cover = ArtworkFiles.directory.appendingPathComponent("book-\(id).jpg")
            if (try? jpeg.write(to: cover, options: .atomic)) != nil {
                book.artworkURL = cover.absoluteString
            }
        }

        let episode = Episode(key: book.feedURL + "#book")
        context.insert(episode)
        episode.feedURL = book.feedURL
        episode.guid = "book"
        episode.title = title
        episode.summary = book.author
        episode.pubDate = .now
        episode.duration = total
        episode.bookFiles = names.map { "\(id)/\($0)" }.joined(separator: "\n")
        episode.podcast = book
        return book
    }

    static func delete(_ book: Podcast, context: ModelContext, engine: PlayerEngine) {
        for episode in book.episodes { engine.unloadIfCurrent(episode) }
        let id = book.feedURL.replacingOccurrences(of: "aux-book://", with: "")
        if !id.isEmpty { try? FileManager.default.removeItem(at: BookFiles.directory.appendingPathComponent(id)) }
        if let art = book.customArtworkFile {
            try? FileManager.default.removeItem(at: ArtworkFiles.directory.appendingPathComponent(art))
        }
        if !id.isEmpty {
            try? FileManager.default.removeItem(at: ArtworkFiles.directory.appendingPathComponent("book-\(id).jpg"))
        }
        context.delete(book)
        try? context.save()
    }
}

// MARK: Audiobooks tab

struct AudiobooksView: View {
    @Environment(\.modelContext) private var context
    @Environment(PlayerEngine.self) private var engine
    @Query(filter: #Predicate<Podcast> { $0.isAudiobook }) private var books: [Podcast]

    @State private var importing = false
    @State private var working = false
    @State private var message: String?
    @State private var deleting: Podcast?

    /// Most recently listened first, then newest added.
    private var sorted: [Podcast] {
        books.sorted { a, b in
            let la = a.episodes.first?.lastPlayedAt ?? a.subscribedAt ?? .distantPast
            let lb = b.episodes.first?.lastPlayedAt ?? b.subscribedAt ?? .distantPast
            return la > lb
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if working || message != nil {
                    HStack(spacing: 10) {
                        if working { ProgressView() }
                        Text(working ? "Adding to your library…" : (message ?? "")).font(.subheadline)
                        Spacer()
                        if !working {
                            Button("Dismiss", systemImage: "xmark") { message = nil }
                                .labelStyle(.iconOnly).foregroundStyle(.secondary)
                        }
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color.auxSurface))
                }
                if books.isEmpty {
                    ContentUnavailableView {
                        Label("No Audiobooks", systemImage: "books.vertical")
                    } description: {
                        Text("Add a book from Files: one file, a folder of chapters, or several files that make up one book. MP3, M4B, M4A, AAC, FLAC and WAV all work.")
                    } actions: {
                        Button("Add from Files") { importing = true }.buttonStyle(.borderedProminent)
                    }
                    .padding(.top, 60)
                } else {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 20) {
                        ForEach(sorted) { book in
                            NavigationLink(value: Route.podcast(book)) {
                                BookTile(book: book)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                if let episode = book.episodes.first {
                                    Button(engine.isCurrent(episode) && engine.isPlaying ? "Pause" : "Play", systemImage: "play") {
                                        engine.isCurrent(episode) ? engine.togglePlayPause() : engine.play(episode)
                                    }
                                    Button(episode.isPlayed ? "Mark as Unfinished" : "Mark as Finished", systemImage: "checkmark.circle") {
                                        episode.isPlayed ? engine.markUnplayed(episode) : engine.markPlayed(episode)
                                    }
                                }
                                Button("Delete Book", systemImage: "trash", role: .destructive) { deleting = book }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 24)
        }
        .background(Color.auxBackground)
        .navigationTitle("Audiobooks")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Add from Files", systemImage: "plus") { importing = true }
                    .disabled(working)
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.audio, .folder, .data], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result, !urls.isEmpty else { return }
            working = true
            message = nil
            Task {
                do {
                    let added = try await BookImporter.importBooks(urls, context: context)
                    message = added.count == 1 ? "Added \(added[0].title)." : "Added \(added.count) books."
                } catch {
                    message = error.localizedDescription
                }
                working = false
            }
        }
        .confirmationDialog("Delete \(deleting?.displayTitle ?? "this book")?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible) {
            Button("Delete Book", role: .destructive) {
                if let deleting { BookImporter.delete(deleting, context: context, engine: engine) }
            }
        } message: {
            Text("This removes the book and its audio from Aux. The original file in Files isn't touched.")
        }
    }
}

private struct BookTile: View {
    @Environment(PlayerEngine.self) private var engine
    let book: Podcast

    var body: some View {
        let episode = book.episodes.first
        VStack(alignment: .leading, spacing: 7) {
            ArtworkView(url: book.displayArtwork, cornerRadius: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(book.displayTitle).font(.subheadline.weight(.semibold)).lineLimit(2)
                if !book.author.isEmpty {
                    Text(book.author).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                }
                if let episode {
                    BookProgress(episode: episode).padding(.top, 2)
                }
            }
        }
        .contentShape(Rectangle())
    }
}

private struct BookProgress: View {
    @Environment(PlayerEngine.self) private var engine
    let episode: Episode

    var body: some View {
        let position = engine.position(of: episode)
        let length = engine.isCurrent(episode) && engine.duration > 0 ? engine.duration : episode.duration
        if episode.isPlayed {
            Label("Finished", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(Color.auxRed)
        } else if position > 1, length > 0 {
            HStack(spacing: 6) {
                ProgressCapsule(value: position / length).foregroundStyle(Color.auxRed).frame(height: 4)
                Text("\(formatLength(length - position)) left").font(.caption).foregroundStyle(.secondary).fixedSize()
            }
        } else if length > 0 {
            Text(formatLength(length)).font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: Book page

struct BookView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(PlayerEngine.self) private var engine
    let book: Podcast

    @State private var chapters: [Chapter] = []
    @State private var tint: Color
    @State private var showingSettings = false
    @State private var confirmDelete = false

    init(book: Podcast) {
        self.book = book
        _tint = State(initialValue: ImageCache.shared.cachedTint(book.displayArtwork) ?? Color.gray.opacity(0.3))
    }

    private var episode: Episode? { book.episodes.first }

    var body: some View {
        List {
            VStack(spacing: 14) {
                ArtworkView(url: book.displayArtwork, cornerRadius: 14)
                    .frame(width: 230, height: 230)
                    .shadow(color: .black.opacity(0.4), radius: 24, y: 12)
                VStack(spacing: 3) {
                    Text(book.displayTitle).font(.title2.weight(.heavy)).multilineTextAlignment(.center)
                    if !book.author.isEmpty {
                        Text(book.author).font(.callout.weight(.medium)).foregroundStyle(Color.auxRed)
                    }
                    if let episode {
                        Text(lengthLine(episode)).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if let episode {
                    let current = engine.isCurrent(episode)
                    let playing = current && engine.isPlaying
                    Button {
                        current ? engine.togglePlayPause() : engine.play(episode)
                    } label: {
                        Label(playing ? "Pause" : (engine.position(of: episode) > 1 ? "Resume" : "Play"),
                              systemImage: playing ? "pause.fill" : "play.fill")
                            .font(.body.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .frame(height: 48)
                            .background(RoundedRectangle(cornerRadius: 12).fill(Color.auxRed))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    BookProgress(episode: episode)
                }
            }
            .frame(maxWidth: .infinity)
            .listRowInsets(EdgeInsets(top: 8, leading: 18, bottom: 16, trailing: 18))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)

            if let episode {
                EpisodeBookmarks(episode: episode)
                    .listRowInsets(EdgeInsets(top: 4, leading: 18, bottom: 12, trailing: 18))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }

            if !chapters.isEmpty, let episode {
                Section {
                    ForEach(chapters) { chapter in
                        let isNow = engine.isCurrent(episode) && engine.currentChapter == chapter
                        Button {
                            engine.play(episode, at: chapter.start)
                        } label: {
                            HStack {
                                Text(chapter.title)
                                    .fontWeight(isNow ? .bold : .regular)
                                    .foregroundStyle(isNow ? Color.auxRed : Color.primary)
                                    .lineLimit(2)
                                Spacer()
                                Text(formatClock(chapter.start)).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                        .listRowBackground(Color.clear)
                    }
                } header: {
                    Text("\(chapters.count) Chapters").font(.title3.weight(.bold)).foregroundStyle(.primary).textCase(nil)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background { HeaderBackground(tint: book.customTintHex.map { Color(hex: $0) } ?? tint) }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Book Settings", systemImage: "slider.horizontal.3") { showingSettings = true }
                    if let episode {
                        Button(episode.isPlayed ? "Mark as Unfinished" : "Mark as Finished", systemImage: "checkmark.circle") {
                            episode.isPlayed ? engine.markUnplayed(episode) : engine.markPlayed(episode)
                        }
                        Button(episode.isStarred ? "Unstar" : "Star", systemImage: "star") { engine.toggleStar(episode) }
                    }
                    Button("Delete Book", systemImage: "trash", role: .destructive) { confirmDelete = true }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("More options")
            }
        }
        .sheet(isPresented: $showingSettings) { ShowSettingsView(podcast: book) }
        .confirmationDialog("Delete \(book.displayTitle)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Book", role: .destructive) {
                BookImporter.delete(book, context: context, engine: engine)
                dismiss()
            }
        } message: {
            Text("This removes the book and its audio from Aux. The original file in Files isn't touched.")
        }
        .task {
            if let episode { chapters = await BookAssets.chapters(for: episode) }
        }
        .task(id: book.displayArtwork) {
            if let color = await ImageCache.shared.tint(book.displayArtwork) { tint = color }
        }
    }

    private func lengthLine(_ episode: Episode) -> String {
        var parts: [String] = []
        if episode.duration > 0 { parts.append(formatLength(episode.duration)) }
        let files = episode.bookFileURLs.count
        if files > 1 { parts.append("\(files) files") }
        if let ext = episode.bookFileURLs.first?.pathExtension.uppercased(), !ext.isEmpty { parts.append(ext) }
        return parts.joined(separator: " · ")
    }
}
