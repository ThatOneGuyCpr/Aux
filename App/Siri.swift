import AppIntents
import Intents
import SwiftData
import SwiftUI

// MARK: What Siri and Shortcuts can name

struct ShowEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Show"
    static let defaultQuery = ShowQuery()

    var id: String
    var name: String
    var author: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)", subtitle: "\(author)") }

    @MainActor init(_ podcast: Podcast) {
        id = podcast.feedURL
        name = podcast.displayTitle
        author = podcast.author
    }
}

struct ShowQuery: EntityStringQuery {
    @MainActor func entities(for ids: [String]) async throws -> [ShowEntity] {
        ids.compactMap { FeedService.existing($0, in: AuxCore.context) }.map(ShowEntity.init)
    }
    @MainActor func suggestedEntities() async throws -> [ShowEntity] { AuxLibrary.shows(in: AuxCore.context).map(ShowEntity.init) }
    @MainActor func entities(matching text: String) async throws -> [ShowEntity] {
        Spoken.best(text, in: AuxLibrary.shows(in: AuxCore.context)) { $0.displayTitle }.map(ShowEntity.init)
    }
}

struct PlaylistEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Playlist"
    static let defaultQuery = PlaylistQuery()

    var id: String
    var name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

    @MainActor init(_ playlist: Playlist) {
        id = playlist.id
        name = playlist.name
    }
}

struct PlaylistQuery: EntityStringQuery {
    @MainActor func entities(for ids: [String]) async throws -> [PlaylistEntity] {
        AuxLibrary.playlists(in: AuxCore.context).filter { ids.contains($0.id) }.map(PlaylistEntity.init)
    }
    @MainActor func suggestedEntities() async throws -> [PlaylistEntity] { AuxLibrary.playlists(in: AuxCore.context).map(PlaylistEntity.init) }
    @MainActor func entities(matching text: String) async throws -> [PlaylistEntity] {
        Spoken.best(text, in: AuxLibrary.playlists(in: AuxCore.context)) { $0.name }.map(PlaylistEntity.init)
    }
}

/// Matching names the way they come out of dictation: case, punctuation, "the" and small slips don't matter.
enum Spoken {
    static func plain(_ text: String) -> String {
        let words = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .replacingOccurrences(of: "&", with: " and ")
            .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        return words.filter { !["the", "a", "an", "podcast", "show", "playlist", "audiobook", "book"].contains($0) }.joined(separator: " ")
    }

    static func score(_ said: String, _ name: String) -> Double {
        let a = plain(said), b = plain(name)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        if a == b { return 1 }
        if a.replacingOccurrences(of: " ", with: "") == b.replacingOccurrences(of: " ", with: "") { return 0.98 }
        if b.hasPrefix(a + " ") || a.hasPrefix(b + " ") { return 0.9 }
        let said = Set(a.split(separator: " ")), known = Set(b.split(separator: " "))
        let shared = Double(said.intersection(known).count)
        return shared == 0 ? 0 : 0.8 * shared / Double(max(said.count, min(known.count, said.count + 2)))
    }

    static func best<T>(_ said: String, in items: [T], name: (T) -> String) -> [T] {
        items.map { ($0, score(said, name($0))) }.filter { $0.1 >= 0.45 }.sorted { $0.1 > $1.1 }.map(\.0)
    }
}

enum AuxIntentError: Error, CustomLocalizedStringResourceConvertible {
    case nothingPlaying, noBook, empty(String)

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .nothingPlaying: "Nothing is playing in Aux."
        case .noBook: "You don't have an audiobook in progress."
        case .empty(let name): "There's nothing to play in \(name)."
        }
    }
}

// MARK: Actions

struct ResumeIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Resume"
    static let description = IntentDescription("Picks up the last thing you were playing.")

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let episode = AuxCore.engine.current else { throw AuxIntentError.nothingPlaying }
        AuxCore.engine.resume()
        return .result(dialog: "Resuming \(episode.title).")
    }
}

