import AppKit
import Foundation
import ProximityCore

/// Looks for a new release on GitHub and, when the user says yes, has `UpdateInstaller`
/// install it. Nothing is downloaded before the user clicks Install.
@MainActor
@Observable
final class UpdateService {
    enum Phase: Equatable {
        case idle
        case checking
        case downloading
        case installing

        var text: String {
            switch self {
            case .idle: return ""
            case .checking: return "Checking…"
            case .downloading: return "Downloading…"
            case .installing: return "Installing…"
            }
        }
    }

    private(set) var phase: Phase = .idle
    /// A newer release found by the last check.
    private(set) var available: UpdateCheck.Release?
    private(set) var lastError: String?
    let currentVersion: String
    /// CFBundleVersion: the run number of the release workflow that built this copy.
    let currentBuild: String
    /// "0.3.0 (42)", as shown in the menu and in Settings.
    var versionText: String { "\(currentVersion) (\(currentBuild))" }

    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private var loop: Task<Void, Never>?

    private static let checkInterval: TimeInterval = 24 * 60 * 60

    init(settings: AppSettings) {
        self.settings = settings
        currentVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
        currentBuild = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        loop = Task { [weak self] in
            // Give Bluetooth and the rest of the app a moment before the first check.
            try? await Task.sleep(for: .seconds(30))
            while !Task.isCancelled {
                await self?.checkIfDue()
                try? await Task.sleep(for: .seconds(60 * 60))
            }
        }
    }

    /// The automatic check: only when turned on, and at most once a day.
    func checkIfDue() async {
        guard settings.checkForUpdates, phase == .idle else { return }
        if let last = settings.lastUpdateCheck, Date().timeIntervalSince(last) < Self.checkInterval { return }
        await check(userInitiated: false)
    }

    /// Asks GitHub for the latest release. A check the user started always shows its result;
    /// the automatic one stays quiet unless there is a version the user has not skipped.
    func check(userInitiated: Bool) async {
        guard phase == .idle else { return }
        phase = .checking
        lastError = nil
        AppLog.info("Checking GitHub for a new version (running \(currentVersion))")
        let result: Result<UpdateCheck.Release, Error>
        do {
            result = .success(try await UpdateInstaller.fetchLatestRelease())
        } catch {
            result = .failure(error)
        }
        phase = .idle
        settings.lastUpdateCheck = Date()

        switch result {
        case .failure(let error):
            let message = Self.describe(error)
            lastError = message
            AppLog.warning("Update check failed: \(message)")
            if userInitiated { showError("Could not check for updates", message) }
        case .success(let release) where UpdateCheck.isNewer(release, than: currentVersion):
            available = release
            AppLog.info("Update available: \(release.version)")
            if userInitiated || release.version.description != settings.skippedVersion {
                offer(release)
            } else {
                AppLog.info("Version \(release.version) was skipped; not offering it again")
            }
        case .success(let release):
            available = nil
            AppLog.info("No update: \(release.version) is the latest release")
            if userInitiated {
                showMessage("MacBook Lock is up to date", "Version \(currentVersion) is the newest release.")
            }
        }
    }

    /// Shows the release and asks whether to install it.
    func offer(_ release: UpdateCheck.Release) {
        let alert = NSAlert()
        alert.messageText = "MacBook Lock \(release.version) is available"
        alert.informativeText = """
            You have version \(currentVersion). Install the new version now? MacBook Lock quits, \
            the new version replaces it and opens again.
            """
        alert.addButton(withTitle: "Install and Restart")
        alert.addButton(withTitle: "Later")
        alert.addButton(withTitle: "Skip This Version")
        alert.accessoryView = Self.notesView(release.notes)
        NSApp.activate()
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            Task { await install(release) }
        case .alertThirdButtonReturn:
            settings.skippedVersion = release.version.description
            AppLog.info("User skipped version \(release.version)")
        default:
            AppLog.info("User postponed the update to \(release.version)")
        }
    }

    // MARK: - Installing

    private func install(_ release: UpdateCheck.Release) async {
        guard phase == .idle else { return }
        phase = .downloading
        lastError = nil
        AppLog.event("Installing update \(release.version) from \(release.zipURL.absoluteString)")
        var work: URL?
        do {
            let target = try UpdateInstaller.installTarget()
            let directory = try FileManager.default.url(
                for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true
            )
            work = directory
            let newApp = try await UpdateInstaller.download(release, into: directory)
            phase = .installing
            try UpdateInstaller.verify(newApp, release: release)
            try UpdateInstaller.start(newApp: newApp, target: target, work: directory, version: release.version)
            AppLog.event("Update \(release.version) verified; quitting so it can be installed at \(target.path)")
            NSApp.terminate(nil)
        } catch {
            if let work { try? FileManager.default.removeItem(at: work) }
            phase = .idle
            let message = Self.describe(error)
            lastError = message
            AppLog.warning("Update to \(release.version) not installed: \(message)")
            showError("The update was not installed", "\(message)\n\nMacBook Lock \(currentVersion) is unchanged.")
        }
    }

    // MARK: - Helpers

    private static func describe(_ error: Error) -> String {
        if let error = error as? UpdateCheck.CheckError { return error.description }
        return error.localizedDescription
    }

    private static func notesView(_ notes: String) -> NSView {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 420, height: 180))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let text = NSTextView(frame: scroll.bounds)
        text.isEditable = false
        text.autoresizingMask = [.width]
        text.textContainerInset = NSSize(width: 6, height: 6)
        text.font = .systemFont(ofSize: NSFont.systemFontSize)
        let changes = UpdateCheck.changes(fromNotes: notes)
        text.string = changes.isEmpty ? "No release notes." : "What's new:\n\n" + changes
        scroll.documentView = text
        return scroll
    }

    private func showError(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        NSApp.activate()
        alert.runModal()
    }

    private func showMessage(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        NSApp.activate()
        alert.runModal()
    }
}
