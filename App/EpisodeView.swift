import SwiftUI

struct EpisodeView: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(Router.self) private var router
    let episode: Episode

    @State private var tint: Color
    @State private var showingTranscript = false

    init(episode: Episode) {
        self.episode = episode
        _tint = State(initialValue: ImageCache.shared.cachedTint(episode.artwork) ?? Color.gray.opacity(0.3))
    }

    private var notes: AttributedString {
        let source = episode.notesHTML.isEmpty ? episode.summary : episode.notesHTML
        return ShowNotes.attributed(source)
    }

    private var lengthLine: String {
        var parts: [String] = []
        let date = episodeDateLabel(episode.pubDate)
        if !date.isEmpty { parts.append(date) }
        if episode.duration > 0 { parts.append(formatLength(episode.duration)) }
        if episode.isPlayed { parts.append("Played") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .center, spacing: 14) {
                    ArtworkView(url: episode.artwork, cornerRadius: 12)
                        .frame(width: 96, height: 96)
                        .shadow(color: .black.opacity(0.4), radius: 14, y: 6)
                    VStack(alignment: .leading, spacing: 4) {
                        if let podcast = episode.podcast {
                            Button(podcast.displayTitle) { router.push(.podcast(podcast)) }
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.auxRed)
                                .buttonStyle(.plain)
                                .lineLimit(2)
                        }
                        Text(lengthLine).font(.footnote).foregroundStyle(.secondary)
                    }
                }

                Text(episode.title)
                    .font(.title2.weight(.heavy))
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 14) {
                    PlayPill(episode: episode)
                    Spacer()
                    Button {
                        engine.toggleStar(episode)
                    } label: {
                        Image(systemName: episode.isStarred ? "star.fill" : "star")
                            .font(.title3)
                            .foregroundStyle(episode.isStarred ? Color.yellow : Color.secondary)
                            .frame(width: 30, height: 30)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(episode.isStarred ? "Unstar" : "Star")
                    .sensoryFeedback(.selection, trigger: episode.isStarred)
                    if episode.transcriptURL != nil || episode.hasLocalTranscript {
                        Button { showingTranscript = true } label: {
                            Image(systemName: "quote.bubble").font(.title3).foregroundStyle(.secondary).frame(width: 30, height: 30)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Transcript")
                    }
                    if !engine.isCurrent(episode) {
                        Button {
                            episode.inQueue ? Undoable.removeFromQueue(episode, engine: engine) : engine.addToQueue(episode)
                        } label: {
                            Image(systemName: episode.inQueue ? "text.badge.checkmark" : "text.badge.plus")
                                .font(.title3)
                                .foregroundStyle(episode.inQueue ? Color.auxRed : Color.secondary)
                                .frame(width: 30, height: 30)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(episode.inQueue ? "Remove from Up Next" : "Add to Up Next")
                    }
                    DownloadButton(episode: episode)
                }

                EpisodeBookmarks(episode: episode)

                Divider()

                if notes.characters.isEmpty {
                    Text("No show notes for this episode.").foregroundStyle(.secondary)
                } else {
                    Text(notes)
                        .font(.body)
                        .foregroundStyle(.primary.opacity(0.88))
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 40)
        }
        .sheet(isPresented: $showingTranscript) { TranscriptView(episode: episode).environment(\.colorScheme, .dark) }
        .background { HeaderBackground(tint: tint, height: 360) }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    EpisodeActions(episode: episode, showGoToShow: true)
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("More options")
            }
        }
        .environment(\.openURL, OpenURLAction { url in
            if let seconds = ShowNotes.seconds(from: url) {
                engine.play(episode, at: seconds)
                return .handled
            }
            return .systemAction
        })
        .task {
            if let color = await ImageCache.shared.tint(episode.artwork) {
                withAnimation(.easeOut(duration: 0.3)) { tint = color }
            }
        }
    }
}

/// Turns feed show notes into styled text: real links stay tappable, and
/// timestamps like 12:34 or 1:02:03 become links that jump to that spot.
enum ShowNotes {
    private static let seekScheme = "aux-seek"

    static func seconds(from url: URL) -> Double? {
        guard url.scheme == seekScheme, let value = Double(url.lastPathComponent) else { return nil }
        return value
    }

    static func attributed(_ source: String) -> AttributedString {
        let isHTML = source.looksLikeHTML
        var segments: [(text: String, url: URL?)] = []

        if isHTML, let anchor = try? NSRegularExpression(
            pattern: "<a\\s[^>]*?href\\s*=\\s*[\"']([^\"']+)[\"'][^>]*>(.*?)</a>",
            options: [.caseInsensitive, .dotMatchesLineSeparators]) {
            var cursor = source.startIndex
            for match in anchor.matches(in: source, range: NSRange(source.startIndex..., in: source)) {
                guard let whole = Range(match.range, in: source),
                      let href = Range(match.range(at: 1), in: source),
                      let inner = Range(match.range(at: 2), in: source) else { continue }
                segments.append((String(source[cursor..<whole.lowerBound]), nil))
                let link = String(source[href]).replacingOccurrences(of: "&amp;", with: "&")
                segments.append((String(source[inner]), URL(string: link)))
                cursor = whole.upperBound
            }
            segments.append((String(source[cursor...]), nil))
        } else {
            segments = [(source, nil)]
        }

        var result = AttributedString()
        for segment in segments {
            let text = isHTML ? segment.text.plainFromHTML(trim: false) : segment.text
            if let url = segment.url, url.scheme == "http" || url.scheme == "https" || url.scheme == "mailto" {
                let label = text.trimmingCharacters(in: .whitespacesAndNewlines)
                var piece = AttributedString(label.isEmpty ? url.absoluteString : label)
                piece.link = url
                result += piece
            } else {
                result += linkingTimestamps(in: text)
            }
        }

        // Trim leading and trailing blank space left over from the HTML.
        while let first = result.characters.first, first.isWhitespace {
            result.removeSubrange(result.startIndex..<result.characters.index(after: result.startIndex))
        }
        while let last = result.characters.last, last.isWhitespace {
            result.removeSubrange(result.characters.index(before: result.endIndex)..<result.endIndex)
        }
        return result
    }

    private static func linkingTimestamps(in text: String) -> AttributedString {
        guard let regex = try? NSRegularExpression(pattern: "(?<![\\d:])(?:(\\d{1,2}):)?(\\d{1,2}):(\\d{2})(?![\\d:])") else {
            return AttributedString(text)
        }
        var result = AttributedString()
        var cursor = text.startIndex
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let whole = Range(match.range, in: text),
                  let minutesRange = Range(match.range(at: 2), in: text),
                  let secondsRange = Range(match.range(at: 3), in: text),
                  let minutes = Int(text[minutesRange]), let seconds = Int(text[secondsRange]), seconds < 60 else { continue }
            let hours = Range(match.range(at: 1), in: text).flatMap { Int(text[$0]) } ?? 0
            if hours == 0 && minutes >= 60 { continue }
            result += AttributedString(String(text[cursor..<whole.lowerBound]))
            var stamp = AttributedString(String(text[whole]))
            stamp.link = URL(string: "\(seekScheme)://t/\(hours * 3600 + minutes * 60 + seconds)")
            stamp.swiftUI.font = Font.body.monospacedDigit().weight(.semibold)
            result += stamp
            cursor = whole.upperBound
        }
        result += AttributedString(String(text[cursor...]))
        return result
    }
}
