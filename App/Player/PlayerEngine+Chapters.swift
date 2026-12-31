import Foundation
import MediaPlayer

/// Chapters: where you are, moving between them, skipping some, and their pictures.
extension PlayerEngine {
    var currentChapter: Chapter? {
        chapters.last { $0.start <= currentTime + 0.5 }
    }

    /// What to show for the episode playing: the chapter's picture, or the episode's.
    var nowArtwork: String? { chapterArtwork ?? current?.artwork }

    func updateChapterArtwork() {
        let on = UserDefaults.standard.object(forKey: Self.chapterArtKey) as? Bool ?? true
        let image = on ? currentChapter?.image : nil
        guard image != chapterArtwork else { return }
        chapterArtwork = image
        // The lock screen follows along.
        let token = loadToken
        guard let url = nowArtwork else { return }
        Task {
            guard let picture = await ImageCache.shared.image(url), loadToken == token, nowArtwork == url else { return }
            artwork = Self.makeArtwork(picture)
            updateNowPlaying()
        }
    }

    func isSkipped(_ chapter: Chapter, in episode: Episode) -> Bool {
        let marks = episode.skippedChapters.split(separator: ",").compactMap { Int($0) }
        return marks.contains(Int(chapter.start))
    }

    func toggleSkip(_ chapter: Chapter, in episode: Episode) {
        var marks = episode.skippedChapters.split(separator: ",").compactMap { Int($0) }
        let start = Int(chapter.start)
        if let index = marks.firstIndex(of: start) { marks.remove(at: index) } else { marks.append(start) }
        episode.skippedChapters = marks.map(String.init).joined(separator: ",")
    }

    func nextChapter() {
        guard let next = chapters.first(where: { $0.start > currentTime + 1 }) else { return }
        seek(to: next.start)
    }

    func previousChapter() {
        // Within the first few seconds of a chapter, go to the one before; otherwise restart this one.
        let starts = chapters.filter { $0.start <= currentTime }.map(\.start)
        guard let currentStart = starts.last else { seek(to: 0); return }
        if currentTime - currentStart < 4, starts.count > 1 {
            seek(to: starts[starts.count - 2])
        } else {
            seek(to: currentStart)
        }
    }
}
