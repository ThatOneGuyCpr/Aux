import Observation
import SwiftUI
import UIKit

// MARK: Themes

struct AuxTheme: Identifiable, Equatable {
    let id: String
    let name: String
    let scheme: ColorScheme
    let background: Color
    let surface: Color
    let accent: Color

    var isLight: Bool { scheme == .light }

    static let all: [AuxTheme] = [
        AuxTheme(id: "dark", name: "Dark", scheme: .dark, background: Color(hex: 0x111113),
                 surface: Color.white.opacity(0.08), accent: Color(hex: 0xFA2D48)),
        AuxTheme(id: "black", name: "True Black", scheme: .dark, background: .black,
                 surface: Color.white.opacity(0.08), accent: Color(hex: 0xFA2D48)),
        AuxTheme(id: "light", name: "Light", scheme: .light, background: Color(hex: 0xF7F7F9),
                 surface: Color.black.opacity(0.05), accent: Color(hex: 0xE5163A)),
        AuxTheme(id: "indigo", name: "Indigo", scheme: .dark, background: Color(hex: 0x15132B),
                 surface: Color.white.opacity(0.08), accent: Color(hex: 0xA99CFF)),
        AuxTheme(id: "forest", name: "Forest", scheme: .dark, background: Color(hex: 0x0D1A14),
                 surface: Color.white.opacity(0.08), accent: Color(hex: 0x4CD98A)),
        AuxTheme(id: "ocean", name: "Ocean", scheme: .dark, background: Color(hex: 0x0B1724),
                 surface: Color.white.opacity(0.08), accent: Color(hex: 0x4DB2FF)),
        AuxTheme(id: "rose", name: "Rose", scheme: .light, background: Color(hex: 0xFFF2F4),
                 surface: Color(hex: 0xE11D48).opacity(0.07), accent: Color(hex: 0xD6194A)),
        AuxTheme(id: "sand", name: "Sand", scheme: .light, background: Color(hex: 0xF7F1E6),
                 surface: Color(hex: 0x7A5A2E).opacity(0.08), accent: Color(hex: 0xC2410C)),
    ]

    static func named(_ id: String) -> AuxTheme { all.first { $0.id == id } ?? all[1] }
}

// MARK: Options

enum AccentMode: String, CaseIterable, Identifiable {
    case theme, custom, artwork
    var id: Self { self }
    var label: String {
        switch self {
        case .theme: "Theme"
        case .custom: "Custom"
        case .artwork: "Match Artwork"
        }
    }
}

enum NowPlayingStyle: String, CaseIterable, Identifiable {
    case tint, blur, animated, black
    var id: Self { self }
    var label: String {
        switch self {
        case .tint: "Artwork Tint"
        case .blur: "Blurred Artwork"
        case .animated: "Animated"
        case .black: "Black"
        }
    }
}

enum ShowsLayout: String, CaseIterable, Identifiable {
    case largeGrid, smallGrid, list
    var id: Self { self }
    var label: String {
        switch self {
        case .largeGrid: "Large Grid"
        case .smallGrid: "Small Grid"
        case .list: "List"
        }
    }
    var icon: String {
        switch self {
        case .largeGrid: "square.grid.2x2"
        case .smallGrid: "square.grid.3x3"
        case .list: "list.bullet"
        }
    }
}

enum ShowsSort: String, CaseIterable, Identifiable {
    case latest, name, added, manual
    var id: Self { self }
    var label: String {
        switch self {
        case .latest: "Latest Episode"
        case .name: "Name"
        case .added: "Date Followed"
        case .manual: "My Order"
        }
    }
}

enum BadgeStyle: String, CaseIterable, Identifiable {
    case newCount, unplayed, dot, off
    var id: Self { self }
    var label: String {
        switch self {
        case .newCount: "New Episodes"
        case .unplayed: "Unplayed This Month"
        case .dot: "Dot Only"
        case .off: "Off"
        }
    }
}

enum ListDensity: String, CaseIterable, Identifiable {
    case compact, standard, roomy
    var id: Self { self }
    var label: String { rawValue.capitalized }
}

