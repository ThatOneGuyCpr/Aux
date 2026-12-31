import AVFoundation
import Foundation

/// Trim silence and volume boost.
extension PlayerEngine {
    /// Trim silence and boost for what's playing: the show's own when it has them, else app-wide.
    var effectiveEffects: EffectsState.Values {
        if let podcast = current?.podcast, podcast.effectsOverride {
            return EffectsState.Values(boost: podcast.volumeBoost, trimLevel: podcast.trimLevel)
        }
        return EffectsState.Values(boost: PlaybackSettings.volumeBoost, trimLevel: PlaybackSettings.trimLevel)
    }

    /// Call after any effects setting changes.
    func applyEffects() {
        let values = effectiveEffects
        effects.update(values)
        if values.trimLevel == 0 { endPauseTrim() }
        if (values.boost || values.trimLevel > 0), !tapAttached, let item = player.currentItem {
            attachTap(to: item)
        }
    }

    private func attachTap(to item: AVPlayerItem) {
        tapAttached = true
        let state = effects
        let token = loadToken
        Task {
            let attached = await AudioTap.attach(to: item, state: state) { [weak self] silent in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { self?.pauseDetected(silent) }
                }
            }
            if !attached, loadToken == token { tapAttached = false }
        }
    }

    private func pauseDetected(_ silent: Bool) {
        let level = min(max(effectiveEffects.trimLevel, 0), 3)
        if silent {
            // A late notice from the audio tap must not restart a player that was just paused.
            guard isPlaying, player.rate > 0, level > 0, pauseStarted == nil else { return }
            pauseMultiplier = EffectsState.pauseSpeed[level]
            pauseStarted = Date()
            trimmingPause = true
            player.rate = min(rate * pauseMultiplier, 4)
        } else {
            endPauseTrim()
        }
    }

    func endPauseTrim() {
        guard let started = pauseStarted else { return }
        pauseStarted = nil
        trimmingPause = false
        if player.rate > 0 { player.rate = rate }
        // Wall time spent in the pause at the faster speed, against the time it would have taken.
        let saved = Date().timeIntervalSince(started) * Double(pauseMultiplier - 1)
        UserDefaults.standard.set(PlaybackSettings.timeSaved + saved, forKey: PlaybackSettings.timeSavedKey)
        ListeningStats.shared.addSilence(saved)
    }
}
