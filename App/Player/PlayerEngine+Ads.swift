import Foundation
import SwiftUI

/// Ads and transcripts for what is playing.
extension PlayerEngine {
    var adMode: AdMode { AdMode.effective(for: current?.podcast) }

    /// The ad playing right now, unless ads are kept for this show.
    var currentAd: AdRange? {
        guard adMode != .keep else { return nil }
        return adRanges.first { currentTime >= $0.start && currentTime < $0.end - 1 }
    }

    func skipAd() {
        guard let ad = currentAd else { return }
        skippedAds.insert(ad.id)
        ListeningStats.shared.addAdSkip(ad.end - currentTime)
        seek(to: ad.end)
    }

    /// Ads from ad-labeled chapters plus any the transcript turned up; generated chapters when the show has none.
    private func applyTranscript(_ stored: StoredTranscript?) {
        currentTranscript = stored
        if let stored, !stored.chapters.isEmpty, chapters.isEmpty || chapters.allSatisfy(\.generated) {
            chapters = stored.chapters.enumerated().map { Chapter(id: $0.offset, start: $0.element.start, title: $0.element.title, generated: true) }
        }
        var ranges = (stored?.ads ?? []) + repeatRanges
        let real = chapters.filter { !$0.generated }
        for (index, chapter) in real.enumerated() where PlaybackSettings.looksLikeAd(chapter.title) {
            let end = index + 1 < real.count ? real[index + 1].start : duration
            if end > chapter.start { ranges.append(AdRange(start: chapter.start, end: end, reason: "Ad chapter")) }
        }
        let refused = PlaybackMath.ranges(from: current?.notAds ?? "")
        ranges.removeAll { ad in refused.contains { PlaybackMath.overlap($0, ad.start...max(ad.end, ad.start)) > 0.5 } }
        var merged: [AdRange] = []
        for range in ranges.sorted(by: { $0.start < $1.start }) {
            if let last = merged.last, range.start <= last.end {
                merged[merged.count - 1].end = max(last.end, range.end)
            } else {
                merged.append(range)
            }
        }
        adRanges = merged
    }

    func loadTranscriptData(for episode: Episode, token: UUID) async {
        let key = episode.key
        let length = max(duration, episode.duration)
        let localFile = episode.localURL
        var stored: StoredTranscript?
        if episode.hasLocalTranscript {
            stored = await Task.detached(priority: .utility) { TranscriptStore.loadCurrent(key, duration: length) }.value
        }
        let repeats = await Task.detached(priority: .utility) { RepeatStore.load(key) }.value
        guard loadToken == token else { return }
        // Shows that insert ads on the fly can serve different ads in each copy of an episode. Times worked out
        // from one copy are only trusted for that copy, so a different download doesn't skip real content.
        let size = AdMatcher.fileSize(localFile)
        func sameCopy(_ bytes: Int64?) -> Bool {
            guard let bytes, bytes > 0, size > 0 else { return true }
            return abs(Double(size - bytes)) / Double(bytes) < 0.01
        }
        if let s = stored {
            let known = s.source == "device" && size > 0 && (s.audioBytes ?? 0) > 0
            // A show's own transcript is usually made before ads are dropped in, so every time after the first
            // ad is off. Without a file to compare, check that the transcript ends about where the audio does.
            let trusted = known ? sameCopy(s.audioBytes) : TranscriptAnalysis.linesUp(s.segments, duration: max(duration, episode.duration))
            transcriptTrusted = trusted
            if !trusted {
                AuxLog.info("Transcript for \(episode.title) doesn't line up with this copy of the audio; not using its ad times")
                stored?.ads = []
                stored?.chapters = []
            }
        }
        repeatRanges = repeats.flatMap { sameCopy($0.audioBytes) ? $0.ranges : nil } ?? []
        applyTranscript(stored)
        // Bookmarks made before the transcript was ready get their words now.
        if transcriptTrusted, let stored { BookmarkQuotes.fill(from: stored, duration: max(duration, episode.duration), context: context) }
    }

    /// Called when audio matching finds repeats in an episode.
    func repeatsUpdated(_ key: String) {
        guard current?.key == key else { return }
        let localFile = current?.localURL
        Task {
            let info = await Task.detached(priority: .utility) { RepeatStore.load(key) }.value
            guard current?.key == key, let info else { return }
            let size = AdMatcher.fileSize(localFile)
            guard size == 0 || info.audioBytes == 0 || abs(Double(size - info.audioBytes)) / Double(info.audioBytes) < 0.01 else { return }
            repeatRanges = info.ranges
            applyTranscript(currentTranscript)
        }
    }

    /// Called when a transcript finishes, so the episode playing now picks up its chapters and ads.
    func transcriptSaved(_ stored: StoredTranscript) {
        guard current?.key == stored.key else { return }
        transcriptTrusted = stored.source == "device" || TranscriptAnalysis.linesUp(stored.segments, duration: duration)
        applyTranscript(stored)
    }

    /// The episode's transcript as sentences, when its times match the audio. Books and unmatched transcripts have none.
    var spokenLines: [SpokenLine] {
        guard transcriptTrusted, let currentTranscript else { return [] }
        return SpokenLines.make(from: currentTranscript.segments)
    }

    /// Remembers that a stretch isn't an ad, and goes back to it if it was just skipped.
    func markNotAd(_ ad: AdRange, goBack: Bool) {
        guard let current else { return }
        let entry = "\(Int(ad.start))-\(Int(ad.end.rounded(.up)))"
        current.notAds = current.notAds.isEmpty ? entry : current.notAds + "," + entry
        lastSkippedAd = nil
        adNotice = nil
        applyTranscript(currentTranscript)
        if goBack {
            ListeningStats.shared.addAdSkip(-ad.length)
            seek(to: ad.start)
        }
    }

    func showAdNotice(_ text: String) {
        adNotice = text
        noticeTask?.cancel()
        noticeTask = Task {
            // Long enough to notice, reach over and say it wasn't an ad.
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            adNotice = nil
            lastSkippedAd = nil
        }
    }
}
