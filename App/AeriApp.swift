import SwiftUI

@main
struct AeriApp: App {
    @Environment(\.scenePhase) private var phase

    init() {
        try? FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
        Core.start()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .preferredColorScheme(.dark)
                .tint(.accent)
        }
        .onChange(of: phase) { _, now in
            switch now {
            case .active: Library.shared.work()
            case .background: Player.shared.store()
            default: break
            }
        }
    }
}

extension Color {
    static let accent = Color(red: 1, green: 0.38, blue: 0.34)
    static let ground = Color(red: 0.047, green: 0.039, blue: 0.055)
}
