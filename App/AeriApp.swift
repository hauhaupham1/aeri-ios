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
            case .active:
                Library.shared.work()
                Task { await Account.shared.wake() }
            case .background: Player.shared.store()
            default: break
            }
        }
    }
}

