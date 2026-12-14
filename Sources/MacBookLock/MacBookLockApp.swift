import ProximityCore
import SwiftUI

@main
struct MacBookLockApp: App {
    @StateObject private var settings: AppSettings
    @StateObject private var bluetooth: BluetoothMonitor
    @StateObject private var controller: LockController
    @StateObject private var measure: MeasureModel

    init() {
        let settings = AppSettings()
        let bluetooth = BluetoothMonitor()
        let controller = LockController(settings: settings, bluetooth: bluetooth)
        _settings = StateObject(wrappedValue: settings)
        _bluetooth = StateObject(wrappedValue: bluetooth)
        _controller = StateObject(wrappedValue: controller)
        _measure = StateObject(wrappedValue: MeasureModel(bluetooth: bluetooth, controller: controller))
    }

    var body: some Scene {
        MenuBarExtra {
            MenuContentView()
                .environmentObject(settings)
                .environmentObject(bluetooth)
                .environmentObject(controller)
        } label: {
            Image(systemName: menuBarSymbol)
        }
        .menuBarExtraStyle(.window)

        Window("MacBook Lock Settings", id: "settings") {
            SettingsView()
                .environmentObject(settings)
                .environmentObject(bluetooth)
                .environmentObject(controller)
        }
        .windowResizability(.contentSize)

        Window("Measure Signal", id: "measure") {
            MeasureView()
                .environmentObject(settings)
                .environmentObject(bluetooth)
                .environmentObject(controller)
                .environmentObject(measure)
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
