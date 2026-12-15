import AppKit
import Foundation
import ProximityCore

/// Runs a `SignalMeasurement` with real time and real Bluetooth readings, plays sounds at
/// each step so you know what is happening without looking, and pauses automatic locking
/// while it runs.
@MainActor
@Observable
final class MeasureModel {
    private(set) var phase: SignalMeasurement.Phase = .idle

    @ObservationIgnored private let controller: LockController
    @ObservationIgnored private var measurement = SignalMeasurement(walkDuration: 10, measureDuration: 10)
    @ObservationIgnored private var timer: Timer?

    init(controller: LockController) {
        self.controller = controller
    }

    func start() {
        measurement.start(at: Date())
        controller.isMeasuringSignal = true
        // Raw readings, not the 5-sample average: the measurement does its own averaging.
        controller.onRawReading = { [weak self] rssi in self?.record(rssi) }
        // The timer runs on the main run loop, so its callback is on the main actor.
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        Self.play("Pop")
        publish()
    }

    func cancel() {
        guard measurement.phase.isRunning else { return }
        measurement.cancel()
        stop()
        AppLog.info("Signal measurement cancelled")
    }

    private func record(_ rssi: Int) {
        measurement.record(rssi: rssi, at: Date())
        publish()
    }

    private func tick() {
        if measurement.tick(at: Date()) {
            switch measurement.phase {
            case .measuring:
                Self.play("Tink")
            case .finished(let result):
                Self.play("Glass")
                AppLog.info("Signal measured: average \(Int(result.average.rounded())) dBm, "
                    + "min \(result.minimum), max \(result.maximum), \(result.sampleCount) readings; "
                    + "suggested lock threshold \(result.suggestedLockRSSI) dBm")
                stop()
            case .failed(let reason):
                Self.play("Basso")
                AppLog.warning("Signal measurement failed: \(reason)")
                stop()
            case .idle, .walkingAway:
                break
            }
        }
        publish()
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        controller.onRawReading = nil
        controller.isMeasuringSignal = false
        publish()
    }

    private func publish() {
        if phase != measurement.phase { phase = measurement.phase }
    }

    private static func play(_ name: String) {
        NSSound(named: NSSound.Name(name))?.play()
    }
}