enum FontChoice: String, CaseIterable, Identifiable {
    case standard, rounded, serif
    var id: Self { self }
    var label: String {
        switch self {
        case .standard: "Default"
        case .rounded: "Rounded"
        case .serif: "Serif"
        }
    }
    var design: Font.Design {
        switch self {
        case .standard: .default
        case .rounded: .rounded
        case .serif: .serif
        }
    }
}

enum SwipeAction: String, CaseIterable, Identifiable {
    case none, played, upNext, playNext, star, download, archive
    var id: Self { self }
    var label: String {
        switch self {
        case .none: "Nothing"
        case .played: "Played / Unplayed"
        case .upNext: "Add to Up Next"
        case .playNext: "Play Next"
        case .star: "Star"
        case .download: "Download"
        case .archive: "Archive"
        }
    }
}

enum PlayerButton: String, CaseIterable, Identifiable {
    case speed, transcript, airplay, sleep, upNext, chapters, star, share, bookmark, effects
    var id: Self { self }
    var label: String {
        switch self {
        case .speed: "Speed"
        case .transcript: "Transcript"
        case .airplay: "AirPlay"
        case .sleep: "Sleep Timer"
        case .upNext: "Up Next"
        case .chapters: "Chapters"
        case .star: "Star"
        case .share: "Share"
        case .bookmark: "Bookmark"
        case .effects: "Effects"
        }
    }
    var icon: String {
        switch self {
        case .speed: "gauge.with.dots.needle.67percent"
        case .transcript: "quote.bubble"
        case .airplay: "airplay.audio"
        case .sleep: "moon.zzz"
        case .upNext: "list.bullet"
        case .chapters: "list.number"
        case .star: "star"
        case .share: "square.and.arrow.up"
        case .bookmark: "bookmark"
        case .effects: "dial.medium"
        }
    }
    static let defaults: [PlayerButton] = [.speed, .transcript, .airplay, .sleep, .upNext]
    static let maxShown = 5
}

enum MiniSubtitle: String, CaseIterable, Identifiable {
    case timeLeft, chapter
    var id: Self { self }
    var label: String { self == .timeLeft ? "Show and Time Left" : "Current Chapter" }
}

struct AppIconOption: Identifiable {
    let id: String
    let name: String
    /// nil is the primary icon.
    let iconName: String?
    let preview: String

    static let all: [AppIconOption] = [
        AppIconOption(id: "default", name: "Red", iconName: nil, preview: "IconPreview-Default"),
        AppIconOption(id: "black", name: "Midnight", iconName: "AppIcon-Midnight", preview: "IconPreview-Midnight"),
        AppIconOption(id: "light", name: "Paper", iconName: "AppIcon-Paper", preview: "IconPreview-Paper"),
        AppIconOption(id: "indigo", name: "Indigo", iconName: "AppIcon-Indigo", preview: "IconPreview-Indigo"),
        AppIconOption(id: "gold", name: "Gold", iconName: "AppIcon-Gold", preview: "IconPreview-Gold"),
    ]
}

// MARK: Store

/// Every look-and-feel setting. Views read it through the static colors below,
/// so a change repaints the whole app.
@MainActor
@Observable
final class Appearance {
    static let shared = Appearance()

    private let defaults = UserDefaults.standard

