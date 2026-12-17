import SwiftUI

@main
struct AltSpacesApp: App {
    @StateObject private var state = AppState()

    var body: some Scene {
        MenuBarExtra {
            MenuView()
                .environmentObject(state)
                .environmentObject(state.monitor)
                .environmentObject(state.store)
        } label: {
            MenuBarLabel()
                .environmentObject(state.monitor)
                .environmentObject(state.store)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environmentObject(SettingsStore.shared)
                .environmentObject(state.provisioner)
                .environmentObject(state.monitor)
        }
    }
}
