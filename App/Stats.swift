import Charts
import Foundation
import Observation
import SwiftData
import SwiftUI
import UIKit

// MARK: Data

struct DayStats: Codable, Sendable {
    /// Time spent listening.
    var seconds = 0.0
    /// Episode time covered (more than `seconds` at higher speeds).
    var content = 0.0
    var finished = 0
    var savedSpeed = 0.0
    var savedSilence = 0.0
    var savedAds = 0.0
    var shows: [String: Double] = [:]
    var hours: [Double] = Array(repeating: 0, count: 24)
    /// Filled in from episodes finished before stats existed.
    var estimated = false

    /// The same day on two devices. Guesses don't add up: two devices guess from the same finished episodes.
    func adding(_ other: DayStats) -> DayStats {
        if estimated != other.estimated { return estimated ? other : self }
        if estimated { return seconds >= other.seconds ? self : other }
        var sum = self
        sum.seconds += other.seconds
        sum.content += other.content
        sum.finished += other.finished
        sum.savedSpeed += other.savedSpeed
        sum.savedSilence += other.savedSilence
        sum.savedAds += other.savedAds
        sum.shows.merge(other.shows, uniquingKeysWith: +)
        if hours.count == 24, other.hours.count == 24 { sum.hours = zip(hours, other.hours).map(+) }
        return sum
    }
}

struct StatsData: Codable, Sendable {
    var days: [String: DayStats] = [:]
    var titles: [String: String] = [:]
    var seeded = false
}

/// Listening history, kept per day on the phone.
@MainActor
@Observable
final class ListeningStats {
    static let shared = ListeningStats()

    private(set) var data = StatsData()
    /// Listening on your other devices, by device. Kept apart so this device only ever reports its own.
    private(set) var elsewhere: [String: StatsData] = [:]

    /// Every device together.
    var everywhere: StatsData {
        guard !elsewhere.isEmpty else { return data }
        var all = data
        for other in elsewhere.values {
            for (key, day) in other.days { all.days[key] = all.days[key].map { $0.adding(day) } ?? day }
            all.titles.merge(other.titles) { mine, _ in mine }
        }
        return all
    }

    nonisolated private static var elsewhereURL: URL { fileURL.deletingLastPathComponent().appendingPathComponent("stats-elsewhere.json") }

    func receive(_ days: [String: DayStats], titles: [String: String], from device: String) {
        guard device != SyncDevice.id else { return }
        elsewhere[device] = StatsData(days: days, titles: titles, seeded: true)
        let snapshot = elsewhere
        Task.detached(priority: .utility) {
            if let encoded = try? JSONEncoder().encode(snapshot) { try? encoded.write(to: Self.elsewhereURL, options: .atomic) }
        }
    }
    @ObservationIgnored private var lastSave = Date()
    @ObservationIgnored private var dirty = false

