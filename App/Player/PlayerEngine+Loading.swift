import AVFoundation
import MediaPlayer
import SwiftData
import SwiftUI

/// Loading, finishing and saving the place in an episode.
extension PlayerEngine {
    func load(_ episode: Episode, autoplay: Bool, at start: Double? = nil) {
        savePosition()
        let reloading = current?.key == episode.key
        if let leaving = current, !reloading { finishIfNearEnd(leaving) }
        let token = UUID()
        loadToken = token
        cancelRecovery()
        wantsPlayback = autoplay
        seekPending = nil
        itemDurationKnown = false
        // A download whose file has gone missing plays from the web instead of failing.
        if episode.isDownloaded, let file = episode.localURL, !FileManager.default.fileExists(atPath: file.path) {
            AuxLog.warning("Download file missing for \(episode.title); streaming it")
            episode.localFileName = nil
        }

        current = episode
        nextInSeries = nil
        chapters = []
        adRanges = []
        repeatRanges = []
        currentTranscript = nil
        transcriptTrusted = false
        chapterArtwork = nil
        lastSkippedAd = nil
        adNotice = nil
        skippedAds = []
        lastStatTick = nil
        artwork = nil
        pausedAt = nil
        outroHandled = false
        endPauseTrim()
        tapAttached = false
        hasVideo = false
        duration = episode.duration
        rate = episode.podcast?.customSpeed ?? (episode.podcast?.isAudiobook == true ? bookRate : globalRate)
        // Reloading what's already on (a book in several files) keeps its place, even right at the end.
        if episode.isPlayed || (!reloading && PlaybackMath.isNearEnd(episode.position, duration: episode.duration)) {
            episode.isPlayed = false
            episode.position = 0
        }
        if let intro = episode.podcast?.skipIntro, intro > 0, episode.position < Double(intro) {
            episode.position = Double(intro)
        }
        if let start { episode.position = max(start, 0) }
        currentTime = episode.position
        if autoplay {
            episode.lastPlayedAt = .now
            episode.isNew = false
            episode.queueOrder = nil
            if episode.isArchived { Library.unarchive(episode) }
        }

        let artworkURL = episode.artwork
        let files = episode.bookFileURLs
        if files.count > 1 {
            // A book split across files plays as one stitched-together track, each file a chapter.
            player.replaceCurrentItem(with: nil)
            updateNowPlaying()
            Task {
                let stitched = await BookAssets.stitch(files)
                guard loadToken == token else { return }
                guard let book = stitched else {
                    giveUp(episode)
                    return
                }
                if book.duration > 0 {
                    itemDurationKnown = true
                    duration = book.duration
                    if abs(episode.duration - book.duration) > 2 { episode.duration = book.duration }
                }
                chapters = book.chapters
                self.start(AVPlayerItem(asset: book.asset), episode: episode, autoplay: autoplay, token: token, findChapters: false)
            }
        } else if let url = episode.streamURL {
            self.start(AVPlayerItem(url: url), episode: episode, autoplay: autoplay, token: token, findChapters: true)
        } else {
            // Nothing to play. Without this, the last episode's audio would carry on under this one's name.
            player.pause()
            player.replaceCurrentItem(with: nil)
            wantsPlayback = false
            isPlaying = false
            updateNowPlaying()
            UndoCenter.shared.notify("This episode has no audio that can be played.")
            return
        }

        Task {
            if let artworkURL, let image = await ImageCache.shared.image(artworkURL), loadToken == token, chapterArtwork == nil {
                artwork = Self.makeArtwork(image)
                updateNowPlaying()
            }
            if let color = await ImageCache.shared.tint(artworkURL), loadToken == token {
                tint = color
            }
            let colors = await ImageCache.shared.palette(artworkURL)
            if loadToken == token { palette = colors }
        }
    }

    func start(_ item: AVPlayerItem, episode: Episode, autoplay: Bool, token: UUID, findChapters: Bool) {
        item.preferredForwardBufferDuration = 60
        player.replaceCurrentItem(with: item)
        observeItem(item)
        player.defaultRate = rate
        applyEffects()
        updateSleepChapter()
        Task {
            let video = (try? await item.asset.loadTracks(withMediaType: .video)) ?? []
            if loadToken == token { hasVideo = !video.isEmpty }
        }
        if episode.position > 1 { movePlayer(to: episode.position) }
        if autoplay {
            configureSession()
            isPlaying = true
            player.play()
            confirmPlaying()
        }
        updateNowPlaying()

        guard findChapters else { return }
        let chaptersURL = episode.chaptersURL
        Task {
            if let loaded = try? await item.asset.load(.duration), loaded.isNumeric, loaded.seconds > 0, loadToken == token {
                duration = loaded.seconds
                itemDurationKnown = true
                if abs(episode.duration - loaded.seconds) > 2 { episode.duration = loaded.seconds }
                updateNowPlaying()
            }
        }
        Task {
            let found = await ChapterLoader.load(jsonURL: chaptersURL, asset: item.asset)
            guard loadToken == token else { return }
            chapters = found
            updateSleepChapter()
            // Times from a transcript are checked against the real length, so wait for it.
            if !itemDurationKnown, let loaded = try? await item.asset.load(.duration), loaded.isNumeric, loaded.seconds > 0 {
                guard loadToken == token else { return }
                duration = loaded.seconds
                itemDurationKnown = true
            }
            await loadTranscriptData(for: episode, token: token)
            if autoplay { Transcriber.shared.scheduleAutomatic() }
        }
    }

