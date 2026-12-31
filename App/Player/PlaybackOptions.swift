import Foundation

enum SleepTimer: Equatable {
    case off
    case at(Date)
    case endOfEpisode
    case endOfChapter
}

/// Playback settings that live outside the engine's own state.
enum PlaybackSettings {
    static let trimKey = "aux.trimLevel"
    static let boostKey = "aux.volumeBoost"
    static let skipAdChaptersKey = "aux.skipAdChapters"
    static let autoplayKey = "aux.autoplay"
    static let remoteNextKey = "aux.remoteNext"
    static let remotePreviousKey = "aux.remotePrevious"
    static let sleepFadeKey = "aux.sleepFade"
    static let sleepShakeKey = "aux.sleepShake"
    static let timeSavedKey = "aux.timeSavedSilence"

    static var trimLevel: Int { UserDefaults.standard.integer(forKey: trimKey) }
    static var volumeBoost: Bool { UserDefaults.standard.bool(forKey: boostKey) }
    static var skipAdChapters: Bool { UserDefaults.standard.bool(forKey: skipAdChaptersKey) }
    static var autoplay: String { UserDefaults.standard.string(forKey: autoplayKey) ?? "show" }
    static var remoteNext: String { UserDefaults.standard.string(forKey: remoteNextKey) ?? "skip" }
    static var remotePrevious: String { UserDefaults.standard.string(forKey: remotePreviousKey) ?? "skip" }
    static var sleepFade: Bool { UserDefaults.standard.object(forKey: sleepFadeKey) as? Bool ?? true }
    static var sleepShake: Bool { UserDefaults.standard.object(forKey: sleepShakeKey) as? Bool ?? true }
    static var timeSaved: Double { UserDefaults.standard.double(forKey: timeSavedKey) }

    static let trimLabels = ["Off", "Mild", "Medium", "Maximum"]

    /// Chapter titles that are almost always ads.
    static func looksLikeAd(_ title: String) -> Bool {
        title.range(of: "\\b(ad|ads|ad break|advert|advertisement|sponsor|sponsors|sponsored|promo|commercial)\\b",
                    options: [.regularExpression, .caseInsensitive]) != nil
    }
}
