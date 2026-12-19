import AVFoundation
import MediaPlayer
import Observation
import SwiftUI
import UIKit

/// Result of one trip to the background with audio playing.
struct BackgroundVerdict {
    enum Outcome { case passed, stopped, partial, tooShort }
    let outcome: Outcome
    let secondsAway: Double
    let secondsPlayed: Double
    let expected: Double

    var title: String {
        switch outcome {
        case .passed: "Background playback works"
        case .stopped: "Audio stopped in the background"
        case .partial: "Audio stopped partway"
        case .tooShort: "Stay away longer"
        }
    }

    var detail: String {
        let away = Int(secondsAway.rounded()), played = Int(secondsPlayed.rounded()), want = Int(expected.rounded())
        switch outcome {
        case .passed: return "Away \(away)s, played \(played)s of the \(want)s expected."
        case .stopped: return "Away \(away)s, but only \(played)s of audio played."
        case .partial: return "Away \(away)s, played \(played)s of the \(want)s expected."
        case .tooShort: return "You were away \(away)s. Lock the phone for at least 30 seconds."
        }
    }
}

@MainActor
@Observable
final class PlayerEngine {
    private(set) var episode: Episode?
    private(set) var showTitle = ""
    private(set) var artworkURL: URL?
    private(set) var isPlaying = false
    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    private(set) var rate: Float = 1.0
    private(set) var verdict: BackgroundVerdict?
    private(set) var log: [String] = []

    static let speeds: [Float] = [1.0, 1.2, 1.5, 2.0]

    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var statusObservation: NSKeyValueObservation?
    @ObservationIgnored private var itemObservation: NSKeyValueObservation?
    @ObservationIgnored private var tokens: [NSObjectProtocol] = []
    @ObservationIgnored private var artwork: MPMediaItemArtwork?
    @ObservationIgnored private var backgroundMark: (wall: Date, media: Double, playing: Bool)?
    @ObservationIgnored private var sessionConfigured = false

    init() {
        player.automaticallyWaitsToMinimizeStalling = true
        configureRemoteCommands()
        observePlayer()
        observeSession()
        note("Engine ready. Process: \(ProcessInfo.processInfo.processName)")
    }

    // MARK: Playback

    func play(_ episode: Episode, show: String, showArtwork: URL?) {
        configureSessionIfNeeded()
        self.episode = episode
        showTitle = show
        artworkURL = episode.artworkURL ?? showArtwork
        duration = episode.duration ?? 0
        currentTime = 0
        verdict = nil
        artwork = nil

        let item = AVPlayerItem(url: episode.audioURL)
        itemObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            let status = item.status
            let error = item.error?.localizedDescription
            Task { @MainActor in self?.itemStatusChanged(status, error: error) }
        }
        player.replaceCurrentItem(with: item)
        player.defaultRate = rate
        player.play()
        note("Play: \(episode.title)")
        updateNowPlaying()
        loadArtwork()

