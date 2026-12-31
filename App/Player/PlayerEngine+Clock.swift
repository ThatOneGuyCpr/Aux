import AVFoundation
import Foundation

/// What happens twice a second while something plays.
extension PlayerEngine {
    func observePlayer() {
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time) }
        }

        // Reads the player's state at the moment it's handled, so a late notice can't flip the button back.
        statusObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            let reconcile: () -> Void = {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let playing = self.player.timeControlStatus != .paused
                    guard self.isPlaying != playing else { return }
                    self.isPlaying = playing
                    if !playing { self.pausedAt = self.pausedAt ?? .now }
                    self.updateNowPlaying()
                }
            }
            if Thread.isMainThread { reconcile() } else { DispatchQueue.main.async(execute: reconcile) }
        }
    }

    private func tick(_ time: CMTime) {
        guard time.isNumeric, let item = player.currentItem else { return }
        if let since = seekPending {
            // Still on the way to where you asked. If the finish is never reported, stop waiting after a few seconds.
            guard item.status == .readyToPlay, Date().timeIntervalSince(since) > 4 else { return }
            seekPending = nil
        }
        if recoveryTask == nil, recoveryTries > 0 || reconnecting, isPlaying, time.seconds > currentTime + 0.1 {
            recoveryTries = 0
            reconnecting = false
        }
        currentTime = time.seconds
        ticks += 1
        updateChapterArtwork()
        recordListening(at: time.seconds)
        // Ads: skip on their own when the show is set to, once per ad (seek back to hear one).
        if isPlaying, adMode == .auto, let ad = currentAd, !skippedAds.contains(ad.id) {
            skippedAds.insert(ad.id)
            let length = ad.end - currentTime
            ListeningStats.shared.addAdSkip(length)
            seek(to: ad.end)
            let seconds = Int(length.rounded())
            lastSkippedAd = ad
            showAdNotice(seconds < 90 ? "Skipped a \(seconds)-second ad" : "Skipped a \(seconds / 60)-minute ad")
        }
        if ticks % 20 == 0, isPlaying {
            current?.position = currentTime
        }
        if case .at(let deadline) = sleepTimer, Date() >= deadline {
            pause()
            setSleepTimer(.off)
        }
        // The last chapter runs to the end, where the episode finishes the usual way.
        if sleepTimer == .endOfChapter, isPlaying, let end = sleepChapterEnd, end < duration - 1, currentTime >= end - 0.2 {
            pause()
            setSleepTimer(.off)
            return
        }
        // Fade out over the last 30 seconds before the sleep timer stops, and back up if that moves away.
        if PlaybackSettings.sleepFade, isPlaying, let left = secondsUntilSleep, left < 30 {
            fading = true
            player.volume = Float(max(left / 30, 0.05))
        } else {
            restoreVolume()
        }
        // Skipped chapters: jump to the next chapter you haven't skipped.
        if isPlaying, !outroHandled, let episode = current, let chapter = currentChapter, isSkipped(chapter, in: episode) {
            if let next = chapters.first(where: { $0.start > chapter.start && !isSkipped($0, in: episode) }) {
                seek(to: next.start)
            } else {
                // Everything left is skipped: the episode is done.
                outroHandled = true
                player.pause()
                finishedCurrent()
            }
        }
        // Skip outro: treat the episode as finished once the outro starts.
        if !outroHandled, isPlaying, let outro = current?.podcast?.skipOutro, outro > 0,
           duration > Double(outro) + 60, currentTime >= duration - Double(outro) {
            outroHandled = true
            player.pause()
            finishedCurrent()
        }
    }

    private func recordListening(at position: Double) {
        let now = Date()
        if isPlaying, let last = lastStatTick, let episode = current {
            let wall = now.timeIntervalSince(last)
            let content = position - lastStatPosition
            if wall > 0, wall < 3, content > 0, content < 10 {
                ListeningStats.shared.add(wall: wall, content: content, rate: Double(rate),
                                          feedURL: episode.feedURL, showTitle: episode.showTitle)
            }
        }
        lastStatTick = isPlaying ? now : nil
        lastStatPosition = position
    }
}