    var themeID: String { didSet { save("themeID", themeID) } }
    var accentMode: AccentMode { didSet { save("accentMode", accentMode.rawValue) } }
    var customAccentHex: Int { didSet { save("customAccentHex", customAccentHex) } }
    var fontChoice: FontChoice { didSet { save("fontChoice", fontChoice.rawValue) } }
    var nowPlayingStyle: NowPlayingStyle { didSet { save("nowPlayingStyle", nowPlayingStyle.rawValue) } }
    var showsLayout: ShowsLayout { didSet { save("showsLayout", showsLayout.rawValue) } }
    var showsSort: ShowsSort { didSet { save("showsSort", showsSort.rawValue) } }
    var badgeStyle: BadgeStyle { didSet { save("badgeStyle", badgeStyle.rawValue) } }
    var density: ListDensity { didSet { save("density", density.rawValue) } }
    var showDescriptions: Bool { didSet { save("showDescriptions", showDescriptions) } }
    var swipeLeading: SwipeAction { didSet { save("swipeLeading", swipeLeading.rawValue) } }
    var swipeTrailing: SwipeAction { didSet { save("swipeTrailing", swipeTrailing.rawValue) } }
    var playerButtons: [PlayerButton] { didSet { save("playerButtons", playerButtons.map(\.rawValue).joined(separator: ",")) } }
    var tabOrder: [AppTab] { didSet { save("tabOrder", tabOrder.map(\.rawValue).joined(separator: ",")) } }
    var hiddenTabs: Set<AppTab> { didSet { save("hiddenTabs", hiddenTabs.map(\.rawValue).joined(separator: ",")) } }
    var startTab: AppTab { didSet { save("startTab", startTab.rawValue) } }
    var miniShowsForward: Bool { didSet { save("miniShowsForward", miniShowsForward) } }
    var miniShowsProgress: Bool { didSet { save("miniShowsProgress", miniShowsProgress) } }
    var miniSubtitle: MiniSubtitle { didSet { save("miniSubtitle", miniSubtitle.rawValue) } }
    var hapticsOn: Bool { didSet { save("hapticsOn", hapticsOn) } }

    /// Bright color from the playing artwork, for the Match Artwork accent.
    var artworkAccent: Color?

    /// Everything as saved, with defaults filled in.
    private struct Stored {
        var themeID: String
        var accentMode: AccentMode
        var customAccentHex: Int
        var fontChoice: FontChoice
        var nowPlayingStyle: NowPlayingStyle
        var showsLayout: ShowsLayout
        var showsSort: ShowsSort
        var badgeStyle: BadgeStyle
        var density: ListDensity
        var showDescriptions: Bool
        var swipeLeading: SwipeAction
        var swipeTrailing: SwipeAction
        var playerButtons: [PlayerButton]
        var tabOrder: [AppTab]
        var hiddenTabs: Set<AppTab>
        var startTab: AppTab
        var miniShowsForward: Bool
        var miniShowsProgress: Bool
        var miniSubtitle: MiniSubtitle
        var hapticsOn: Bool

        init() {
            let d = UserDefaults.standard
            func string(_ key: String) -> String? { d.string(forKey: "aux.\(key)") }
            func bool(_ key: String, _ fallback: Bool) -> Bool { d.object(forKey: "aux.\(key)") as? Bool ?? fallback }

            themeID = string("themeID") ?? "black"
            accentMode = string("accentMode").flatMap(AccentMode.init) ?? .theme
            customAccentHex = d.object(forKey: "aux.customAccentHex") as? Int ?? 0xFA2D48
            fontChoice = string("fontChoice").flatMap(FontChoice.init) ?? .standard
            nowPlayingStyle = string("nowPlayingStyle").flatMap(NowPlayingStyle.init) ?? .tint
            showsLayout = string("showsLayout").flatMap(ShowsLayout.init) ?? .largeGrid
            showsSort = string("showsSort").flatMap(ShowsSort.init) ?? .latest
            badgeStyle = string("badgeStyle").flatMap(BadgeStyle.init) ?? .newCount
            density = string("density").flatMap(ListDensity.init) ?? .standard
            showDescriptions = bool("showDescriptions", true)
            swipeLeading = string("swipeLeading").flatMap(SwipeAction.init) ?? .played
            swipeTrailing = string("swipeTrailing").flatMap(SwipeAction.init) ?? .upNext
            let buttons = (string("playerButtons") ?? "").split(separator: ",").compactMap { PlayerButton(rawValue: String($0)) }
            playerButtons = buttons.isEmpty ? PlayerButton.defaults : buttons
            var order = (string("tabOrder") ?? "").split(separator: ",").compactMap { AppTab(rawValue: String($0)) }
            for tab in AppTab.reorderable where !order.contains(tab) { order.append(tab) }
            tabOrder = order.filter { AppTab.reorderable.contains($0) }
            hiddenTabs = Set((string("hiddenTabs") ?? "").split(separator: ",").compactMap { AppTab(rawValue: String($0)) })
            startTab = string("startTab").flatMap(AppTab.init) ?? .shows
            miniShowsForward = bool("miniShowsForward", true)
            miniShowsProgress = bool("miniShowsProgress", false)
            miniSubtitle = string("miniSubtitle").flatMap(MiniSubtitle.init) ?? .timeLeft
            hapticsOn = bool("hapticsOn", true)
        }
    }

