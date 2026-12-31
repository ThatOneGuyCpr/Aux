import MediaPlayer
import UIKit

/// The lock screen, Control Center and headphone buttons.
extension PlayerEngine {
    func configureRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.resume() }
            return .success
        }
        center.pauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.pause() }
            return .success
        }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.togglePlayPause() }
            return .success
        }
        center.skipBackwardCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.skipBack() }
            return .success
        }
        center.skipForwardCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.skipForward() }
            return .success
        }
        applySkipSettings()
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            MainActor.assumeIsolated { self?.seek(to: position) }
            return .success
        }
        center.changePlaybackRateCommand.supportedPlaybackRates = Self.speeds.map { NSNumber(value: $0) }
        center.changePlaybackRateCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackRateCommandEvent else { return .commandFailed }
            let newRate = event.playbackRate
            MainActor.assumeIsolated { self?.setRate(newRate) }
            return .success
        }
        center.nextTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.remoteNext() }
            return .success
        }
        center.previousTrackCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated { self?.remotePrevious() }
            return .success
        }
        applyRemoteSettings()
    }

    func updateNowPlaying() {
        // Whatever changes here also changes the widgets, and when a chapter-end sleep timer will run out.
        WidgetFeed.shared.changed(soon: true)
        if sleepTimer != .off { ActivityKeeper.shared.sleepChanged(self) }
        guard let current else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: current.title,
            MPMediaItemPropertyArtist: current.showTitle,
            MPMediaItemPropertyAlbumTitle: current.showTitle,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(rate) : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(rate),
        ]
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    /// Built outside the main actor: the system calls this handler on a background queue.
    nonisolated static func makeArtwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    /// Called when skip lengths change in Settings, so the lock screen buttons match.
    func applySkipSettings() {
        let center = MPRemoteCommandCenter.shared()
        center.skipBackwardCommand.preferredIntervals = [NSNumber(value: skipBackSeconds)]
        center.skipForwardCommand.preferredIntervals = [NSNumber(value: skipForwardSeconds)]
    }

    /// Headphone double and triple presses arrive as next and previous track. Left on Skip,
    /// those commands stay off and the lock screen keeps its skip buttons.
    func applyRemoteSettings() {
        let center = MPRemoteCommandCenter.shared()
        center.nextTrackCommand.isEnabled = PlaybackSettings.remoteNext != "skip"
        center.previousTrackCommand.isEnabled = PlaybackSettings.remotePrevious != "skip"
    }

    private func remoteNext() {
        switch PlaybackSettings.remoteNext {
        case "chapter":
            chapters.isEmpty ? skipForward() : nextChapter()
        case "upNext":
            if let next = queue().first { load(next, autoplay: true) } else { skipForward() }
        default:
            skipForward()
        }
    }

    private func remotePrevious() {
        switch PlaybackSettings.remotePrevious {
        case "chapter":
            chapters.isEmpty ? skipBack() : previousChapter()
        case "restart":
            seek(to: 0)
        default:
            skipBack()
        }
    }
}
