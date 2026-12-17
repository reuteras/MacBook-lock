import ProximityCore
import SwiftUI

@main
struct MacBookLockApp: App {
    @State private var settings: AppSettings
    @State private var bluetooth: BluetoothMonitor
    @State private var controller: LockController
    @State private var measure: MeasureModel
    @State private var pushover: PushoverService
    @State private var updates: UpdateService
    @State private var peer: PeerLinkService

    init() {
        let settings = AppSettings()
        let bluetooth = BluetoothMonitor()
        let pushover = PushoverService()
        let peer = PeerLinkService(settings: settings)
        let controller = LockController(settings: settings, bluetooth: bluetooth, pushover: pushover, peer: peer)
        _peer = State(initialValue: peer)
        _pushover = State(initialValue: pushover)
        _updates = State(initialValue: UpdateService(settings: settings))
        _settings = State(initialValue: settings)
        _bluetooth = State(initialValue: bluetooth)
        _controller = State(initialValue: controller)
        _measure = State(initialValue: MeasureModel(controller: controller))
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContentView()
                .environment(settings)
                .environment(bluetooth)
                .environment(controller)
                .environment(updates)
                .environment(pushover)
                .environment(peer)
        } label: {
            Image(systemName: menuBarSymbol)
        }
        .menuBarExtraStyle(.window)

        // The standard macOS Settings window (also opened with Command-comma).
        Settings {
            SettingsView()
                .environment(settings)
                .environment(bluetooth)
                .environment(controller)
                .environment(pushover)
                .environment(updates)
                .environment(peer)
        }

        Window("Measure Signal", id: "measure") {
            MeasureView()
                .environment(settings)
                .environment(bluetooth)
                .environment(controller)
                .environment(measure)
        }
        .windowResizability(.contentSize)
    }

    private var menuBarSymbol: String {
        if controller.overrideState.blocksLocking { return "lock.slash" }
        guard controller.isActive else { return "lock.open" }
        switch controller.status {
        case .near: return "lock.shield"
        case .far: return "figure.walk"
        case .searching, .lost: return "antenna.radiowaves.left.and.right.slash"
        }
    }
}

extension ProximityStatus {
    var text: String {
        switch self {
        case .searching: return "Searching…"
        case .near(let rssi): return "Near (\(rssi) dBm)"
        case .far(let rssi): return "Away (\(rssi) dBm)"
        case .lost: return "Out of range"
        }
    }
}
