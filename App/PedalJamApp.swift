import SwiftUI

@main
struct PedalJamApp: App {
    @State private var model = JamModel()

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
                #if os(macOS)
                .frame(minWidth: 420, minHeight: 640)
                #endif
        }
        #if os(macOS)
        Settings {
            AudioSettingsView(model: model)
        }
        #endif
    }
}
