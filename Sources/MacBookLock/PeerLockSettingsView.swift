import SwiftUI

extension PeerLinkService.LinkStatus {
    var text: String {
        switch self {
        case .off: "Off"
        case .connecting: "Connecting…"
        case .responding: "Connected"
        case .notResponding: "Not responding"
        case .lockFailed: "The PC did not lock"
        case .lockUnconfirmed: "The PC did not confirm the lock"
        case .paused(let until): "PC paused until \(until.formatted(date: .omitted, time: .shortened))"
        }
    }

    var isProblem: Bool {
        self == .notResponding || self == .lockFailed || self == .lockUnconfirmed
    }

    var isPaused: Bool {
        if case .paused = self { return true }
        return false
    }
}

/// Settings → Windows PC (spec §11.3).
struct PeerLockSettings: View {
    @Environment(AppSettings.self) private var settings
    @Environment(PeerLinkService.self) private var peer
    @State private var showPairing = false
    @State private var confirmRemove = false

    var body: some View {
        @Bindable var settings = settings
        Toggle("Lock my Windows PC when MacBook Lock locks this Mac", isOn: $settings.peerLockEnabled)
            .sheet(isPresented: $showPairing) {
                PeerPairingView().environment(peer)
            }
            .confirmationDialog("Remove the paired PC?", isPresented: $confirmRemove) {
                Button("Remove", role: .destructive) { peer.unpair() }
            } message: {
                Text("The key is deleted from this Mac. Remove the Mac in the agent on the PC as well.")
            }
        Text("""
            Needs MacBook Lock Agent on the PC, on the same local network. The PC locks only when \
            this app locks the Mac (walking away, or Lock Now), never when you lock the Mac yourself \
            or it sleeps. Messages are encrypted with a key that only this Mac and the PC have.
            """)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        if settings.peerLockEnabled {
            if peer.isPaired {
                LabeledContent("PC", value: settings.peerHost)
                LabeledContent("Status") {
                    Text(peer.status.text).foregroundStyle(peer.status.isProblem ? Color.orange : Color.primary)
                }
                if let lastAck = peer.lastAck {
                    LabeledContent("Last answer", value: lastAck.formatted(date: .omitted, time: .standard))
                }
                HStack {
                    Button("Send test") { peer.sendTest() }
                        .disabled(peer.status == .off)
                    Button("Pair again…") { showPairing = true }
                    Spacer()
                    Button("Remove…", role: .destructive) { confirmRemove = true }
                }
            } else {
                Button("Pair with a Windows PC…") { showPairing = true }
            }
        }
    }
}

/// The pairing sheet: address, then the comparison code (spec §9.2).
struct PeerPairingView: View {
    @Environment(PeerLinkService.self) private var peer
    @Environment(\.dismiss) private var dismiss
    @State private var host = ""
    @State private var inputError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Pair with a Windows PC").font(.headline)
            content
        }
        .padding(20)
        .frame(width: 440)
        .onDisappear {
            if peer.pairing?.isInProgress == true { peer.cancelPairing() }
            peer.pairing = nil
        }
    }

    @ViewBuilder private var content: some View {
        switch peer.pairing {
        case nil:
            Text("""
                1. On the PC, click the MacBook Lock Agent icon in the notification area and choose \
                **Pair with Mac…**. It shows the PC's name and address.
                2. Type the name or address here and click Pair within 2 minutes.
                """)
                .fixedSize(horizontal: false, vertical: true)
            TextField("PC name or IP address", text: $host)
                .onSubmit(start)
            if let inputError {
                Text(inputError).font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Pair", action: start)
                    .keyboardShortcut(.defaultAction)
                    .disabled(host.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        case .contacting(let target):
            HStack {
                ProgressView().controlSize(.small)
                Text("Contacting \(target)…")
            }
            cancelRow
        case .compare(let code):
            Text("Check that the PC shows exactly the same code:")
            Text(code)
                .font(.system(size: 44, weight: .semibold, design: .monospaced))
                .frame(maxWidth: .infinity)
                .textSelection(.disabled)
            Text("""
                Click Codes match only if every digit is the same. Different codes mean another \
                device got in between: click Codes differ.
                """)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            // No default button: the user must choose with the mouse after comparing.
            HStack {
                Button("Codes differ") { peer.confirmCode(false) }
                Spacer()
                Button("Codes match") { peer.confirmCode(true) }
            }
        case .waitingForPC:
            HStack {
                ProgressView().controlSize(.small)
                Text("Now click Codes match on the PC as well.")
            }
            cancelRow
        case .paired:
            Label("Paired", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            Text("The PC now locks when MacBook Lock locks this Mac.")
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Close") { dismiss() }
                Button("Try Again") { peer.pairing = nil }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private var cancelRow: some View {
        HStack {
            Spacer()
            Button("Cancel") {
                peer.cancelPairing()
                dismiss()
            }
        }
    }

    private func start() {
        inputError = peer.startPairing(hostText: host)
    }
}
