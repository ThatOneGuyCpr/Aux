import SwiftUI

struct PlaybackSettingsView: View {
    @Environment(PlayerEngine.self) private var engine
    @AppStorage(PlayerEngine.skipBackKey) private var skipBack = 15
    @AppStorage(PlayerEngine.skipForwardKey) private var skipForward = 30
    @AppStorage(PlayerEngine.smartResumeKey) private var smartResume = true
    @AppStorage(PlaybackSettings.trimKey) private var trimLevel = 0
    @AppStorage(PlaybackSettings.boostKey) private var volumeBoost = false
    @AppStorage(AdMode.globalKey) private var adMode = AdMode.tap.rawValue
    @AppStorage(AdMatcher.enabledKey) private var matchRepeats = true
    @AppStorage(TranscriptSettings.autoKey) private var autoTranscribe = "ads"
    @AppStorage(TranscriptSettings.chargingKey) private var onlyWhileCharging = false
    @State private var transcriptSize = TranscriptStore.totalSize()
    @State private var confirmDeleteTranscripts = false
    @AppStorage(PlaybackSettings.autoplayKey) private var autoplay = "show"
    @AppStorage(PlaybackSettings.remoteNextKey) private var remoteNext = "skip"
    @AppStorage(PlaybackSettings.remotePreviousKey) private var remotePrevious = "skip"
    @AppStorage(PlayerEngine.chapterArtKey) private var chapterArtwork = true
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
                Picker("Ads", selection: $adMode) {
                    ForEach(AdMode.allCases) { Text($0.label).tag($0.rawValue) }
                }
                Toggle("Match Repeated Ads", isOn: $matchRepeats)
                    .onChange(of: matchRepeats) { _, on in if !on { FingerprintStore.deleteAll() } }
            } header: {
                Text("Ads")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("How ad reads are handled unless a show says otherwise (Show Settings > Ads). Aux finds them from chapters labeled as ads and from transcripts: promo codes, \"brought to you by\", sponsor sites. It won't catch every ad, and the start or end can be a few seconds off.")
                    Text("Match Repeated Ads compares the sound of your downloads and marks stretches that turn up in other episodes or other shows: ads the host's ad server drops in, even ones that never mention a code. Theme music and intros heard in most episodes are left alone. It works on downloads, and a show needs a few downloaded episodes before matches start.")
                }
            }

            Section {
                Picker("Transcribe Automatically", selection: $autoTranscribe) {
                    Text("Off").tag("off")
                    Text("For Ad Handling").tag("ads")
                    Text("All Downloads").tag("all")
                }
                Toggle("Only While Charging", isOn: $onlyWhileCharging)
                if transcriptSize > 0 {
                    Button("Delete All Transcripts (\(ByteCountFormatter.string(fromByteCount: transcriptSize, countStyle: .file)))",
                           role: .destructive) { confirmDeleteTranscripts = true }
                }
            } header: {
                Text("Transcripts")
            } footer: {
                Text("Aux transcribes unplayed downloads on your iPhone, plus the episode playing for shows that skip ads (on Wi-Fi, and it stays downloaded so the ad times match). For Ad Handling only does shows that mark or skip ads. It works while Aux is open or playing and pauses in Low Power Mode; repeated-ad matching follows the same settings. Any episode can be transcribed from its menu or the Transcript button.")
            }
            .confirmationDialog("Delete all saved transcripts?", isPresented: $confirmDeleteTranscripts, titleVisibility: .visible) {
                Button("Delete Transcripts", role: .destructive) {
                    Transcriber.shared.deleteAll()
                    transcriptSize = 0
                }
            } message: {
                Text("Search, generated chapters and ad finding go away for those episodes until they're transcribed again.")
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
                Toggle("Chapter Artwork", isOn: $chapterArtwork)
            } footer: {
                Text("Shows a chapter's own picture in the player and on the lock screen, when the podcast has them.")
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
