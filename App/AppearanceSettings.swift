import SwiftUI
import UIKit

struct AppearanceSettingsView: View {
    @Bindable private var appearance = Appearance.shared

    private let accentPresets: [Int] = [0xFA2D48, 0xFF7A1A, 0xF5C542, 0x34C759, 0x2BC5B4, 0x0A84FF, 0x7D5CFF, 0xFF4FA3]

    var body: some View {
        Form {
            Section("Theme") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 12)], spacing: 14) {
                    ForEach(AuxTheme.all) { theme in
                        Button {
                            withAnimation(.easeInOut(duration: 0.25)) { appearance.themeID = theme.id }
                        } label: {
                            VStack(spacing: 6) {
                                ZStack(alignment: .bottomTrailing) {
                                    RoundedRectangle(cornerRadius: 14)
                                        .fill(theme.background)
                                        .frame(height: 64)
                                        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(
                                            appearance.themeID == theme.id ? Color.auxRed : Color.primary.opacity(0.15),
                                            lineWidth: appearance.themeID == theme.id ? 3 : 1))
                                    Circle().fill(theme.accent).frame(width: 18, height: 18).padding(8)
                                }
                                Text(theme.name).font(.caption.weight(.semibold)).lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(theme.name)
                        .accessibilityAddTraits(appearance.themeID == theme.id ? .isSelected : [])
                    }
                }
                .padding(.vertical, 6)
            }

            Section {
                Picker("Accent", selection: $appearance.accentMode) {
                    ForEach(AccentMode.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                if appearance.accentMode == .custom {
                    HStack(spacing: 10) {
                        ForEach(accentPresets, id: \.self) { hex in
                            Button {
                                appearance.customAccentHex = hex
                            } label: {
                                Circle().fill(Color(hex: hex))
                                    .frame(width: 28, height: 28)
                                    .overlay(Circle().strokeBorder(Color.primary, lineWidth: appearance.customAccentHex == hex ? 2.5 : 0))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Accent color \(hex)")
                        }
                    }
                    ColorPicker("Any Color", selection: Binding(get: { Color(hex: appearance.customAccentHex) },
                                                               set: { appearance.setCustomAccent($0) }),
                                supportsOpacity: false)
                }
            } header: {
                Text("Accent Color")
            } footer: {
                Text(appearance.accentMode == .artwork
                     ? "Buttons and highlights take their color from whatever is playing. Gray artwork falls back to the theme's color."
                     : "Used for buttons, badges and highlights everywhere.")
            }

            Section("Font") {
                Picker("Font", selection: $appearance.fontChoice) {
                    ForEach(FontChoice.allCases) { Text($0.label).fontDesign($0.design).tag($0) }
                }
                .pickerStyle(.segmented)
            }

            Section {
                Picker("Background", selection: $appearance.nowPlayingStyle) {
                    ForEach(NowPlayingStyle.allCases) { Text($0.label).tag($0) }
                }
            } header: {
                Text("Now Playing")
            } footer: {
                Text("Animated slowly moves colors from the artwork, like Apple Music. It holds still when Reduce Motion is on.")
            }

            Section("Shows Tab") {
                Picker("Layout", selection: $appearance.showsLayout) {
                    ForEach(ShowsLayout.allCases) { Text($0.label).tag($0) }
                }
                Picker("Sort By", selection: $appearance.showsSort) {
                    ForEach(ShowsSort.allCases) { Text($0.label).tag($0) }
                }
                Picker("Badges", selection: $appearance.badgeStyle) {
                    ForEach(BadgeStyle.allCases) { Text($0.label).tag($0) }
                }
            }

            Section("Episode Lists") {
                Picker("Density", selection: $appearance.density) {
                    ForEach(ListDensity.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle("Show Descriptions", isOn: $appearance.showDescriptions)
                    .disabled(appearance.density == .compact)
            }

            Section("Controls") {
                NavigationLink("Swipe Actions") { SwipeSettingsView() }
                NavigationLink("Player Buttons") { PlayerButtonsSettingsView() }
                NavigationLink("Tabs") { TabSettingsView() }
                NavigationLink("Mini Player") { MiniPlayerSettingsView() }
            }

            Section {
                NavigationLink("App Icon") { AppIconSettingsView() }
            }
        }
        .navigationTitle("Appearance")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct SwipeSettingsView: View {
    @Bindable private var appearance = Appearance.shared

    var body: some View {
        Form {
            Section {
                Picker("Swipe Right", selection: $appearance.swipeLeading) {
                    ForEach(SwipeAction.allCases) { Text($0.label).tag($0) }
                }
                Picker("Swipe Left", selection: $appearance.swipeTrailing) {
                    ForEach(SwipeAction.allCases) { Text($0.label).tag($0) }
                }
            } footer: {
                Text("Works on episode lists in show pages and the New tab. A full swipe does the action straight away.")
            }
        }
        .navigationTitle("Swipe Actions")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct PlayerButtonsSettingsView: View {
    @Bindable private var appearance = Appearance.shared

    private var available: [PlayerButton] {
        PlayerButton.allCases.filter { !appearance.playerButtons.contains($0) }
    }

    var body: some View {
        List {
            Section {
                ForEach(appearance.playerButtons) { button in
                    Label(button.label, systemImage: button.icon)
                }
                .onMove { appearance.playerButtons.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { offsets in
                    guard appearance.playerButtons.count - offsets.count >= 1 else { return }
                    appearance.playerButtons.remove(atOffsets: offsets)
                }
            } header: {
                Text("Shown, Left to Right")
            } footer: {
                Text("Up to \(PlayerButton.maxShown). Drag to reorder.")
            }
            if !available.isEmpty {
                Section("More Buttons") {
                    ForEach(available) { button in
                        Button {
                            appearance.playerButtons.append(button)
                        } label: {
                            HStack {
                                Label(button.label, systemImage: button.icon).foregroundStyle(.primary)
                                Spacer()
                                Image(systemName: "plus.circle.fill").foregroundStyle(Color.green)
                            }
                        }
                        .disabled(appearance.playerButtons.count >= PlayerButton.maxShown)
                    }
                }
            }
            Section {
                Button("Reset to Default") { appearance.playerButtons = PlayerButton.defaults }
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("Player Buttons")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct TabSettingsView: View {
    @Bindable private var appearance = Appearance.shared

    var body: some View {
        List {
            Section {
                ForEach(appearance.tabOrder, id: \.self) { tab in
                    HStack {
                        Label(tab.title, systemImage: tab.icon)
                        Spacer()
                        Toggle(tab.title, isOn: Binding(
                            get: { !appearance.hiddenTabs.contains(tab) },
                            set: { visible in
                                if visible {
                                    appearance.hiddenTabs.remove(tab)
                                } else if appearance.visibleTabs.count > 1 {
                                    appearance.hiddenTabs.insert(tab)
                                }
                            }))
                        .labelsHidden()
                    }
                }
                .onMove { appearance.tabOrder.move(fromOffsets: $0, toOffset: $1) }
            } header: {
                Text("Tabs")
            } footer: {
                Text("Drag to reorder, or switch a tab off to hide it. Search always stays in the tab bar.")
            }
            Section {
                Picker("Open On", selection: $appearance.startTab) {
                    ForEach(appearance.visibleTabs, id: \.self) { Text($0.title).tag($0) }
                }
            } footer: {
                Text("The tab Aux shows when it starts.")
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("Tabs")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct MiniPlayerSettingsView: View {
    @Bindable private var appearance = Appearance.shared

    var body: some View {
        Form {
            Section {
                Toggle("Skip Forward Button", isOn: $appearance.miniShowsForward)
                Toggle("Progress Line", isOn: $appearance.miniShowsProgress)
                Picker("Second Line", selection: $appearance.miniSubtitle) {
                    ForEach(MiniSubtitle.allCases) { Text($0.label).tag($0) }
                }
            } footer: {
                Text("The skip button only fits when the tab bar is full size. Current Chapter falls back to the show name when an episode has no chapters.")
            }
        }
        .navigationTitle("Mini Player")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct AppIconSettingsView: View {
    @State private var current = UIApplication.shared.alternateIconName
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 78), spacing: 14)], spacing: 16) {
                    ForEach(AppIconOption.all) { option in
                        Button {
                            choose(option)
                        } label: {
                            VStack(spacing: 6) {
                                Image(option.preview)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(width: 64, height: 64)
                                    .clipShape(.rect(cornerRadius: 14))
                                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(
                                        current == option.iconName ? Color.auxRed : .clear, lineWidth: 3))
                                Text(option.name).font(.caption.weight(.semibold))
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(option.name) icon")
                        .accessibilityAddTraits(current == option.iconName ? .isSelected : [])
                    }
                }
                .padding(.vertical, 6)
            } footer: {
                Text(error ?? "Apps running inside LiveContainer may not be allowed to change their icon. If it doesn't work, nothing else is affected.")
                    .foregroundStyle(error == nil ? Color.secondary : Color.red)
            }
        }
        .navigationTitle("App Icon")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func choose(_ option: AppIconOption) {
        guard UIApplication.shared.supportsAlternateIcons else {
            error = "This copy of Aux can't change its icon. LiveContainer doesn't pass the setting through."
            return
        }
        UIApplication.shared.setAlternateIconName(option.iconName) { failure in
            Task { @MainActor in
                if let failure {
                    error = "The icon couldn't be changed: \(failure.localizedDescription)"
                } else {
                    error = nil
                    current = option.iconName
                }
            }
        }
    }
}
