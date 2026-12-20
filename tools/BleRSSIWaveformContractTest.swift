import Foundation

@main
struct BleRSSIWaveformContractTest {
    static func main() {
        var checks = 0
        func check(_ condition: Bool, _ label: String) {
            checks += 1
            if !condition { fatalError("\(label): check failed") }
        }

        var waveform = BleRSSIWaveform()
        check(waveform.samples.isEmpty && waveform.lastSampleTime == nil, "starts empty")
        check(!waveform.append(time: 0.0, rssi: 127), "rejects unavailable 127")
        check(!waveform.append(time: 0.0, rssi: -111), "rejects below -110")
        check(!waveform.append(time: 0.0, rssi: 0), "rejects zero")
        check(!waveform.append(time: .nan, rssi: -60), "rejects non-finite time")
        check(!waveform.append(time: -1.0, rssi: -60), "rejects negative time")
        check(waveform.samples.isEmpty, "invalid samples never mutate history")
        check(waveform.append(time: 10.0, rssi: -60), "accepts valid sample")
        check(waveform.append(time: 10.5, rssi: -1), "accepts upper boundary")
        check(waveform.append(time: 11.0, rssi: -110), "accepts lower boundary")
        check(waveform.samples.count == 3 && waveform.lastSampleTime == 11.0, "records every valid sample")

        waveform.clear()
        check(waveform.samples.isEmpty && waveform.lastSampleTime == nil, "clear resets history")

        waveform = BleRSSIWaveform()
        for index in 0..<1300 {
            check(waveform.append(time: Double(index) * 0.5, rssi: -60 - (index % 20)),
                  "append in capacity sweep")
        }
        check(waveform.samples.count == BleRSSIWaveform.maximumSamples,
              "caps at 1200 samples")
        check(waveform.samples.first?.time == 50.0, "age and capacity trim oldest points")
        check(waveform.samples.last?.time == 649.5, "keeps the newest sample")
        check(waveform.lastSampleTime == 649.5, "tracks newest time after trimming")

        waveform = BleRSSIWaveform()
        check(waveform.append(time: 0.0, rssi: -55), "append early sample")
        check(waveform.append(time: 100.0, rssi: -65), "append later sample")
        check(waveform.append(time: 601.0, rssi: -70), "append at ten-minute boundary")
        check(waveform.samples.count == 2, "drops samples older than ten minutes")
        check(waveform.samples.first?.time == 100.0 && waveform.samples.last?.time == 601.0,
              "retains exactly the ten-minute window")

        check(waveform.append(time: 500.0, rssi: -75), "rollback sample is accepted")
        check(waveform.samples.count == 1 && waveform.samples.first?.rssi == -75,
              "backwards clock resets the old window")
        check(waveform.lastSampleTime == 500.0, "tracks rollback time")

        waveform.prune(now: 1201.0)
        check(waveform.samples.isEmpty && waveform.lastSampleTime == nil,
              "prune drops expired samples and clears the timestamp")

        waveform = BleRSSIWaveform()
        check(waveform.append(time: 500.0, rssi: -50), "append negative rollback check")
        check(waveform.append(time: 400.0, rssi: -51), "decreasing time starts a new window")
        check(waveform.samples.count == 1 && waveform.samples.first?.time == 400.0,
              "rollback removes previous window before appending")

        print("PASS BLE RSSI waveform contract checks=\(checks)")
    }
}
