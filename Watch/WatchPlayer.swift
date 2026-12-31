import AVFoundation
import MediaPlayer
import Observation

/// Plays an episode stored on the watch, through headphones paired with it.
@MainActor
@Observable
final class WatchPlayer {
    private(set) var item: WidgetSnapshot.Item?
    private(set) var playing = false
    private(set) var position = 0.0
    private(set) var problem: String?
    var rate = 1.0 {
        didSet { if playing { player.rate = Float(rate) } }
    }

    @ObservationIgnored var onProgress: ((WatchProgress) -> Void)?
    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private var ticker: Any?
    @ObservationIgnored private var ended: NSObjectProtocol?
    @ObservationIgnored private var listened = 0.0
    @ObservationIgnored private var lastReport = Date()

    init() {
        ticker = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 1, preferredTimescale: 10), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time.seconds) }
        }
        ended = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.finished() }
        }
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.resume() }; return .success }
        center.pauseCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.pause() }; return .success }
        center.skipForwardCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.seek(by: 30) }; return .success }
        center.skipBackwardCommand.addTarget { [weak self] _ in MainActor.assumeIsolated { self?.seek(by: -15) }; return .success }
    }

    func play(_ episode: WatchModel.StoredEpisode) {
        if item != nil { report(played: false) }
        item = episode.item
        position = episode.item.position
        problem = nil
        player.replaceCurrentItem(with: AVPlayerItem(url: WatchModel.audioFolder.appendingPathComponent(episode.file)))
        player.seek(to: CMTime(seconds: position, preferredTimescale: 600))
        resume()
    }

    func toggle() { playing ? pause() : resume() }

    func resume() {
        guard item != nil else { return }
        Task {
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .spokenAudio, policy: .longFormAudio)
                // Asks which headphones to use when none are connected.
                guard try await session.activate() else { return }
                player.playImmediately(atRate: Float(rate))
                playing = true
                problem = nil
                showNowPlaying()
            } catch {
                problem = "Connect headphones to your watch first."
            }
        }
    }

    func pause() {
        player.pause()
        playing = false
        report(played: false)
        showNowPlaying()
    }

    func stop() {
        guard item != nil else { return }
        if playing { player.pause() }
        report(played: false)
        playing = false
        item = nil
        player.replaceCurrentItem(with: nil)
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
    }

    func seek(by seconds: Double) {
        guard let item else { return }
        position = min(max(position + seconds, 0), max(item.duration - 1, 0))
        player.seek(to: CMTime(seconds: position, preferredTimescale: 600))
        showNowPlaying()
    }

    private func tick(_ seconds: Double) {
        guard playing, seconds.isFinite else { return }
        if seconds > position, seconds - position < 5 { listened += seconds - position }
        position = seconds
        if Date().timeIntervalSince(lastReport) > 60 { report(played: false) }
    }

    private func finished() {
        report(played: true)
        playing = false
        item = nil
        player.replaceCurrentItem(with: nil)
    }

    private func report(played: Bool) {
        guard let item else { return }
        lastReport = .now
        onProgress?(WatchProgress(key: item.key, position: position, played: played, at: .now, listened: listened / max(rate, 0.5)))
        listened = 0
    }

    private func showNowPlaying() {
        guard let item else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: item.title, MPMediaItemPropertyArtist: item.show, MPMediaItemPropertyPlaybackDuration: item.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position, MPNowPlayingInfoPropertyPlaybackRate: playing ? rate : 0,
        ]
    }
}
