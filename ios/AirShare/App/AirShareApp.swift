import SwiftUI

@main
struct AirShareApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
                .tint(Hud.primary)
                .onOpenURL { url in
                    // "Open in Air Share" from another app's share sheet.
                    if url.isFileURL { model.add([url], removeSource: url.path.contains("/Inbox/")) }
                }
                .onChange(of: phase, initial: true) { _, value in
                    if value == .active { model.setActive(true) }
                    if value == .background { model.setActive(false) }
                }
        }
    }
}
