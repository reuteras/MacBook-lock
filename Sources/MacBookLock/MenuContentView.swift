import AppKit
import ProximityCore
import SwiftUI

/// The panel shown when clicking the menu bar icon.
struct MenuContentView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(BluetoothMonitor.self) private var bluetooth
    @Environment(LockController.self) private var controller
    @Environment(UpdateService.self) private var updates
    @Environment(PushoverService.self) private var pushover
    @Environment(PeerLinkService.self) private var peer
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        @Bindable var settings = settings
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: $settings.isEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("MacBook Lock").font(.headline)
                    Text("Version \(updates.versionText)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            .toggleStyle(.switch)

            Divider()

            if settings.deviceID == nil {
                Text("No device chosen. Open Settings and pick your iPhone or Apple Watch.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                LabeledContent("Device", value: deviceName)
                LabeledContent("Status", value: controller.status.text)
                LabeledContent("Connection", value: bluetooth.isConnected ? "Connected" : "Advertisements only")
                if controller.isPaused, let until = controller.pausedUntil {
                    LabeledContent("Paused until", value: until.formatted(date: .omitted, time: .shortened))
                }
                if let last = controller.lastLock {
                    LabeledContent("Last lock") {
                        Text("\(last.date.formatted(date: .omitted, time: .shortened)), \(last.reason.text)")
                            .multilineTextAlignment(.trailing)
                    }
                }
            }

            if settings.peerLockEnabled, peer.isPaired {
                LabeledContent("Windows PC") {
                    Text(peer.status.text)
                        .foregroundStyle(peer.status.isProblem ? Color.orange : Color.primary)
                }
            }

            switch controller.overrideState {
            case .active:
                Label(
                    "Automatic locking is off: \(OverrideSwitch.name) exists in iCloud Drive. "
                        + "Remove it to turn locking back on.",
                    systemImage: "lock.slash"
                )
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            case .unreadable:
                Label(
                    "Cannot check iCloud Drive for the override. See Settings.",
                    systemImage: "exclamationmark.icloud"
                )
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            case .inactive:
                EmptyView()
            }

            if settings.pushoverEnabled, let problem = pushover.connectionProblem {
                Label(
                    "Pushover alerts may not arrive: \(problem). If you use a firewall such as "
                        + "Little Snitch, allow MacBook Lock, then click Send test in Settings.",
                    systemImage: "bell.slash"
                )
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !ScreenLocker.canLockImmediately {
                Label(
                    "This macOS cannot lock the screen immediately. Set Lock Screen › "
                        + "\"Require password\" to Immediately, or the Mac may stay unlocked.",
                    systemImage: "exclamationmark.triangle"
                )
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if bluetooth.managerState == .poweredOff {
                Label("Bluetooth is off", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            } else if bluetooth.authorization == .denied {
                Label(
                    "Bluetooth access denied. Allow it in System Settings › Privacy & Security › Bluetooth.",
                    systemImage: "exclamationmark.triangle"
                )
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let release = updates.available {
                Button {
                    updates.offer(release)
                } label: {
                    Label("Update available: \(release.version.description)", systemImage: "arrow.down.circle")
                }
                .disabled(updates.phase != .idle)
            }

            Divider()

            HStack {
                if controller.isPaused {
                    Button("Resume") { controller.resume() }
                } else {
                    Menu("Pause") {
                        Button("15 minutes") { controller.pause(for: 15 * 60) }
                        Button("1 hour") { controller.pause(for: 60 * 60) }
                        Button("4 hours") { controller.pause(for: 4 * 60 * 60) }
                    }
                    .fixedSize()
                }
                Spacer()
                Button("Lock Now") { controller.lockNow() }
            }

            HStack {
                Button("Settings…") {
                    // A menu bar app is not active by default; bring the window to the front.
                    NSApp.activate()
                    openSettings()
                }
                Button("Measure Signal…") {
                    NSApp.activate()
                    openWindow(id: "measure")
                }
                .disabled(settings.deviceID == nil)
                Spacer()
                Button("Quit") { controller.quit() }
            }

            CheckForUpdatesButton(title: "Check for Updates…")
        }
        .padding(14)
        .frame(width: 300)
    }

    private var deviceName: String {
        if let name = bluetooth.connectedName, !name.isEmpty { return name }
        return settings.deviceName.isEmpty ? "Unnamed device" : settings.deviceName
    }
}
