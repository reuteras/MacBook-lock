import AppKit
import ProximityCore
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(BluetoothMonitor.self) private var bluetooth
    @Environment(LockController.self) private var controller
    @Environment(\.openWindow) private var openWindow

    @State private var appleOnly = true
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginItemError: String?

    var body: some View {
        @Bindable var settings = settings
        Form {
            Section("Device") {
                LabeledContent("Following") {
                    if settings.deviceID == nil {
                        Text("None").foregroundStyle(.secondary)
                    } else {
                        HStack {
                            Text(settings.deviceName.isEmpty ? "Unnamed device" : settings.deviceName)
                            Button("Forget") {
                                settings.deviceID = nil
                                settings.deviceName = ""
                            }
                        }
                    }
                }
                Text("""
                    Hold your iPhone or Apple Watch right next to the Mac. It should be at the top \
                    of the list, with the strongest signal.
                    """)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Toggle("Show only Apple devices", isOn: $appleOnly)
                DeviceList(appleOnly: appleOnly)
            }

            Section("When to lock") {
                LabeledContent("Current signal") {
                    HStack {
                        Text(controller.smoothedRSSI.map { "\($0) dBm" } ?? "–")
                            .monospacedDigit()
                        Button("Measure…") { openWindow(id: "measure") }
                            .disabled(settings.deviceID == nil)
                    }
                }
                VStack(alignment: .leading) {
                    Slider(value: lockRSSIBinding, in: -100 ... -50, step: 1) {
                        Text("Lock below")
                    }
                    Text("""
                        Lock when the signal is \(settings.lockRSSI) dBm or weaker. Higher (for example -70) \
                        locks closer to the Mac; lower (for example -90) lets you walk further away.
                        """)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Slider(value: $settings.lockDelay, in: 0 ... 60, step: 1) {
                    Text("After \(Int(settings.lockDelay)) s away")
                }
                Toggle("Also lock when the device is out of range", isOn: $settings.lockWhenSignalLost)
                if settings.lockWhenSignalLost {
                    Slider(value: $settings.signalLostTimeout, in: 10 ... 300, step: 5) {
                        Text("After \(Int(settings.signalLostTimeout)) s without signal")
                    }
                }
            }

            Section("Notifications and log") {
                Toggle("Show a notification when the screen is locked", isOn: $settings.notifyOnLock)
                    .onChange(of: settings.notifyOnLock) { _, enabled in
                        if enabled { Notifier.requestAuthorization() }
                    }
                LabeledContent("Log file") {
                    HStack {
                        Button("Show in Finder") {
                            NSWorkspace.shared.activateFileViewerSelecting([AppLog.file.url])
                        }
                        Button("Open") { NSWorkspace.shared.open(AppLog.file.url) }
                    }
                }
                Text(AppLog.file.url.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            Section("Emergency override") {
                Text("""
                    If MacBook Lock ever locks the Mac when it should not, create a folder (or file) \
                    named **\(OverrideSwitch.name)** at the top level of iCloud Drive, for example from \
                    the Files app on your iPhone. While it exists, the app never locks automatically. \
                    It checks right before every lock.
                    """)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                LabeledContent("Status") {
                    switch controller.overrideState {
                    case .inactive:
                        Text("Not present: locking allowed").foregroundStyle(.secondary)
                    case .active:
                        Text("Present: automatic locking off").foregroundStyle(.red)
                    case .unreadable(let reason):
                        Text("Cannot check: \(reason)")
                            .foregroundStyle(.orange)
                            .multilineTextAlignment(.trailing)
                    }
                }
            }

            Section("General") {
                Toggle("Enabled", isOn: $settings.isEnabled)
                Toggle("Open at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        setLaunchAtLogin(enabled)
                    }
                if let loginItemError {
                    Text(loginItemError).font(.caption).foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 480, height: 720)
        .onAppear { bluetooth.beginDiscovery() }
        .onDisappear { bluetooth.endDiscovery() }
    }

    private var lockRSSIBinding: Binding<Double> {
        Binding(
            get: { Double(settings.lockRSSI) },
            set: { settings.lockRSSI = Int($0) }
        )
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginItemError = nil
        } catch {
            loginItemError = error.localizedDescription
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }
}

private struct DeviceList: View {
    let appleOnly: Bool
    @Environment(AppSettings.self) private var settings
    @Environment(BluetoothMonitor.self) private var bluetooth

    var body: some View {
        let devices = bluetooth.nearbyDevices.filter { !appleOnly || $0.isApple }
        if devices.isEmpty {
            HStack {
                ProgressView().controlSize(.small)
                Text("Looking for devices…").foregroundStyle(.secondary)
            }
        } else {
            ForEach(devices.prefix(12)) { device in
                HStack {
                    Image(systemName: device.id == settings.deviceID ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(device.id == settings.deviceID ? Color.accentColor : Color.secondary)
                    VStack(alignment: .leading) {
                        Text(device.displayName)
                        Text(device.id.uuidString.prefix(8))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("\(device.rssi) dBm")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Button("Use") {
                        settings.deviceName = device.name ?? ""
                        settings.deviceID = device.id
                    }
                    .disabled(device.id == settings.deviceID)
                }
            }
        }
    }
}