    /// Brings back the last unfinished episode, paused, so the mini player has it.
    func restoreLastEpisode() {
        var descriptor = FetchDescriptor<Episode>(predicate: #Predicate { $0.lastPlayedAt != nil && !$0.isPlayed },
                                                  sortBy: [SortDescriptor(\.lastPlayedAt, order: .reverse)])
        descriptor.fetchLimit = 10
        // One you closed Aux on during its last seconds is done; bring back the one before it.
        if let episode = (try? context.fetch(descriptor))?.first(where: { !finishIfNearEnd($0) }) {
            load(episode, autoplay: false)
            // Smart resume still knows how long you've been away after the app was closed.
            let saved = UserDefaults.standard.double(forKey: Self.pausedAtKey)
            if saved > 0 { pausedAt = Date(timeIntervalSince1970: saved) }
        }
    }

    /// After a restore, loads the last episode into the mini player if nothing is loaded yet.
    func restoreIfIdle() {
        if current == nil { restoreLastEpisode() }
    }

    func finishedCurrent() {
        guard let finished = current else { return }
        ListeningStats.shared.recordFinish(feedURL: finished.feedURL)
        finished.isPlayed = true
        finished.isNew = false
        finished.keepOutOfArchive = false
        finished.position = 0
        currentTime = 0
        try? context.save()

        if let book = finished.podcast, book.isAudiobook {
            nextInSeries = SeriesInfo.next(after: book, context: context)
        }
        if sleepTimer == .endOfEpisode || sleepTimer == .endOfChapter {
            wantsPlayback = false
            setSleepTimer(.off)
            return
        }
        if let next = queue().first ?? autoplayNext(after: finished) {
            load(next, autoplay: true)
        } else {
            wantsPlayback = false
        }
    }

    /// When Up Next is empty: the next episode of the same show, or the newest unplayed anywhere.
    private func autoplayNext(after finished: Episode) -> Episode? {
        guard let podcast = finished.podcast, !podcast.isAudiobook else { return nil }
        switch PlaybackSettings.autoplay {
        case "show":
            let candidates = podcast.episodes.filter { !$0.isPlayed && !$0.isArchived && $0.key != finished.key }
            if podcast.oldestFirst {
                return candidates.filter { $0.pubDate > finished.pubDate }.min { $0.pubDate < $1.pubDate }
            }
            return candidates.max { $0.pubDate < $1.pubDate }
        case "newest":
            let cutoff = Date().addingTimeInterval(-30 * 86_400)
            var descriptor = FetchDescriptor<Episode>(predicate: #Predicate { !$0.isPlayed && !$0.isArchived && $0.pubDate > cutoff },
                                                      sortBy: [SortDescriptor(\.pubDate, order: .reverse)])
            descriptor.fetchLimit = 40
            let recent = (try? context.fetch(descriptor)) ?? []
            return recent.first { $0.key != finished.key && $0.podcast?.isSubscribed == true }
        default:
            return nil
        }
    }

    /// Leaving an episode in its last seconds counts as finishing it. Only once you've moved on, though: pausing there
    /// has to pick up where you stopped.
    @discardableResult
    private func finishIfNearEnd(_ episode: Episode) -> Bool {
        guard !episode.isPlayed, PlaybackMath.isNearEnd(episode.position, duration: episode.duration) else { return false }
        episode.isPlayed = true
        episode.isNew = false
        episode.keepOutOfArchive = false
        episode.position = 0
        ListeningStats.shared.recordFinish(feedURL: episode.feedURL)
        return true
    }

    /// Notes the position now and writes to disk a couple of seconds later, so pausing never waits on a save.
    func savePosition(immediately: Bool = false) {
        // A finished episode stays at zero, even though the player is still sitting near its end.
        guard let current, player.currentItem != nil, !current.isPlayed else { return }
        let time = seekPending != nil ? currentTime : player.currentTime().seconds
        if time.isFinite, time > 0 { current.position = time }
        saveTask?.cancel()
        if immediately {
            try? context.save()
            return
        }
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self else { return }
            try? self.context.save()
        }
    }

    func appDidEnterBackground() {
        savePosition(immediately: true)
    }
}
