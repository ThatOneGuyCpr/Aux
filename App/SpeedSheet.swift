import SwiftUI

/// Playback speed in tenths, from Now Playing.
struct SpeedSheet: View {
    @Environment(PlayerEngine.self) private var engine
    @Environment(\.dismiss) private var dismiss

    private var podcast: Podcast? { engine.current?.podcast }

    var body: some View {
        let speed = Binding(get: { engine.rate }, set: { engine.setRate($0) })
        VStack(spacing: 20) {
            HStack {
                step(-0.1, "minus")
                Text(formatSpeed(engine.rate))
                    .font(.system(size: 52, weight: .heavy, design: .rounded).monospacedDigit())
                    .contentTransition(.numericText())
                    .animation(.snappy(duration: 0.2), value: engine.rate)
                    .frame(maxWidth: .infinity)
                step(0.1, "plus")
            }
            Slider(value: speed, in: 0.5...3, step: 0.1) { Text("Speed") } minimumValueLabel: {
                Text("0.5×").font(.caption)
            } maximumValueLabel: {
                Text("3×").font(.caption)
            }
            .tint(Color.auxRed)
            .sensoryFeedback(.selection, trigger: engine.rate)

            HStack(spacing: 6) {
                ForEach(PlayerEngine.speedPresets, id: \.self) { preset in
                    let on = abs(engine.rate - preset) < 0.01
                    Button(formatSpeed(preset)) { engine.setRate(preset) }
                        .font(.footnote.weight(.bold).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                        .background(Capsule().fill(on ? Color.primary : Color.primary.opacity(0.1)))
                        .foregroundStyle(on ? Color(uiColor: .systemBackground) : Color.primary)
                }
            }
            .buttonStyle(.plain)

            if let podcast {
                Toggle(isOn: Binding(get: { podcast.customSpeed != nil }, set: { on in
                    let usual = podcast.isAudiobook ? engine.bookRate : engine.globalRate
                    let now = engine.rate
                    podcast.customSpeed = on ? now : nil
                    if !on { engine.setRate(usual) }
                })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Only for \(podcast.displayTitle)").font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(podcast.customSpeed != nil ? "Everything else keeps its own speed"
                             : podcast.isAudiobook ? "Off: this is the speed for all books" : "Off: this is the speed for all podcasts")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .tint(Color.auxRed)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 34)
        .padding(.bottom, 16)
        .presentationDetents([.height(340), .medium])
        .presentationDragIndicator(.visible)
    }

    private func step(_ amount: Float, _ icon: String) -> some View {
        Button { engine.setRate(engine.rate + amount) } label: {
            Image(systemName: icon).font(.title2.weight(.bold)).frame(width: 56, height: 56)
                .background(Circle().fill(Color.primary.opacity(0.1)))
        }
        .buttonStyle(.plain)
        .disabled(amount < 0 ? engine.rate <= 0.5 : engine.rate >= 3)
        .accessibilityLabel(amount < 0 ? "Slower" : "Faster")
    }
}

/// A speed row for settings screens.
struct SpeedStepper: View {
    @Binding var speed: Float

    var body: some View {
        Stepper(value: Binding(get: { Double(speed) }, set: { speed = PlayerEngine.cleanSpeed(Float($0)) }), in: 0.5...3, step: 0.1) {
            LabeledContent("Speed", value: formatSpeed(speed))
        }
    }
}
