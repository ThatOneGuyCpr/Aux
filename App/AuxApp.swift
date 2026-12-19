import SwiftUI

extension Color {
    /// Apple Music style red.
    static let auxRed = Color(red: 0.98, green: 0.18, blue: 0.28)
}

@main
struct AuxApp: App {
    @State private var engine = PlayerEngine()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            AudioTestView()
                .environment(engine)
                .tint(.auxRed)
                .preferredColorScheme(.dark)
        }
        .onChange(of: scenePhase) { _, phase in
            engine.scenePhaseChanged(phase)
        }
    }
}
