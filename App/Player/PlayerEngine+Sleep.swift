import CoreMotion
import Foundation
import UIKit

/// The sleep timer, its fade, and shaking to extend it.
extension PlayerEngine {
    func setSleepTimer(_ timer: SleepTimer) {
        sleepTimer = timer
        restoreVolume()
        updateSleepChapter()
        updateShakeWatch()
        ActivityKeeper.shared.sleepChanged(self)
    }

    /// Pushes the stop back, from a shake, the Live Activity or the watch.
    func extendSleepTimer(minutes: Int) {
        let base = max(secondsUntilSleep ?? 0, 0)
        setSleepTimer(.at(Date().addingTimeInterval(base + Double(minutes) * 60)))
    }

    func setSleepTimer(minutes: Int) {
        setSleepTimer(.at(Date().addingTimeInterval(Double(minutes) * 60)))
    }

    /// Where End of Chapter will stop. Worked out when the timer is set or you seek, so crossing into
    /// the next chapter can't move the goal.
    func updateSleepChapter() {
        sleepChapterEnd = sleepTimer == .endOfChapter
            ? PlaybackMath.chapterEnd(after: currentTime, starts: chapters.map(\.start), duration: duration) : nil
    }

    /// Seconds until the sleep timer stops playback, when it can be known.
    var secondsUntilSleep: Double? {
        switch sleepTimer {
        case .off: return nil
        case .at(let date): return date.timeIntervalSinceNow
        case .endOfEpisode: return duration > 0 ? (duration - currentTime) / Double(max(rate, 0.5)) : nil
        case .endOfChapter:
            guard let end = sleepChapterEnd else { return nil }
            return max(end - currentTime, 0) / Double(max(rate, 0.5))
        }
    }

    func restoreVolume() {
        if fading {
            fading = false
            player.volume = 1
        }
    }

    /// While a sleep timer runs, a firm shake adds five minutes.
    private func updateShakeWatch() {
        let wanted = sleepTimer != .off && PlaybackSettings.sleepShake && motion.isAccelerometerAvailable
        if wanted, !motion.isAccelerometerActive {
            motion.accelerometerUpdateInterval = 1.0 / 20
            motion.startAccelerometerUpdates(to: .main) { [weak self] data, _ in
                guard let data else { return }
                let a = data.acceleration
                let force = (a.x * a.x + a.y * a.y + a.z * a.z).squareRoot()
                MainActor.assumeIsolated { self?.sensed(force) }
            }
        } else if !wanted, motion.isAccelerometerActive {
            motion.stopAccelerometerUpdates()
        }
    }

    private func sensed(_ force: Double) {
        guard force > 2.4 else { return }
        let now = Date()
        shakeHits = now.timeIntervalSince(lastShake) < 0.8 ? shakeHits + 1 : 1
        lastShake = now
        guard shakeHits >= 2 else { return }
        shakeHits = 0
        extendSleepTimer(minutes: 5)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
}
