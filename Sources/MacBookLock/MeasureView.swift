import ProximityCore
import SwiftUI

/// A window with the live signal in numbers large enough to read across the room, and a
/// guided measurement that suggests the lock threshold for a chosen spot.
struct MeasureView: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var bluetooth: BluetoothMonitor
    @EnvironmentObject private var controller: LockController
    @EnvironmentObject private var model: MeasureModel

    var body: some View {
        VStack(spacing: 18) {
            liveReading
            Divider()
            phaseView
                .frame(maxWidth: .infinity, minHeight: 190)
        }
        .padding(28)
        .frame(width: 560)
        .onDisappear { model.cancel() }
    }

    // MARK: - Live reading

    private var liveReading: some View {
        VStack(spacing: 4) {
            Text(deviceName)
                .font(.title3)
                .foregroundStyle(.secondary)
            Text(controller.smoothedRSSI.map { "\($0)" } ?? "–")
                .font(.system(size: 150, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(signalColor)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .animation(.default, value: controller.smoothedRSSI)
            Text(signalCaption)
                .font(.title3)
                .foregroundStyle(.secondary)
            Text("Locks at \(settings.lockRSSI) dBm or weaker")
                .font(.headline)
        }
    }

    private var deviceName: String {
        if settings.deviceID == nil { return "No device chosen" }
        if let name = bluetooth.connectedName, !name.isEmpty { return name }
        return settings.deviceName.isEmpty ? "Unnamed device" : settings.deviceName
    }

    private var signalCaption: String {
        guard let rssi = controller.smoothedRSSI else { return "no signal" }
        let configuration = settings.proximityConfiguration
        if rssi <= configuration.lockRSSI { return "dBm · would lock" }
        if rssi >= configuration.presentRSSI { return "dBm · near" }
        return "dBm · close to the threshold"
    }

    private var signalColor: Color {
        guard let rssi = controller.smoothedRSSI else { return .secondary }
        let configuration = settings.proximityConfiguration
        if rssi <= configuration.lockRSSI { return .red }
        if rssi >= configuration.presentRSSI { return .green }
        return .orange
    }

    // MARK: - Measurement

    @ViewBuilder
    private var phaseView: some View {
        switch model.phase {
        case .idle:
            idleView
        case .walkingAway(let secondsLeft):
            countdown(
                title: "Walk to the spot",
                seconds: secondsLeft,
                hint: "A sound plays when measuring starts."
            )
        case .measuring(let secondsLeft):
            countdown(
                title: "Measuring – stand still",
                seconds: secondsLeft,
                hint: "Hold the phone where you normally carry it. Another sound plays when done."
            )
        case .finished(let result):
            resultView(result)
        case .failed(let reason):
            VStack(spacing: 12) {
                Label("No reading", systemImage: "antenna.radiowaves.left.and.right.slash")
                    .font(.title2.bold())
                    .foregroundStyle(.orange)
                Text(reason)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Try Again") { model.start() }
                    .controlSize(.large)
            }
        }
    }

    private var idleView: some View {
        VStack(spacing: 12) {
            Text("""
                Click Measure, then walk to the spot where the Mac should lock. You have 10 seconds \
                to get there; it then measures for 10 seconds. Automatic locking is paused meanwhile.
                """)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                model.start()
            } label: {
                Label("Measure", systemImage: "figure.walk")
                    .font(.title2)
                    .padding(.horizontal, 12)
            }
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(settings.deviceID == nil)
        }
    }

    private func countdown(title: String, seconds: Int, hint: String) -> some View {
        VStack(spacing: 6) {
            Text(title)
                .font(.title.bold())
            Text("\(seconds)")
                .font(.system(size: 90, weight: .bold, design: .rounded))
                .monospacedDigit()
            Text(hint)
                .foregroundStyle(.secondary)
            Button("Cancel") { model.cancel() }
                .keyboardShortcut(.cancelAction)
        }
    }

    private func resultView(_ result: SignalMeasurement.Result) -> some View {
        VStack(spacing: 10) {
            Text("At that spot: \(Int(result.average.rounded())) dBm on average")
                .font(.title2.bold())
            Text("From \(result.minimum) to \(result.maximum) dBm, \(result.sampleCount) readings")
                .foregroundStyle(.secondary)
            Text("Suggested lock threshold: \(result.suggestedLockRSSI) dBm")
                .font(.title3)
            Text("A little above the average, so the Mac locks reliably once you are that far away.")
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack {
                Button("Measure Again") { model.start() }
                Button("Use \(result.suggestedLockRSSI) dBm") {
                    settings.lockRSSI = result.suggestedLockRSSI
                    AppLog.info("Lock threshold set to \(result.suggestedLockRSSI) dBm from measurement")
                }
                .keyboardShortcut(.defaultAction)
                .disabled(settings.lockRSSI == result.suggestedLockRSSI)
            }
            .controlSize(.large)
        }
    }
}