    nonisolated private static var fileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("stats.json")
    }

    nonisolated static func dayKey(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    nonisolated static func date(from key: String) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    private init() {
        if let raw = try? Data(contentsOf: Self.fileURL), let decoded = try? JSONDecoder().decode(StatsData.self, from: raw) {
            data = decoded
        }
        if let raw = try? Data(contentsOf: Self.elsewhereURL), let decoded = try? JSONDecoder().decode([String: StatsData].self, from: raw) {
            elsewhere = decoded
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ListeningStats.shared.save() }
        }
    }

    private func mutateToday(_ change: (inout DayStats) -> Void) {
        let key = Self.dayKey(Date())
        var day = data.days[key] ?? DayStats()
        change(&day)
        data.days[key] = day
        dirty = true
        if Date().timeIntervalSince(lastSave) > 30 { save() }
    }

    func add(wall: Double, content: Double, rate: Double, feedURL: String, showTitle: String) {
        let hour = Calendar.current.component(.hour, from: Date())
        if data.titles[feedURL] != showTitle { data.titles[feedURL] = showTitle }
        mutateToday { day in
            day.seconds += wall
            day.content += content
            day.shows[feedURL, default: 0] += wall
            if day.hours.count == 24 { day.hours[hour] += wall }
            if rate > 1 { day.savedSpeed += content * (1 - 1 / rate) }
        }
    }

    func addSilence(_ seconds: Double) {
        guard seconds > 0 else { return }
        mutateToday { $0.savedSilence += seconds }
    }

    /// Negative when a skip turned out not to be an ad.
    func addAdSkip(_ seconds: Double) {
        guard seconds != 0 else { return }
        mutateToday { $0.savedAds = max($0.savedAds + seconds, 0) }
    }

    func recordFinish(feedURL: String) {
        mutateToday { $0.finished += 1 }
    }

    func save() {
        guard dirty else { return }
        dirty = false
        lastSave = Date()
        let snapshot = data
        Task.detached(priority: .utility) {
            if let encoded = try? JSONEncoder().encode(snapshot) { try? encoded.write(to: Self.fileURL, options: .atomic) }
        }
    }

    /// One time: counts episodes you finished before stats existed, by the day you last played them.
    func seedIfNeeded(container: ModelContainer) async {
        guard !data.seeded else { return }
        let finished = await Task.detached(priority: .utility) {
            await StatsSeeder(modelContainer: container).finished()
        }.value
        var days = data.days
        var titles = data.titles
        for item in finished {
            let key = Self.dayKey(item.date)
            var day = days[key] ?? DayStats(estimated: true)
            guard day.estimated else { continue }
            day.seconds += item.duration
            day.content += item.duration
            day.finished += 1
            day.shows[item.feedURL, default: 0] += item.duration
            days[key] = day
            titles[item.feedURL] = titles[item.feedURL] ?? item.show
        }
        data.days = days
        data.titles = titles
        data.seeded = true
        dirty = true
        save()
    }

    /// Adds a backup's history. Where both have a day, the fuller one wins.
    func merge(_ other: StatsData) {
        for (key, day) in other.days where day.seconds > (data.days[key]?.seconds ?? 0) { data.days[key] = day }
        for (feed, title) in other.titles where data.titles[feed] == nil { data.titles[feed] = title }
        data.seeded = true
        dirty = true
        save()
    }

    func reset() {
        data = StatsData(seeded: true)
        dirty = true
        save()
    }
}

