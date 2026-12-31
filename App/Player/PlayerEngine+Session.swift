import AVFoundation
import Foundation

/// Calls, headphones, and streams that drop.
extension PlayerEngine {
    func configureSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            if !sessionConfigured {
                try session.setCategory(.playback, mode: .spokenAudio, policy: .longFormAudio)
                sessionConfigured = true
            }
            // Activating is a slow round trip to the audio server; once is enough until something takes it away.
            if !sessionActive {
                try session.setActive(true)
                sessionActive = true
            }
        } catch {
            AuxLog.error("Audio session", error)
        }
    }

    func observeSession() {
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()

        tokens.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: .main) { [weak self] note in
            let typeRaw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optionsRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            MainActor.assumeIsolated {
                guard let self, let typeRaw, let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
                switch type {
                case .began:
                    self.sessionActive = false
                    self.interruptedWhilePlaying = self.wantsPlayback
                    self.savePosition()
                case .ended:
                    // iOS offers to resume even if you'd paused before the call, so only do it when you were
                    // listening, and haven't paused since.
                    let wasPlaying = self.interruptedWhilePlaying && self.wantsPlayback
                    self.interruptedWhilePlaying = false
                    if wasPlaying, AVAudioSession.InterruptionOptions(rawValue: optionsRaw).contains(.shouldResume) { self.resume() }
                @unknown default:
                    break
                }
            }
        })

        // Rare, but when iOS restarts its audio system every player goes silent until it's set up again.
        tokens.append(center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                AuxLog.warning("iOS restarted its audio system")
                self.sessionConfigured = false
                self.sessionActive = false
                self.reopenItem()
            }
        })

        tokens.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: .main) { [weak self] note in
            let reasonRaw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            MainActor.assumeIsolated {
                guard let reasonRaw, AVAudioSession.RouteChangeReason(rawValue: reasonRaw) == .oldDeviceUnavailable else { return }
                self?.pause()
            }
        })

        tokens.append(center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            MainActor.assumeIsolated {
                guard let self, item === self.player.currentItem else { return }
                // A server that hangs up early looks like the end of the episode. Pick it back up instead.
                if self.itemDurationKnown, let current = self.current, !current.isDownloaded, !current.isBook,
                   self.duration > 120, self.currentTime < self.duration - 20, self.recoveryTries < 3 {
                    self.scheduleRecovery("the server stopped sending early")
                    return
                }
                self.finishedCurrent()
            }
        })

        // Problems worth keeping in the diagnostics log.
        tokens.append(center.addObserver(forName: AVPlayerItem.playbackStalledNotification, object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            MainActor.assumeIsolated {
                guard let self, item === self.player.currentItem, let episode = self.current else { return }
                AuxLog.warning("Playback stalled at \(formatClock(self.currentTime)) in \(episode.title) (\(episode.isDownloaded ? "downloaded" : "streaming"))")
            }
        })
        tokens.append(center.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            let reason = (note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription ?? "unknown error"
            MainActor.assumeIsolated {
                guard let self, item === self.player.currentItem else { return }
                self.scheduleRecovery(reason)
            }
        })
        tokens.append(center.addObserver(forName: AVPlayerItem.newErrorLogEntryNotification, object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            let entry = item?.errorLog()?.events.last
            let text = entry.map { "\($0.errorStatusCode) \($0.errorComment ?? "")" } ?? "unknown"
            MainActor.assumeIsolated {
                guard let self, item === self.player.currentItem, let episode = self.current else { return }
                AuxLog.warning("Stream error in \(episode.title): \(text)")
            }
        })
    }

    /// Tries again from the same spot after a stream dies, waiting a little longer each time.
    private func scheduleRecovery(_ reason: String) {
        guard wantsPlayback, recoveryTask == nil, let episode = current else { return }
        AuxLog.warning("Lost \(episode.title) at \(formatClock(currentTime)): \(reason)")
        let waits: [Double] = [1, 3, 8, 20, 45]
        guard !episode.isBook, !episode.isDownloaded, recoveryTries < waits.count else {
            giveUp(episode)
            return
        }
        let wait = waits[recoveryTries]
        recoveryTries += 1
        reconnecting = true
        let token = loadToken
        recoveryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled, let self else { return }
            self.recoveryTask = nil
            guard self.loadToken == token, self.wantsPlayback else {
                self.reconnecting = false
                return
            }
            self.reopenItem()
        }
    }

    func cancelRecovery() {
        recoveryTask?.cancel()
        recoveryTask = nil
        recoveryTries = 0
        if reconnecting { reconnecting = false }
    }

    func giveUp(_ episode: Episode) {
        cancelRecovery()
        wantsPlayback = false
        isPlaying = false
        updateNowPlaying()
        UndoCenter.shared.notify(episode.isDownloaded ? "This download won't play. Remove it and download it again."
                                                      : "Couldn't play this episode. Check your connection and try again.")
    }

    /// Loads the same episode's audio again at the same spot, leaving chapters, ads and colors alone.
    func reopenItem() {
        guard let current, let url = current.streamURL else { return }
        guard current.bookFileURLs.count < 2 else {
            load(current, autoplay: wantsPlayback)
            return
        }
        let item = AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = 60
        endPauseTrim()
        tapAttached = false
        player.replaceCurrentItem(with: item)
        observeItem(item)
        player.defaultRate = rate
        applyEffects()
        movePlayer(to: currentTime)
        if wantsPlayback {
            configureSession()
            isPlaying = true
            player.play()
        }
        updateNowPlaying()
    }

    func observeItem(_ item: AVPlayerItem) {
        itemObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            let reason = item.error?.localizedDescription ?? "unknown error"
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.player.currentItem === item else { return }
                    self.scheduleRecovery(reason)
                }
            }
        }
    }
}