        Task {
            if let loaded = try? await item.asset.load(.duration), loaded.isNumeric, loaded.seconds > 0 {
                duration = loaded.seconds
                updateNowPlaying()
            }
        }
    }

    func togglePlayPause() {
        isPlaying ? pause() : resume()
    }

    func resume() {
        guard player.currentItem != nil else { return }
        configureSessionIfNeeded()
        player.play()
    }

    func pause() {
        player.pause()
    }

    func skip(by seconds: Double) {
        seek(to: currentTime + seconds)
    }

    func seek(to seconds: Double) {
        let upper = duration > 0 ? duration : .greatestFiniteMagnitude
        let target = min(max(seconds, 0), upper)
        currentTime = target
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600)) { [weak self] _ in
            Task { @MainActor in self?.updateNowPlaying() }
        }
    }

    func cycleSpeed() {
        let index = Self.speeds.firstIndex(of: rate) ?? 0
        setRate(Self.speeds[(index + 1) % Self.speeds.count])
    }

    func setRate(_ newRate: Float) {
        rate = newRate
        player.defaultRate = newRate
        if isPlaying { player.rate = newRate }
        updateNowPlaying()
    }

    // MARK: Background check

    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .background:
            backgroundMark = (Date(), player.currentTime().seconds, isPlaying)
            note("Entered background (playing: \(isPlaying ? "yes" : "no"))")
        case .active:
            guard let mark = backgroundMark else { return }
            backgroundMark = nil
            let away = Date().timeIntervalSince(mark.wall)
            let played = player.currentTime().seconds - mark.media
            note("Back in foreground after \(Int(away))s, \(Int(played))s of audio played")
            guard mark.playing else { return }
            let expected = away * Double(rate)
            let outcome: BackgroundVerdict.Outcome
            if away < 20 {
                outcome = .tooShort
            } else if played >= expected * 0.8 {
                outcome = .passed
            } else if played < 3 {
                outcome = .stopped
            } else {
                outcome = .partial
            }
            verdict = BackgroundVerdict(outcome: outcome, secondsAway: away, secondsPlayed: played, expected: expected)
        default:
            break
        }
    }

    // MARK: Audio session

    private func configureSessionIfNeeded() {
        let session = AVAudioSession.sharedInstance()
        do {
            if !sessionConfigured {
                try session.setCategory(.playback, mode: .spokenAudio, policy: .longFormAudio)
                sessionConfigured = true
                note("Session: playback, spokenAudio, longFormAudio")
            }
            try session.setActive(true)
        } catch {
            note("Session error: \(error.localizedDescription)")
        }
    }

    private func observeSession() {
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()

        tokens.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: .main) { [weak self] note in
            let typeRaw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let optionsRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            MainActor.assumeIsolated { self?.handleInterruption(typeRaw: typeRaw, optionsRaw: optionsRaw) }
        })

        tokens.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: .main) { [weak self] note in
            let reasonRaw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            MainActor.assumeIsolated {
                guard let self, let reasonRaw, let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw) else { return }
                if reason == .oldDeviceUnavailable {
                    self.pause()
                    self.note("Headphones disconnected, paused")
                }
            }
        })

        tokens.append(center.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.note("Episode finished") }
        })
    }

    private func handleInterruption(typeRaw: UInt?, optionsRaw: UInt) {
        guard let typeRaw, let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else { return }
        switch type {
        case .began:
            note("Interruption began")
        case .ended:
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw)
            note("Interruption ended (resume: \(options.contains(.shouldResume) ? "yes" : "no"))")
            if options.contains(.shouldResume) { resume() }
        @unknown default:
            break
        }
    }

    // MARK: Player observation

    private func observePlayer() {
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, time.isNumeric else { return }
                self.currentTime = time.seconds
            }
        }

        statusObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] player, _ in
            let status = player.timeControlStatus
            let reason = player.reasonForWaitingToPlay?.rawValue
            Task { @MainActor in self?.timeControlChanged(status, waitingReason: reason) }
        }
    }

    private func timeControlChanged(_ status: AVPlayer.TimeControlStatus, waitingReason: String?) {
        let playing = status != .paused
        let phase = UIApplication.shared.applicationState
        let where_ = phase == .active ? "foreground" : "background"
        switch status {
        case .paused: note("Player paused (\(where_))")
        case .playing: note("Player playing (\(where_))")
        case .waitingToPlayAtSpecifiedRate: note("Player buffering: \(waitingReason ?? "unknown")")
        @unknown default: break
        }
        if playing != isPlaying {
            isPlaying = playing
            updateNowPlaying()
        }
    }

    private func itemStatusChanged(_ status: AVPlayerItem.Status, error: String?) {
        switch status {
        case .readyToPlay: note("Stream ready")
        case .failed: note("Stream failed: \(error ?? "unknown error")")
        default: break
        }
    }

    // MARK: Lock screen and Control Center

    private func configureRemoteCommands() {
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

        center.skipBackwardCommand.preferredIntervals = [15]
        center.skipBackwardCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated {
                self?.skip(by: -15)
                self?.note("Remote: back 15")
            }
            return .success
        }
        center.skipForwardCommand.preferredIntervals = [30]
        center.skipForwardCommand.addTarget { [weak self] _ in
            MainActor.assumeIsolated {
                self?.skip(by: 30)
                self?.note("Remote: forward 30")
            }
            return .success
        }

        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            MainActor.assumeIsolated {
                self?.seek(to: position)
                self?.note("Remote: scrub to \(Int(position))s")
            }
            return .success
        }

        center.changePlaybackRateCommand.supportedPlaybackRates = Self.speeds.map { NSNumber(value: $0) }
        center.changePlaybackRateCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackRateCommandEvent else { return .commandFailed }
            let newRate = event.playbackRate
            MainActor.assumeIsolated { self?.setRate(newRate) }
            return .success
        }

        // Podcasts use skip buttons, not track skipping.
        center.nextTrackCommand.isEnabled = false
        center.previousTrackCommand.isEnabled = false
    }

    private func updateNowPlaying() {
        guard let episode else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: episode.title,
            MPMediaItemPropertyArtist: showTitle,
            MPMediaItemPropertyAlbumTitle: showTitle,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(rate) : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(rate),
        ]
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func loadArtwork() {
        guard let url = artworkURL else { return }
        let episodeID = episode?.id
        Task {
            guard let result = try? await URLSession.shared.data(from: url),
                  let image = UIImage(data: result.0),
                  episode?.id == episodeID else { return }
            artwork = Self.makeArtwork(image)
            updateNowPlaying()
        }
    }

    /// Built outside the main actor: the system calls this handler on a background queue.
    nonisolated private static func makeArtwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }

    // MARK: Log

    func note(_ message: String) {
        let stamp = Date().formatted(date: .omitted, time: .standard)
        log.insert("\(stamp)  \(message)", at: 0)
        if log.count > 80 { log.removeLast(log.count - 80) }
    }
}
