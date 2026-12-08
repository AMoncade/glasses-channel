import SwiftUI

@main
struct GlassesChannelApp: App {
    // Shared with the Siri intent, which may run while no window is open.
    @StateObject private var assistant = Assistant.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView(assistant: assistant)
                .onOpenURL { url in
                    if Pairing.isPairingLink(url) {
                        // The QR code printed by `npm run pair` on the PC.
                        assistant.pair(with: url)
                    } else {
                        // Meta AI calls back here after registration and permission prompts.
                        assistant.glasses.handle(url: url)
                    }
                }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { assistant.becameActive() }
        }
    }
}