    private init() {
        let stored = Stored()
        themeID = stored.themeID
        accentMode = stored.accentMode
        customAccentHex = stored.customAccentHex
        fontChoice = stored.fontChoice
        nowPlayingStyle = stored.nowPlayingStyle
        showsLayout = stored.showsLayout
        showsSort = stored.showsSort
        badgeStyle = stored.badgeStyle
        density = stored.density
        showDescriptions = stored.showDescriptions
        swipeLeading = stored.swipeLeading
        swipeTrailing = stored.swipeTrailing
        playerButtons = stored.playerButtons
        tabOrder = stored.tabOrder
        hiddenTabs = stored.hiddenTabs
        startTab = stored.startTab
        miniShowsForward = stored.miniShowsForward
        miniShowsProgress = stored.miniShowsProgress
        miniSubtitle = stored.miniSubtitle
        hapticsOn = stored.hapticsOn
    }

    /// Reads everything again, after a restore writes new settings.
    func reload() {
        let stored = Stored()
        themeID = stored.themeID
        accentMode = stored.accentMode
        customAccentHex = stored.customAccentHex
        fontChoice = stored.fontChoice
        nowPlayingStyle = stored.nowPlayingStyle
        showsLayout = stored.showsLayout
        showsSort = stored.showsSort
        badgeStyle = stored.badgeStyle
        density = stored.density
        showDescriptions = stored.showDescriptions
        swipeLeading = stored.swipeLeading
        swipeTrailing = stored.swipeTrailing
        playerButtons = stored.playerButtons
        tabOrder = stored.tabOrder
        hiddenTabs = stored.hiddenTabs
        startTab = stored.startTab
        miniShowsForward = stored.miniShowsForward
        miniShowsProgress = stored.miniShowsProgress
        miniSubtitle = stored.miniSubtitle
        hapticsOn = stored.hapticsOn
    }

    private func save(_ key: String, _ value: Any) {
        defaults.set(value, forKey: "aux.\(key)")
    }

    var theme: AuxTheme { AuxTheme.named(themeID) }

    var accent: Color {
        switch accentMode {
        case .theme: theme.accent
        case .custom: Color(hex: customAccentHex)
        case .artwork: artworkAccent ?? theme.accent
        }
    }

    var visibleTabs: [AppTab] {
        tabOrder.filter { !hiddenTabs.contains($0) }
    }

    func setCustomAccent(_ color: Color) {
        customAccentHex = color.hexValue
        accentMode = .custom
    }
}

// MARK: Colors every screen uses

extension Color {
    @MainActor static var auxRed: Color { Appearance.shared.accent }
    @MainActor static var auxBackground: Color { Appearance.shared.theme.background }
    @MainActor static var auxSurface: Color { Appearance.shared.theme.surface }

    /// Header gradients: full strength on dark themes, a soft wash on light ones.
    @MainActor static func auxHeaderTint(_ tint: Color) -> Color {
        Appearance.shared.theme.isLight ? tint.opacity(0.28) : tint
    }

    init(hex: Int) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    var hexValue: Int {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
        func byte(_ v: CGFloat) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
        return (byte(r) << 16) | (byte(g) << 8) | byte(b)
    }
}

/// Small helper so headers sit on the theme background with the artwork color on top.
struct HeaderBackground: View {
    let tint: Color
    var height: CGFloat = 520

    var body: some View {
        ZStack(alignment: .top) {
            Color.auxBackground
            LinearGradient(colors: [Color.auxHeaderTint(tint), Color.auxHeaderTint(tint).opacity(0.6), .clear],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: height)
        }
        .ignoresSafeArea()
    }
}