struct ResumeBookIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Resume Audiobook"
    static let description = IntentDescription("Picks up the audiobook you're in the middle of.")

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let book = AuxLibrary.books(in: AuxCore.context).first(where: { $0.episodes.first?.isPlayed == false }),
              let episode = book.episodes.first else { throw AuxIntentError.noBook }
        AuxCore.engine.play(episode)
        return .result(dialog: "Resuming \(book.displayTitle).")
    }
}

struct PlayShowIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play a Show"
    static let description = IntentDescription("Plays the next episode of a show you follow, or the newest.")

    @Parameter(title: "Show") var show: ShowEntity
    @Parameter(title: "Newest Episode", default: false) var newest: Bool

    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$show)") { \.$newest } }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let podcast = FeedService.existing(show.id, in: AuxCore.context),
              let episode = newest ? podcast.episodes.max(by: { $0.pubDate < $1.pubDate }) : AuxCore.next(in: podcast) else {
            throw AuxIntentError.empty(show.name)
        }
        AuxCore.engine.play(episode)
        return .result(dialog: "Playing \(episode.title), from \(podcast.displayTitle).")
    }
}

struct PlayPlaylistIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play a Playlist"
    static let description = IntentDescription("Plays a playlist from the top, at a speed you pick if you like.")

    @Parameter(title: "Playlist") var playlist: PlaylistEntity
    @Parameter(title: "Speed", inclusiveRange: (0.5, 3)) var speed: Double?

    static var parameterSummary: some ParameterSummary { Summary("Play \(\.$playlist)") { \.$speed } }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let list = AuxLibrary.playlists(in: AuxCore.context).first(where: { $0.id == playlist.id }) else { throw AuxIntentError.empty(playlist.name) }
        let episodes = Library.episodes(for: list, context: AuxCore.context)
        guard !episodes.isEmpty else { throw AuxIntentError.empty(list.name) }
        AuxCore.play(episodes)
        if let speed { AuxCore.engine.setRate(Float(speed)) }
        return .result(dialog: "Playing \(list.name), \(episodes.count) episodes.")
    }
}

struct PlayUpNextIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play Up Next"
    static let description = IntentDescription("Starts the first episode in Up Next.")

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let first = AuxCore.engine.queue().first else { throw AuxIntentError.empty("Up Next") }
        AuxCore.engine.play(first)
        return .result(dialog: "Playing \(first.title).")
    }
}

struct BookmarkIntent: AppIntent {
    static let title: LocalizedStringResource = "Bookmark This"
    static let description = IntentDescription("Bookmarks what's playing, with the words being said when there's a transcript.")

    @Parameter(title: "Note") var note: String?

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let engine = AuxCore.engine!
        guard engine.current != nil else { throw AuxIntentError.nothingPlaying }
        let lines = engine.spokenLines
        let guess = SpokenLines.likelyQuote(at: engine.currentTime, in: lines)
        engine.addBookmark(note: note ?? "", quote: guess.map { QuoteText.words(lines[$0]) } ?? "", at: guess.flatMap { lines[$0.lowerBound].start })
        return .result(dialog: "Bookmarked at \(formatClock(engine.currentTime)).")
    }
}

struct SkipAdIntent: AppIntent {
    static let title: LocalizedStringResource = "Skip This Ad"
    static let description = IntentDescription("Jumps past the ad that's playing, or ahead by your skip length if Aux hasn't marked one.")

    @MainActor func perform() async throws -> some IntentResult {
        guard AuxCore.engine.current != nil else { throw AuxIntentError.nothingPlaying }
        AuxCore.engine.currentAd != nil ? AuxCore.engine.skipAd() : AuxCore.engine.skipForward()
        return .result()
    }
}

struct SpeedIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Speed"
    static let description = IntentDescription("Changes the playback speed.")

    @Parameter(title: "Speed", inclusiveRange: (0.5, 3)) var speed: Double

    static var parameterSummary: some ParameterSummary { Summary("Set the speed to \(\.$speed)×") }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        AuxCore.engine.setRate(Float(speed))
        return .result(dialog: "Speed set to \(formatSpeed(AuxCore.engine.rate)).")
    }
}