@ModelActor
actor StatsSeeder {
    struct Item: Sendable {
        var date: Date
        var feedURL: String
        var show: String
        var duration: Double
    }

    func finished() -> [Item] {
        let descriptor = FetchDescriptor<Episode>(predicate: #Predicate { $0.isPlayed && $0.lastPlayedAt != nil })
        let episodes = (try? modelContext.fetch(descriptor)) ?? []
        return episodes.compactMap { episode in
            guard let date = episode.lastPlayedAt, episode.duration > 0, !episode.isBook else { return nil }
            return Item(date: date, feedURL: episode.feedURL, show: episode.showTitle, duration: episode.duration)
        }
    }
}

// MARK: Periods

enum StatsPeriod: String, CaseIterable, Identifiable {
    case week, month, year, all
    var id: String { rawValue }

    var label: String {
        switch self {
        case .week: "Week"
        case .month: "Month"
        case .year: "Year"
        case .all: "All Time"
        }
    }

    var phrase: String {
        switch self {
        case .week: "in the last 7 days"
        case .month: "this month"
        case .year: "this year"
        case .all: "in Aux"
        }
    }

    func contains(_ date: Date, now: Date = Date()) -> Bool {
        let calendar = Calendar.current
        switch self {
        case .week: return date > calendar.date(byAdding: .day, value: -7, to: calendar.startOfDay(for: now))!
        case .month: return calendar.isDate(date, equalTo: now, toGranularity: .month)
        case .year: return calendar.isDate(date, equalTo: now, toGranularity: .year)
        case .all: return true
        }
    }
}

struct ShowTotal: Hashable {
    var feedURL: String
    var seconds: Double
}

struct StatsBar: Hashable {
    var label: String
    var date: Date
    var seconds: Double
}

struct StatsSummary {
    var seconds = 0.0
    var finished = 0
    var activeDays = 0
    var savedSpeed = 0.0
    var savedSilence = 0.0
    var savedAds = 0.0
    var shows: [ShowTotal] = []
    var hours = Array(repeating: 0.0, count: 24)
    var bars: [StatsBar] = []
    var longestDay: (date: Date, seconds: Double)?
    var busiestMonth: (date: Date, seconds: Double)?
    var hasEstimates = false

    var saved: Double { savedSpeed + savedSilence + savedAds }

    init() {}

    /// Which years have a recap to show, newest first.
    static func recapYears(_ data: StatsData, now: Date = Date()) -> [Int] {
        let parts = Calendar.current.dateComponents([.year, .month], from: now)
        guard let year = parts.year, let month = parts.month else { return [] }
        let listened = { (y: Int) in StatsSummary(data, period: .year, year: y).seconds >= 60 }
        var years = listened(year) ? [year] : []
        if month == 1 || years.isEmpty, listened(year - 1) { years.append(year - 1) }
        return years
    }

    init(_ data: StatsData, period: StatsPeriod, year: Int? = nil) {
        let calendar = Calendar.current
        let now = Date()
        var showTotals: [String: Double] = [:]
        var months: [Date: Double] = [:]
        var dayTotals: [Date: Double] = [:]
        for (key, day) in data.days {
            guard let date = ListeningStats.date(from: key) else { continue }
            if let year {
                guard calendar.component(.year, from: date) == year else { continue }
            } else {
                guard period.contains(date, now: now) else { continue }
            }
            seconds += day.seconds
            finished += day.finished
            if day.seconds > 60 { activeDays += 1 }
            savedSpeed += day.savedSpeed
            savedSilence += day.savedSilence
            savedAds += day.savedAds
            if day.estimated { hasEstimates = true }
            for (feed, value) in day.shows { showTotals[feed, default: 0] += value }
            if day.hours.count == 24 { for h in 0..<24 { hours[h] += day.hours[h] } }
            dayTotals[date, default: 0] += day.seconds
            let month = calendar.date(from: calendar.dateComponents([.year, .month], from: date))!
            months[month, default: 0] += day.seconds
        }
        shows = showTotals.map { ShowTotal(feedURL: $0.key, seconds: $0.value) }.sorted { $0.seconds > $1.seconds }
        if let best = dayTotals.max(by: { $0.value < $1.value }), best.value > 0 { longestDay = (best.key, best.value) }
        if let best = months.max(by: { $0.value < $1.value }), best.value > 0 { busiestMonth = (best.key, best.value) }

        // Bars: days for a week or month, months for a year or all time.
        if year == nil, period == .week || period == .month {
            let start: Date = period == .week
                ? calendar.date(byAdding: .day, value: -6, to: calendar.startOfDay(for: now))!
                : calendar.date(from: calendar.dateComponents([.year, .month], from: now))!
            var day = start
            while day <= now {
                let label = period == .week ? day.formatted(.dateTime.weekday(.narrow)) : day.formatted(.dateTime.day())
                bars.append(StatsBar(label: label, date: day, seconds: dayTotals[day] ?? 0))
                day = calendar.date(byAdding: .day, value: 1, to: day)!
            }
        } else {
            let sorted = months.keys.sorted()
            if year != nil || period == .year {
                let y = year ?? calendar.component(.year, from: now)
                for m in 1...12 {
                    let date = calendar.date(from: DateComponents(year: y, month: m))!
                    bars.append(StatsBar(label: date.formatted(.dateTime.month(.narrow)), date: date, seconds: months[date] ?? 0))
                }
            } else {
                for date in sorted.suffix(24) {
                    bars.append(StatsBar(label: date.formatted(.dateTime.month(.abbreviated)), date: date, seconds: months[date] ?? 0))
                }
            }
        }
    }
}

func formatHours(_ seconds: Double) -> String {
    let hours = seconds / 3600
    if hours >= 10 { return "\(Int(hours.rounded())) hr" }
    if hours >= 1 { return String(format: "%.1f hr", hours) }
    return "\(max(Int((seconds / 60).rounded()), seconds > 0 ? 1 : 0)) min"
}

// MARK: Stats screen

struct StatsView: View {
    @Query(filter: #Predicate<Podcast> { !$0.isAudiobook }) private var podcasts: [Podcast]
    @State private var period: StatsPeriod = .week
    @State private var recap: RecapYear?
    @State private var confirmReset = false
    private var stats: ListeningStats { .shared }

    private var summary: StatsSummary { StatsSummary(stats.everywhere, period: period) }

    private struct RecapYear: Identifiable { let id: Int }

    /// Last year's recap stays for January, when people look back, and for as long as this year has nothing to show.
    private var recapYears: [Int] { StatsSummary.recapYears(stats.everywhere) }

    var body: some View {
        let summary = self.summary
        List {
            Section {
                Picker("Period", selection: $period) {
                    ForEach(StatsPeriod.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            .listSectionSpacing(.compact)

            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text(formatHours(summary.seconds))
                        .font(.system(size: 44, weight: .heavy, design: .rounded))
                    Text("listened \(period.phrase)").foregroundStyle(.secondary)
                    HStack(spacing: 18) {
                        stat("\(summary.finished)", "finished")
                        stat("\(summary.activeDays)", summary.activeDays == 1 ? "day" : "days")
                        if summary.saved >= 60 { stat(formatHours(summary.saved), "saved") }
                    }
                    .padding(.top, 8)
                }
                .padding(.vertical, 6)

                if summary.bars.contains(where: { $0.seconds > 0 }) {
                    // Placed by position, not by label: Tuesday and Thursday are both "T" and would share one bar.
                    let every = max((summary.bars.count + 7) / 8, 1)
                    let spots = summary.bars.indices.map(String.init)
                    Chart(Array(summary.bars.enumerated()), id: \.offset) { spot, bar in
                        BarMark(x: .value("When", String(spot)), y: .value("Hours", bar.seconds / 3600))
                            .foregroundStyle(Color.accentColor.gradient)
                            .cornerRadius(3)
                            .accessibilityLabel(bar.date.formatted(date: .abbreviated, time: .omitted))
                            .accessibilityValue(formatHours(bar.seconds))
                    }
                    .chartXScale(domain: spots)
                    .chartXAxis {
                        AxisMarks(values: summary.bars.count > 12 ? spots.enumerated().filter { $0.offset % every == 0 }.map(\.element) : spots) { value in
                            AxisValueLabel {
                                if let spot = value.as(String.self).flatMap(Int.init), summary.bars.indices.contains(spot) {
                                    Text(summary.bars[spot].label)
                                }
                            }
                        }
                    }
                    .chartYAxis { AxisMarks(position: .leading) }
                    .frame(height: 160)
                    .padding(.vertical, 6)
                }
            }

            if !summary.shows.isEmpty {
                Section("Top Shows") {
                    let top = summary.shows.prefix(8)
                    let maxValue = top.first?.seconds ?? 1
                    ForEach(Array(top.enumerated()), id: \.offset) { index, entry in
                        let podcast = podcasts.first { $0.feedURL == entry.feedURL }
                        HStack(spacing: 12) {
                            Text("\(index + 1)").font(.subheadline.weight(.bold).monospacedDigit()).foregroundStyle(.secondary)
                                .frame(width: 18)
                            ArtworkView(url: podcast?.displayArtwork, cornerRadius: 6).frame(width: 40, height: 40)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(podcast?.displayTitle ?? stats.everywhere.titles[entry.feedURL] ?? "Removed show")
                                    .font(.subheadline.weight(.semibold)).lineLimit(1)
                                GeometryReader { geo in
                                    Capsule().fill(Color.accentColor.opacity(0.8))
                                        .frame(width: max(geo.size.width * entry.seconds / maxValue, 4), height: 5)
                                }
                                .frame(height: 5)
                            }
                            Text(formatHours(entry.seconds)).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if summary.saved >= 60 {
                Section {
                    if summary.savedSpeed >= 30 { LabeledContent("Faster speeds", value: formatHours(summary.savedSpeed)) }
                    if summary.savedSilence >= 30 { LabeledContent("Trim Silence", value: formatHours(summary.savedSilence)) }
                    if summary.savedAds >= 30 { LabeledContent("Skipped ads", value: formatHours(summary.savedAds)) }
                    LabeledContent("Total", value: formatHours(summary.saved)).fontWeight(.semibold)
                } header: {
                    Text("Time Saved")
                }
            }

            if summary.hours.contains(where: { $0 > 60 }) {
                Section("When You Listen") {
                    Chart(0..<24, id: \.self) { hour in
                        BarMark(x: .value("Hour", hour), y: .value("Minutes", summary.hours[hour] / 60))
                            .foregroundStyle(Color.accentColor.opacity(0.85))
                    }
                    .chartXAxis {
                        AxisMarks(values: [0, 6, 12, 18]) { value in
                            AxisGridLine()
                            AxisValueLabel {
                                if let hour = value.as(Int.self) {
                                    Text(hour == 0 ? "12a" : hour == 12 ? "12p" : hour < 12 ? "\(hour)a" : "\(hour - 12)p")
                                }
                            }
                        }
                    }
                    .chartYAxis(.hidden)
                    .frame(height: 110)
                    .padding(.vertical, 6)
                }
            }

            Section {
                ForEach(recapYears, id: \.self) { year in
                    Button { recap = RecapYear(id: year) } label: {
                        Label("Your \(String(year)) Recap", systemImage: "sparkles.rectangle.stack")
                            .font(.headline)
                    }
                }
                if recapYears.isEmpty {
                    Label("Your recap appears once you've listened to something", systemImage: "sparkles.rectangle.stack")
                        .foregroundStyle(.secondary)
                }
            } footer: {
                if summary.hasEstimates {
                    Text("Listening from before stats were added is estimated from the episodes you finished, so it has no time of day or time saved.")
                }
            }

            Section {
                Button("Reset Stats", role: .destructive) { confirmReset = true }
            }
        }
        .navigationTitle("Listening Stats")
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(item: $recap) { RecapView(year: $0.id, podcasts: podcasts) }
        .confirmationDialog("Reset all listening stats?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset Stats", role: .destructive) { stats.reset() }
        } message: {
            Text("This clears your history, time saved and recap. It can't be undone.")
        }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(.title3.weight(.bold).monospacedDigit())
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: Recap

struct RecapView: View {
    @Environment(\.dismiss) private var dismiss
    let year: Int
    let podcasts: [Podcast]
    @State private var tint = Color(white: 0.2)
    @State private var page = 0
    @State private var shareImage: Image?

    private var summary: StatsSummary { StatsSummary(ListeningStats.shared.everywhere, period: .year, year: year) }

    private func podcast(_ feedURL: String) -> Podcast? { podcasts.first { $0.feedURL == feedURL } }
    private func title(_ feedURL: String) -> String {
        podcast(feedURL)?.displayTitle ?? ListeningStats.shared.everywhere.titles[feedURL] ?? "A show you removed"
    }

    var body: some View {
        let summary = self.summary
        ZStack(alignment: .topTrailing) {
            LinearGradient(colors: [tint, .black], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            TabView(selection: $page) {
                card {
                    Text("YOUR \(String(year)) IN AUX").font(.caption.weight(.heavy)).tracking(2).opacity(0.75)
                    Text(formatHours(summary.seconds)).font(.system(size: 64, weight: .heavy, design: .rounded))
                    Text("of podcasts, across \(summary.activeDays) days and \(summary.finished) finished episodes.")
                        .font(.title3.weight(.medium)).multilineTextAlignment(.center).opacity(0.85)
                }.tag(0)

                if let top = summary.shows.first {
                    card {
                        Text("YOUR TOP SHOW").font(.caption.weight(.heavy)).tracking(2).opacity(0.75)
                        ArtworkView(url: podcast(top.feedURL)?.displayArtwork, cornerRadius: 18)
                            .frame(width: 220, height: 220)
                            .shadow(color: .black.opacity(0.5), radius: 20, y: 10)
                        Text(title(top.feedURL)).font(.title.weight(.heavy)).multilineTextAlignment(.center)
                        Text("\(formatHours(top.seconds)) together").font(.title3).opacity(0.8)
                    }.tag(1)
                }

                if summary.shows.count > 1 {
                    card {
                        Text("TOP FIVE").font(.caption.weight(.heavy)).tracking(2).opacity(0.75)
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(Array(summary.shows.prefix(5).enumerated()), id: \.offset) { index, entry in
                                HStack(spacing: 14) {
                                    Text("\(index + 1)").font(.title2.weight(.heavy)).frame(width: 26)
                                    ArtworkView(url: podcast(entry.feedURL)?.displayArtwork, cornerRadius: 8).frame(width: 52, height: 52)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(title(entry.feedURL)).font(.headline).lineLimit(2)
                                        Text(formatHours(entry.seconds)).font(.subheadline).opacity(0.75)
                                    }
                                    Spacer(minLength: 0)
                                }
                            }
                        }
                    }.tag(2)
                }

                card {
                    Text("WHEN YOU LISTENED").font(.caption.weight(.heavy)).tracking(2).opacity(0.75)
                    if let month = summary.busiestMonth {
                        Text(month.date.formatted(.dateTime.month(.wide))).font(.system(size: 48, weight: .heavy, design: .rounded))
                        Text("was your biggest month, with \(formatHours(month.seconds)).").font(.title3).multilineTextAlignment(.center).opacity(0.85)
                    }
                    if let day = summary.longestDay {
                        Text("Your longest day was \(day.date.formatted(.dateTime.month(.wide).day())): \(formatHours(day.seconds)).")
                            .font(.headline).multilineTextAlignment(.center).opacity(0.75).padding(.top, 10)
                    }
                    if let peak = summary.hours.indices.max(by: { summary.hours[$0] < summary.hours[$1] }), summary.hours[peak] > 600 {
                        Text("You listen most around \(hourLabel(peak)).").font(.headline).opacity(0.75)
                    }
                }.tag(3)

                if summary.saved >= 300 {
                    card {
                        Text("TIME SAVED").font(.caption.weight(.heavy)).tracking(2).opacity(0.75)
                        Text(formatHours(summary.saved)).font(.system(size: 60, weight: .heavy, design: .rounded))
                        VStack(spacing: 6) {
                            if summary.savedSpeed >= 60 { Text("\(formatHours(summary.savedSpeed)) from faster speeds") }
                            if summary.savedSilence >= 60 { Text("\(formatHours(summary.savedSilence)) from Trim Silence") }
                            if summary.savedAds >= 60 { Text("\(formatHours(summary.savedAds)) of ads skipped") }
                        }
                        .font(.title3).opacity(0.85)
                    }.tag(4)
                }

                card {
                    Text("THAT'S A WRAP").font(.caption.weight(.heavy)).tracking(2).opacity(0.75)
                    ShareCard(year: year, summary: summary, titleFor: title)
                        .clipShape(.rect(cornerRadius: 22))
                        .shadow(color: .black.opacity(0.4), radius: 16, y: 8)
                    if let shareImage {
                        ShareLink(item: shareImage, preview: SharePreview("My \(String(year)) in Aux", image: shareImage)) {
                            Label("Share", systemImage: "square.and.arrow.up")
                                .font(.headline)
                                .padding(.horizontal, 22).padding(.vertical, 12)
                                .background(Capsule().fill(.white.opacity(0.18)))
                        }
                    }
                }.tag(5)
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .foregroundStyle(.white)

            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.headline.weight(.bold)).foregroundStyle(.white)
                    .frame(width: 36, height: 36).background(Circle().fill(.white.opacity(0.18)))
            }
            .padding(.horizontal, 20)
            .accessibilityLabel("Close")
        }
        .task {
            if let top = summary.shows.first, let color = await ImageCache.shared.tint(podcast(top.feedURL)?.displayArtwork) {
                withAnimation(.easeOut(duration: 0.4)) { tint = color }
            }
            let renderer = ImageRenderer(content: ShareCard(year: year, summary: summary, titleFor: title).frame(width: 360))
            renderer.scale = 3
            if let image = renderer.uiImage { shareImage = Image(uiImage: image) }
        }
    }

    private func hourLabel(_ hour: Int) -> String {
        hour == 0 ? "midnight" : hour == 12 ? "noon" : hour < 12 ? "\(hour) in the morning" : hour < 17 ? "\(hour - 12) in the afternoon" : "\(hour - 12) at night"
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 16) { content() }
            .padding(.horizontal, 28)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.bottom, 40)
    }
}

/// The summary card that gets shared as an image.
private struct ShareCard: View {
    let year: Int
    let summary: StatsSummary
    let titleFor: (String) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Aux").font(.headline.weight(.heavy)).foregroundStyle(Color.auxRed)
                Spacer()
                Text(String(year)).font(.headline.weight(.heavy)).opacity(0.7)
            }
            Text(formatHours(summary.seconds)).font(.system(size: 44, weight: .heavy, design: .rounded))
            Text("\(summary.finished) episodes · \(summary.activeDays) days").font(.subheadline).opacity(0.75)
            if !summary.shows.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("TOP SHOWS").font(.caption2.weight(.heavy)).tracking(1.5).opacity(0.6)
                    ForEach(Array(summary.shows.prefix(5).enumerated()), id: \.offset) { index, entry in
                        Text("\(index + 1). \(titleFor(entry.feedURL))").font(.subheadline.weight(.semibold)).lineLimit(1)
                    }
                }
            }
            if summary.saved >= 300 {
                Text("\(formatHours(summary.saved)) saved").font(.subheadline.weight(.semibold)).foregroundStyle(Color.auxRed)
            }
        }
        .foregroundStyle(.white)
        .padding(22)
        .frame(width: 300, alignment: .leading)
        .background(LinearGradient(colors: [Color(white: 0.16), Color(white: 0.06)], startPoint: .top, endPoint: .bottom))
    }
}
