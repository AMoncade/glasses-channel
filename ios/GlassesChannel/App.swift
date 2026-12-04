import MWDATCore
import SwiftUI

@main
struct GlassesChannelApp: App {
    @StateObject private var assistant: Assistant
    @Environment(\.scenePhase) private var scenePhase

    init() {
        var configureError: String?
        do {
            try Wearables.configure()
        } catch {
            configureError = error.localizedDescription
        }
        _assistant = StateObject(wrappedValue: Assistant(configureError: configureError))
    }

    var body: some Scene {
        WindowGroup {
            ContentView(assistant: assistant)
                // Meta AI calls back here after registration and permission prompts.
                .onOpenURL { url in assistant.glasses.handle(url: url) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { assistant.becameActive() }
        }
    }
}
