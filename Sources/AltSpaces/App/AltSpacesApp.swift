import SwiftUI

@main
struct AltSpacesApp: App {
    @StateObject private var state = AppState()
    @StateObject private var updater = Updater.shared

    init() {
        Task { @MainActor in
            ApplicationsMover.offerIfNeeded()
            Accessibility.explainOnFirstLaunch()
        }
    }

    var body: some Scene {
        MenuBarExtra {
            MenuView()
                .environmentObject(state)
                .environmentObject(state.monitor)
                .environmentObject(state.store)
                .environmentObject(updater)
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
