import SwiftUI

struct PlaybackSettingsView: View {
    @Environment(PlayerEngine.self) private var engine
    @AppStorage(PlayerEngine.skipBackKey) private var skipBack = 15
    @AppStorage(PlayerEngine.skipForwardKey) private var skipForward = 30
    @AppStorage(PlayerEngine.smartResumeKey) private var smartResume = true
    @AppStorage(PlaybackSettings.trimKey) private var trimLevel = 0
    @AppStorage(PlaybackSettings.boostKey) private var volumeBoost = false
    @AppStorage(PlaybackSettings.skipAdChaptersKey) private var skipAdChapters = false
    @AppStorage(PlaybackSettings.autoplayKey) private var autoplay = "show"
    @AppStorage(PlaybackSettings.remoteNextKey) private var remoteNext = "skip"
    @AppStorage(PlaybackSettings.remotePreviousKey) private var remotePrevious = "skip"
    @AppStorage(PlaybackSettings.sleepFadeKey) private var sleepFade = true
    @AppStorage(PlaybackSettings.sleepShakeKey) private var sleepShake = true

    var body: some View {
        Form {
            Section {
                Picker("Trim Silence", selection: $trimLevel) {
                    ForEach(0..<4) { Text(PlaybackSettings.trimLabels[$0]).tag($0) }
                }
                Toggle("Volume Boost", isOn: $volumeBoost)
                if PlaybackSettings.timeSaved >= 60 {
                    LabeledContent("Time Saved by Trimming", value: formatLength(PlaybackSettings.timeSaved))
                }
            } header: {
                Text("Effects")
            } footer: {
                Text("Trim Silence speeds through pauses; higher levels catch shorter ones. Volume Boost lifts quiet voices and holds back loud ones. Each show can have its own effects in Show Settings, and Now Playing's ••• menu changes them on the spot. Effects don't apply while AirPlaying.")
            }

            Section {
                Picker("Skip Back", selection: $skipBack) {
                    ForEach(PlayerEngine.skipChoices, id: \.self) { Text("\($0) seconds").tag($0) }
                }
                Picker("Skip Forward", selection: $skipForward) {
                    ForEach(PlayerEngine.skipChoices, id: \.self) { Text("\($0) seconds").tag($0) }
                }
                Toggle("Smart Resume", isOn: $smartResume)
            } header: {
                Text("Skipping")
            } footer: {
                Text("Smart Resume rewinds 3 to 20 seconds when you come back after a pause, depending on how long you were away.")
            }

            Section {
                Toggle("Skip Ad Chapters", isOn: $skipAdChapters)
            } footer: {
                Text("Skips chapters a show has labeled as an ad, sponsor or promo. To skip any chapter, tap its circle in Now Playing's chapter list.")
            }

            Section {
                Picker("When Up Next Ends", selection: $autoplay) {
                    Text("Stop").tag("off")
                    Text("Play Same Show").tag("show")
                    Text("Play Newest Unplayed").tag("newest")
                }
            } header: {
                Text("Autoplay")
            } footer: {
                Text("Same Show plays its next unplayed episode: the next newer one for shows set to oldest first, otherwise the newest.")
            }

            Section {
                Picker("Double Press", selection: $remoteNext) {
                    Text("Skip Forward").tag("skip")
                    Text("Next Chapter").tag("chapter")
                    Text("Next in Up Next").tag("upNext")
                }
                Picker("Triple Press", selection: $remotePrevious) {
                    Text("Skip Back").tag("skip")
                    Text("Previous Chapter").tag("chapter")
                    Text("Restart Episode").tag("restart")
                }
            } header: {
                Text("Headphone Buttons")
            } footer: {
                Text("For AirPods and wired headphones. Chapter options fall back to skipping when an episode has no chapters. If the lock screen swaps its skip buttons for track buttons after changing these, set both back to Skip.")
            }

            Section {
                Toggle("Fade Out", isOn: $sleepFade)
                Toggle("Shake to Add 5 Minutes", isOn: $sleepShake)
            } header: {
                Text("Sleep Timer")
            } footer: {
                Text("Fade Out lowers the volume over the last 30 seconds. Shaking works while a timer is running and Aux is playing.")
            }
        }
        .navigationTitle("Playback")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: skipBack) { engine.applySkipSettings() }
        .onChange(of: skipForward) { engine.applySkipSettings() }
        .onChange(of: trimLevel) { engine.applyEffects() }
        .onChange(of: volumeBoost) { engine.applyEffects() }
        .onChange(of: remoteNext) { engine.applyRemoteSettings() }
        .onChange(of: remotePrevious) { engine.applyRemoteSettings() }
    }
}

/// Quick effects controls from Now Playing.
struct EffectsSheet: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss
    @AppStorage(PlaybackSettings.trimKey) private var globalTrim = 0
    @AppStorage(PlaybackSettings.boostKey) private var globalBoost = false

    private var podcast: Podcast? { engine.current?.podcast }
    private var forShow: Bool { podcast?.effectsOverride == true }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Trim Silence", selection: Binding(
                        get: { forShow ? (podcast?.trimLevel ?? 0) : globalTrim },
                        set: { value in
                            if forShow { podcast?.trimLevel = value } else { globalTrim = value }
                            engine.applyEffects()
                        })) {
                        ForEach(0..<4) { Text(PlaybackSettings.trimLabels[$0]).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Toggle("Volume Boost", isOn: Binding(
                        get: { forShow ? (podcast?.volumeBoost ?? false) : globalBoost },
                        set: { value in
                            if forShow { podcast?.volumeBoost = value } else { globalBoost = value }
                            engine.applyEffects()
                        }))
                } header: {
                    Text("Trim Silence")
                }
                if let podcast {
                    Section {
                        Toggle("Only for \(podcast.displayTitle)", isOn: Binding(
                            get: { podcast.effectsOverride },
                            set: { on in
                                if on {
                                    podcast.trimLevel = globalTrim
                                    podcast.volumeBoost = globalBoost
                                }
                                podcast.effectsOverride = on
                                engine.applyEffects()
                            }))
                    } footer: {
                        Text(forShow ? "These settings apply to this show only." : "These settings apply to every show without its own.")
                    }
                }
            }
            .navigationTitle("Effects")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium])
    }
}
