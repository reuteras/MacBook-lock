import Foundation

/// Measures the signal at the spot where the Mac should lock.
///
/// Flow: `start` → a countdown to walk to the spot → a measuring period that collects raw
/// RSSI readings → a result with a suggested lock threshold. Driven by `tick(at:)` and
/// `record(rssi:at:)`; it has no timers of its own, so it can be tested without waiting.
public struct SignalMeasurement: Sendable {
    public struct Result: Equatable, Sendable {
        public let sampleCount: Int
        public let average: Double
        public let minimum: Int
        public let maximum: Int
        /// Lock threshold that makes the Mac lock reliably at the measured spot.
        public let suggestedLockRSSI: Int
    }

    public enum Phase: Equatable, Sendable {
        case idle
        /// Time to walk to the spot. Readings are ignored.
        case walkingAway(secondsLeft: Int)
        /// Readings are being collected.
        case measuring(secondsLeft: Int)
        case finished(Result)
        case failed(reason: String)

        public var isRunning: Bool {
            switch self {
            case .walkingAway, .measuring: return true
            case .idle, .finished, .failed: return false
            }
        }
    }

    /// Seconds to walk to the spot before measuring starts.
    public var walkDuration: TimeInterval
    /// Seconds of measuring.
    public var measureDuration: TimeInterval
    /// dB added to the average for the suggestion. Readings at the spot scatter around the
    /// average; a threshold a little above it means the averaged signal there is reliably
    /// at or below the threshold, so the Mac does lock at that spot.
    public var margin: Int
    /// Range the suggestion is clamped to (the Settings slider's range).
    public var allowedRange: ClosedRange<Int>

    public private(set) var phase: Phase = .idle

    private var startedAt: Date?
    private var samples: [Int] = []

    public init(
        walkDuration: TimeInterval = 10,
        measureDuration: TimeInterval = 10,
        margin: Int = 3,
        allowedRange: ClosedRange<Int> = -100 ... -50
    ) {
        self.walkDuration = max(0, walkDuration)
        self.measureDuration = max(1, measureDuration)
        self.margin = margin
        self.allowedRange = allowedRange
    }

    public mutating func start(at now: Date) {
        startedAt = now
        samples.removeAll()
        phase = .walkingAway(secondsLeft: Self.secondsLeft(walkDuration))
        _ = tick(at: now)
    }

    public mutating func cancel() {
        startedAt = nil
        samples.removeAll()
        phase = .idle
    }

    /// Feed a raw reading. Only counted while measuring; invalid values (0 or above) are ignored.
    public mutating func record(rssi: Int, at now: Date) {
        _ = tick(at: now)
        guard case .measuring = phase, rssi < 0 else { return }
        samples.append(rssi)
    }

    /// Advance the clock. Returns true when the phase changed (for example to play a sound).
    @discardableResult
    public mutating func tick(at now: Date) -> Bool {
        guard let startedAt, phase.isRunning else { return false }
        let previous = phase
        let elapsed = now.timeIntervalSince(startedAt)

        if elapsed < walkDuration {
            phase = .walkingAway(secondsLeft: Self.secondsLeft(walkDuration - elapsed))
        } else if elapsed < walkDuration + measureDuration {
            phase = .measuring(secondsLeft: Self.secondsLeft(walkDuration + measureDuration - elapsed))
        } else {
            phase = finish()
            self.startedAt = nil
        }
        return Self.kind(of: phase) != Self.kind(of: previous)
    }

    private func finish() -> Phase {
        guard let minimum = samples.min(), let maximum = samples.max() else {
            return .failed(reason: """
                No signal from the device at that spot. It is out of range there, so the Mac \
                would lock through the out-of-range rule instead.
                """)
        }
        let average = Double(samples.reduce(0, +)) / Double(samples.count)
        let suggestion = Int((average + Double(margin)).rounded())
        let clamped = min(max(suggestion, allowedRange.lowerBound), allowedRange.upperBound)
        return .finished(Result(
            sampleCount: samples.count,
            average: average,
            minimum: minimum,
            maximum: maximum,
            suggestedLockRSSI: clamped
        ))
    }

    private static func secondsLeft(_ interval: TimeInterval) -> Int {
        max(0, Int(interval.rounded(.up)))
    }

    private static func kind(of phase: Phase) -> Int {
        switch phase {
        case .idle: return 0
        case .walkingAway: return 1
        case .measuring: return 2
        case .finished: return 3
        case .failed: return 4
        }
    }
}