struct SleepIntent: AppIntent {
    enum StopPoint: String, AppEnum {
        case minutes, chapter, episode
        static let typeDisplayRepresentation: TypeDisplayRepresentation = "Stop After"
        static let caseDisplayRepresentations: [StopPoint: DisplayRepresentation] = [
            .minutes: "A number of minutes", .chapter: "This chapter", .episode: "This episode",
        ]
    }

    static let title: LocalizedStringResource = "Set Sleep Timer"
    static let description = IntentDescription("Stops playback after a while, or at the end of the chapter or episode.")

    @Parameter(title: "Stop After", default: .minutes) var stop: StopPoint
    @Parameter(title: "Minutes", default: 30, inclusiveRange: (1, 240)) var minutes: Int

    static var parameterSummary: some ParameterSummary {
        When(\SleepIntent.$stop, .equalTo, StopPoint.minutes) {
            Summary("Stop after \(\.$minutes) minutes") { \.$stop }
        } otherwise: {
            Summary("Stop after \(\.$stop)")
        }
    }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        switch stop {
        case .minutes:
            AuxCore.engine.setSleepTimer(minutes: minutes)
            return .result(dialog: "Aux will stop in \(minutes) minutes.")
        case .chapter:
            AuxCore.engine.setSleepTimer(.endOfChapter)
            return .result(dialog: "Aux will stop after this chapter.")
        case .episode:
            AuxCore.engine.setSleepTimer(.endOfEpisode)
            return .result(dialog: "Aux will stop after this episode.")
        }
    }
}

// MARK: Phrases that work without setting anything up

struct AuxShortcuts: AppShortcutsProvider {
    static let shortcutTileColor: ShortcutTileColor = .red

    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ResumeIntent(), phrases: ["Resume \(.applicationName)", "Play \(.applicationName)", "Keep playing in \(.applicationName)"],
                    shortTitle: "Resume", systemImageName: "play.fill")
        AppShortcut(intent: ResumeBookIntent(), phrases: ["Resume my audiobook in \(.applicationName)", "Read my book in \(.applicationName)", "Continue my book in \(.applicationName)"],
                    shortTitle: "Resume Audiobook", systemImageName: "book.fill")
        AppShortcut(intent: BookmarkIntent(), phrases: ["Bookmark this in \(.applicationName)", "Save this moment in \(.applicationName)"],
                    shortTitle: "Bookmark This", systemImageName: "bookmark.fill")
        AppShortcut(intent: PlayPlaylistIntent(), phrases: ["Play \(\.$playlist) in \(.applicationName)", "Play my \(\.$playlist) playlist in \(.applicationName)", "Play a playlist in \(.applicationName)"],
                    shortTitle: "Play a Playlist", systemImageName: "music.note.list")
        AppShortcut(intent: PlayShowIntent(), phrases: ["Play the show \(\.$show) in \(.applicationName)", "Play the latest \(\.$show) in \(.applicationName)"],
                    shortTitle: "Play a Show", systemImageName: "square.stack.fill")
        AppShortcut(intent: PlayUpNextIntent(), phrases: ["Play Up Next in \(.applicationName)", "Play my queue in \(.applicationName)"],
                    shortTitle: "Play Up Next", systemImageName: "list.bullet")
        AppShortcut(intent: SkipAdIntent(), phrases: ["Skip this ad in \(.applicationName)", "Skip the ad in \(.applicationName)"],
                    shortTitle: "Skip This Ad", systemImageName: "forward.end.fill")
        AppShortcut(intent: SleepIntent(), phrases: ["Set a sleep timer in \(.applicationName)", "Stop \(.applicationName) after this chapter"],
                    shortTitle: "Sleep Timer", systemImageName: "moon.zzz.fill")
    }
}

// MARK: "Hey Siri, play … on Aux"

