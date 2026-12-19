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
    @State private var showDeviceList = false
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
                            Button(showDeviceList ? "Hide List" : "Change…") {
                                showDeviceList.toggle()
                            }
                            Button("Forget") {
                                settings.deviceID = nil
                                settings.deviceName = ""
                            }
                        }
                    }
                }
                // The list is hidden once a device is chosen: its length changes as devices
                // come and go, which would move the settings below it while you use them.
                if settings.deviceID == nil || showDeviceList {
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
            }
            .onChange(of: settings.deviceID) { _, _ in showDeviceList = false }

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

            Section("Windows PC") {
                PeerLockSettings()
            }

            Section("Pushover: iPhone and Apple Watch") {
                PushoverSettings()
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

            Section("Updates") {
                UpdateSettings()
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

private struct PushoverSettings: View {
    @Environment(AppSettings.self) private var settings
    @Environment(LockController.self) private var controller
    @Environment(PushoverService.self) private var pushover

    @State private var userKey = ""
    @State private var appToken = ""
    @State private var result: String?
    @State private var resultIsError = false
    @State private var isSending = false

    var body: some View {
        @Bindable var settings = settings
        Toggle("Send a Pushover notification when the screen is locked", isOn: $settings.pushoverEnabled)
            .onAppear {
                userKey = pushover.userKey
                appToken = pushover.appToken
            }
        Text("""
            Shows on your iPhone and Apple Watch, even when you are away from the Mac. Sent after \
            the screen is locked, never before, and also when the iCloud override stops a lock. \
            Your user key is on the [Pushover](https://pushover.net) front page once you log in; \
            [create an application](https://pushover.net/apps/build) (for example "MacBook Lock") \
            to get an application token. Both are stored in your login keychain.
            """)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        Picker("Priority", selection: $settings.pushoverPriority) {
            ForEach(Pushover.Priority.allCases, id: \.self) { priority in
                Text(priority.label).tag(priority)
            }
        }
        SecureField("User key", text: $userKey)
        SecureField("Application token", text: $appToken)
        HStack {
            Button("Save keys") {
                let saved = pushover.saveKeys(appToken: appToken, userKey: userKey)
                let refused = "The keychain refused to save the keys, so the old ones are still in use. See the log."
                show(saved ? "Keys saved." : refused, error: !saved)
            }
            .disabled(!keysValid || !keysChanged)
            Button("Send test") {
                isSending = true
                result = nil
                Task {
                    let outcome = await controller.sendPushoverTest()
                    isSending = false
                    show(outcome == .sent ? "Test sent. Check your iPhone or Apple Watch."
                        : "Not sent: \(PushoverService.describe(outcome))", error: outcome != .sent)
                }
            }
            .disabled(!pushover.hasKeys || keysChanged || isSending)
            if isSending { ProgressView().controlSize(.small) }
        }
        if let result {
            Text(result)
                .font(.caption)
                .foregroundStyle(resultIsError ? Color.red : Color.secondary)
        } else if !userKey.isEmpty || !appToken.isEmpty, !keysValid {
            Text("Each key is 30 letters and digits.").font(.caption).foregroundStyle(.orange)
        } else if settings.pushoverEnabled, let problem = pushover.connectionProblem {
            Text("Problem: \(problem)")
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        } else if settings.pushoverEnabled, !pushover.hasKeys {
            Text("Add your user key and application token to send notifications.")
                .font(.caption)
                .foregroundStyle(.orange)
        }
    }

    private var trimmedKeys: (user: String, token: String) {
        (
            userKey.trimmingCharacters(in: .whitespacesAndNewlines),
            appToken.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private var keysValid: Bool {
        Pushover.isValidKey(trimmedKeys.user) && Pushover.isValidKey(trimmedKeys.token)
    }

    private var keysChanged: Bool {
        trimmedKeys.user != pushover.userKey || trimmedKeys.token != pushover.appToken
    }

    private func show(_ message: String, error: Bool) {
        result = message
        resultIsError = error
    }
}

private struct DeviceList: View {
    let appleOnly: Bool
    @Environment(AppSettings.self) private var settings
    @Environment(BluetoothMonitor.self) private var bluetooth

    var body: some View {
        let devices = bluetooth.nearbyDevices.filter { !appleOnly || $0.isApple }
        // Fixed height, so the sections below stay put however many devices are nearby.
        ScrollView {
            if devices.isEmpty {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Looking for devices…").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(devices.prefix(12)) { device in
                        row(device)
                    }
                }
            }
        }
        .frame(height: 200)
    }

    private func row(_ device: BluetoothMonitor.Device) -> some View {
        HStack {
            Image(systemName: device.id == settings.deviceID ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(device.id == settings.deviceID ? Color.accentColor : Color.secondary)
            VStack(alignment: .leading) {
                Text(device.displayName)
                Text(device.id.uuidString.prefix(8))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if !device.isApple {
                    Text("Not an Apple device: easier for others to imitate")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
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

private struct UpdateSettings: View {
    @Environment(AppSettings.self) private var settings
    @Environment(UpdateService.self) private var updates

    var body: some View {
        @Bindable var settings = settings
        Toggle("Check for new versions once a day", isOn: $settings.checkForUpdates)
            .onChange(of: settings.checkForUpdates) { _, enabled in
                if enabled { Task { await updates.checkIfDue() } }
            }
        Text("""
            Asks GitHub for the latest release. Nothing is downloaded or installed until you \
            click Install in the message that offers the new version.
            """)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        LabeledContent("Installed version") {
            Text(updates.versionText).textSelection(.enabled)
        }
        LabeledContent("Last check") {
            if let last = settings.lastUpdateCheck {
                Text(last.formatted(date: .abbreviated, time: .shortened))
            } else {
                Text("Never").foregroundStyle(.secondary)
            }
        }
        if let release = updates.available {
            LabeledContent("Available") {
                Button("Install \(release.version.description)…") { updates.offer(release) }
                    .disabled(updates.phase != .idle)
            }
        }
        if !settings.skippedVersion.isEmpty {
            LabeledContent("Skipped version") {
                HStack {
                    Text(settings.skippedVersion)
                    Button("Forget") { settings.skippedVersion = "" }
                }
            }
        }
        CheckForUpdatesButton(title: "Check Now")
        if let error = updates.lastError {
            Text(error).font(.caption).foregroundStyle(.orange)
        }
    }
}

/// Starts a check the user asked for, with a spinner while the updater is busy.
struct CheckForUpdatesButton: View {
    @Environment(UpdateService.self) private var updates
    let title: String

    var body: some View {
        HStack {
            Button(title) { Task { await updates.check(userInitiated: true) } }
                .disabled(updates.phase != .idle)
            if updates.phase != .idle {
                ProgressView().controlSize(.small)
                Text(updates.phase.text).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
