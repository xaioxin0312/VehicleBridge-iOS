import Foundation

/// One RSSI observation displayed in the Bluetooth waveform.
struct BleRSSISample: Equatable, Sendable {
    let time: Double
    let rssi: Int
}

/// Bounded foreground RSSI history. Keeps at most ten minutes or 1200 samples,
/// whichever is smaller. Pure value type so contract tests do not need UIKit.
struct BleRSSIWaveform: Equatable, Sendable {
    static let maximumAge: Double = 600
    static let maximumSamples = 1200

    private(set) var samples: [BleRSSISample] = []
    private(set) var lastSampleTime: Double?

    static func isValidRSSI(_ rssi: Int) -> Bool {
        (-110 ... -1).contains(rssi)
    }

    /// Returns false for invalid samples and never mutates existing history on
    /// rejected input. A backwards clock starts a fresh window so old points
    /// cannot be drawn as if they were recent.
    @discardableResult
    mutating func append(time: Double, rssi: Int) -> Bool {
        guard time.isFinite, time >= 0, Self.isValidRSSI(rssi) else { return false }
        if let last = lastSampleTime, time < last {
            samples.removeAll(keepingCapacity: true)
        }
        prune(now: time)
        samples.append(BleRSSISample(time: time, rssi: rssi))
        lastSampleTime = time
        if samples.count > Self.maximumSamples {
            samples.removeFirst(samples.count - Self.maximumSamples)
        }
        return true
    }

    mutating func prune(now: Double) {
        guard now.isFinite, now >= 0 else { return }
        let cutoff = now - Self.maximumAge
        samples.removeAll { $0.time < cutoff }
        lastSampleTime = samples.last?.time
    }

    mutating func clear() {
        samples.removeAll(keepingCapacity: false)
        lastSampleTime = nil
    }
}