/// The older kind of request. It's what Siri uses for "play X on Aux", and what CarPlay's Siri button needs.
final class PlayMediaHandler: NSObject, INPlayMediaIntentHandling {
    @MainActor
    static func find(_ search: INMediaSearch?) -> INMediaItem? {
        let context = AuxCore.context
        let name = search?.mediaName ?? search?.albumName ?? search?.artistName ?? ""
        guard !Spoken.plain(name).isEmpty else {
            if search?.mediaType == .audioBook {
                return AuxLibrary.books(in: context).first { $0.episodes.first?.isPlayed == false }.map(item)
            }
            return AuxCore.engine.current.map { INMediaItem(identifier: "episode|" + $0.key, title: $0.title, type: .podcastEpisode, artwork: nil, artist: $0.showTitle) }
        }
        var found: [(INMediaItem, Double)] = []
        for show in AuxLibrary.shows(in: context) { found.append((item(show), Spoken.score(name, show.displayTitle))) }
        for book in AuxLibrary.books(in: context) {
            found.append((item(book), Spoken.score(name, book.displayTitle) + (search?.mediaType == .audioBook ? 0.1 : 0)))
        }
        for list in AuxLibrary.playlists(in: context) {
            found.append((INMediaItem(identifier: "playlist|" + list.id, title: list.name, type: .playlist, artwork: nil),
                          Spoken.score(name, list.name) + (search?.mediaType == .playlist ? 0.1 : 0)))
        }
        for (words, id) in [("up next", "upnext"), ("queue", "upnext"), ("downloads", "downloaded"), ("downloaded", "downloaded"), ("starred", "starred"), ("new episodes", "new")] {
            found.append((INMediaItem(identifier: id + "|", title: words.capitalized, type: .playlist, artwork: nil), Spoken.score(name, words)))
        }
        return found.filter { $0.1 >= 0.45 }.max { $0.1 < $1.1 }?.0
    }

    @MainActor
    private static func item(_ podcast: Podcast) -> INMediaItem {
        INMediaItem(identifier: "show|" + podcast.feedURL, title: podcast.displayTitle, type: podcast.isAudiobook ? .audioBook : .podcastShow,
                    artwork: nil, artist: podcast.author)
    }

    /// What to play for something `find` came up with.
    @MainActor
    static func episodes(for id: String) -> [Episode] {
        let context = AuxCore.context
        let parts = id.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let rest = parts.count > 1 ? parts[1] : ""
        switch parts.first {
        case "episode": return [AuxLibrary.episode(rest, in: context)].compactMap { $0 }
        case "show": return [FeedService.existing(rest, in: context).flatMap(AuxCore.next)].compactMap { $0 }
        case "playlist": return AuxLibrary.playlists(in: context).first { $0.id == rest }.map { Library.episodes(for: $0, context: context) } ?? []
        case "upnext": return AuxCore.engine.queue()
        case "downloaded": return AuxLibrary.downloaded(in: context)
        case "starred": return AuxLibrary.starred(in: context)
        case "new": return AuxLibrary.new(in: context)
        default: return []
        }
    }

    func resolveMediaItems(for intent: INPlayMediaIntent) async -> [INPlayMediaMediaItemResolutionResult] {
        if let given = intent.mediaItems, !given.isEmpty { return INPlayMediaMediaItemResolutionResult.successes(with: given) }
        guard let item = await Self.find(intent.mediaSearch) else { return [INPlayMediaMediaItemResolutionResult.unsupported()] }
        return INPlayMediaMediaItemResolutionResult.successes(with: [item])
    }

    func handle(intent: INPlayMediaIntent) async -> INPlayMediaIntentResponse {
        let id = intent.mediaItems?.first?.identifier
        let speed = intent.playbackSpeed
        let played = await MainActor.run { () -> Bool in
            guard let id else {
                AuxCore.engine.resume()
                return AuxCore.engine.current != nil
            }
            let episodes = Self.episodes(for: id)
            guard let first = episodes.first else { return false }
            episodes.count == 1 || id.hasPrefix("upnext") ? AuxCore.engine.play(first) : AuxCore.play(episodes)
            if let speed { AuxCore.engine.setRate(Float(speed)) }
            return true
        }
        return INPlayMediaIntentResponse(code: played ? .success : .failureNoUnplayedContent, userActivity: nil)
    }
}
