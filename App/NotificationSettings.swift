import SwiftData
import SwiftUI

struct NotificationSettingsView: View {
    @AppStorage(Notifier.episodesKey) private var episodes = Notifier.Episodes.off.rawValue
    @AppStorage(Notifier.goalsKey) private var goals = false
    @AppStorage(Notifier.goalHourKey) private var goalHour = 19
    @AppStorage(ActivityKeeper.downloadsKey) private var downloadsActivity = true
    @AppStorage(ActivityKeeper.sleepKey) private var sleepActivity = true
    @Query(filter: #Predicate<Podcast> { $0.isSubscribed && !$0.isAudiobook }, sort: \Podcast.title) private var shows: [Podcast]
    @State private var refused = false

    var body: some View {
        Form {
            Section {
                Picker("New Episodes", selection: $episodes) {
                    ForEach(Notifier.Episodes.allCases) { Text($0.label).tag($0.rawValue) }
                }
                if refused {
                    Button("Allow Notifications in Settings") {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
                    }
                }
            } footer: {
                Text("Aux looks for new episodes in the background a few times a day; iOS picks the moments. Shows that auto-download are announced once the episode is on your phone.")
            }

            if episodes != Notifier.Episodes.off.rawValue {
                Section(episodes == Notifier.Episodes.all.rawValue ? "Except" : "Shows") {
                    ForEach(shows) { show in
                        let every = episodes == Notifier.Episodes.all.rawValue
                        Toggle(isOn: Binding(get: { every ? show.notify != 0 : show.notify == 1 }, set: { show.notify = $0 ? 1 : 0 })) {
                            HStack(spacing: 10) {
                                ArtworkView(url: show.displayArtwork, cornerRadius: 6).frame(width: 34, height: 34)
                                Text(show.displayTitle).lineLimit(1)
                            }
                        }
                    }
                }
            }

            Section {
                Toggle("Book Goals", isOn: $goals)
                if goals {
                    Picker("Time", selection: $goalHour) {
                        ForEach(6..<24, id: \.self) { hour in
                            Text(Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: .now)!.formatted(date: .omitted, time: .shortened)).tag(hour)
                        }
                    }
                }
            } footer: {
                Text("A daily reminder of how much to listen to finish on time, for the book due soonest. None on days you've already done it.")
            }

            Section {
                Toggle("Downloads", isOn: $downloadsActivity)
                Toggle("Sleep Timer", isOn: $sleepActivity)
            } header: {
                Text("Live Activities")
            } footer: {
                Text("Shows progress on the Lock Screen and in the Dynamic Island. Downloads appear when there are at least two.")
            }
        }
        .navigationTitle("Notifications")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: episodes) { _, value in if value != Notifier.Episodes.off.rawValue { ask() } }
        .onChange(of: goals) { _, on in
            if on { ask() }
            Notifier.shared.scheduleGoals()
        }
        .onChange(of: goalHour) { Notifier.shared.scheduleGoals() }
        .onChange(of: sleepActivity) { ActivityKeeper.shared.sleepChanged(AuxCore.engine) }
    }

    private func ask() { Task { refused = !(await Notifier.allow()) } }
}
