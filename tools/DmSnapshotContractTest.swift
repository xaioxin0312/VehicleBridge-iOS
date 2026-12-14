import Foundation

// swiftc ios/VehicleBridge/Models.swift ios/VehicleBridge/DmSnapshot.swift tools/DmSnapshotContractTest.swift -o /tmp/dm-snapshot-test
@main
struct DmSnapshotContractTest {
    static var checks = 0
    static func check(_ value: @autoclosure () -> Bool, _ message: String) {
        checks += 1
        precondition(value(), message)
    }
    static let base = Date(timeIntervalSince1970: 1_800_000_000)
    static func state(_ metrics: [String: JSONValue], id: String = "CAR-A", source: String = "byd") -> VehicleState {
        VehicleState(schema: "test", vehicleId: id, timestamp: 9_999_999_999, sequence: nil,
                     source: source, metrics: metrics, raw: [:], diagnostics: [], legacy: false)
    }
    static func resolve(_ a: VehicleState?, _ b: VehicleState?, delta: Double = 10) -> DmVehiclePresentation {
        .resolve(mqtt: a, mqttReceivedAt: a == nil ? nil : base,
                 local: b, localReceivedAt: b == nil ? nil : base.addingTimeInterval(delta))
    }
    static func checkLampPresentation() {
        // Exercise production mapping and merging, not a duplicate summary implementation.
        let none = DmVehicleSnapshot.from(state(["lampAbs": .null]))
        check(none.lampsReportedCount == 0 && none.lampsWarningCount == 0, "nil lamps are unreported, not alerts")
        check(!none.lampsKnown && !none.lampsAllNormal, "missing lamps are not a complete normal report")
        check(none.lampsSummary == "告警灯状态尚未上报（0/5）", "no-report summary")

        let oneNormal = DmVehicleSnapshot.from(state(["lampAbs": .integer(0)]))
        check(oneNormal.lampsReportedCount == 1 && oneNormal.lampsWarningCount == 0, "single zero is reported normal")
        check(!oneNormal.lampsKnown && !oneNormal.lampsAllNormal, "single normal lamp leaves four unknown")
        check(oneNormal.lampsSummary == "已上报 1/5 项告警灯 · 已报告项暂无告警", "partial normal summary does not claim all normal")

        let oneWarning = DmVehicleSnapshot.from(state(["lampAbs": .integer(1)]))
        check(oneWarning.lampsReportedCount == 1 && oneWarning.lampsWarningCount == 1, "single warning survives unknown other lamps")
        check(!oneWarning.lampsKnown && !oneWarning.lampsAllNormal, "single warning remains partial")
        check(oneWarning.lampsSummary == "已上报 1/5 项告警灯 · 1 项告警，请查看明细", "partial warning is visible immediately")

        let allNormal = DmVehicleSnapshot.from(state([
            "lampAbs": .integer(0), "lampEps": .integer(0), "lampEsp": .integer(0),
            "lampSrs": .integer(0), "lampSvs": .integer(0)
        ]))
        check(allNormal.lampsReportedCount == 5 && allNormal.lampsWarningCount == 0, "all five zero values are reported")
        check(allNormal.lampsKnown && allNormal.lampsAllNormal, "complete all-off state")
        check(allNormal.lampsSummary == "5 项告警灯已上报 · 全灭", "all-off summary makes no self-test claim")

        let allWarning = DmVehicleSnapshot.from(state([
            "lampAbs": .integer(0), "lampEps": .integer(2), "lampEsp": .integer(0),
            "lampSrs": .integer(-1), "lampSvs": .integer(0)
        ]))
        check(allWarning.lampsReportedCount == 5 && allWarning.lampsWarningCount == 2, "all nonzero integers retain existing warning semantics")
        check(allWarning.lampsKnown && !allWarning.lampsAllNormal, "complete warning state")
        check(allWarning.lampsSummary == "已上报 5/5 项告警灯 · 2 项告警，请查看明细", "complete warning summary")

        let mixed = resolve(state(["lampAbs": .integer(1)], source: "byd"),
                            state(["lampEps": .integer(0)], source: "local")).snapshot
        check(mixed.lampAbs == 1 && mixed.lampEps == 0 && mixed.lampSvs == nil, "source merge preserves warning and unknown values")
        check(mixed.lampsReportedCount == 2 && mixed.lampsWarningCount == 1, "source-merged partial warning counts")
        check(!mixed.lampsKnown && !mixed.lampsAllNormal, "mixed asynchronous partial report remains incomplete")
        check(mixed.lampsSummary == "已上报 2/5 项告警灯 · 1 项告警，请查看明细", "source-merged partial warning summary")
    }
    static func checkWindowPresentation() {
        check(DmVehicleSnapshot.empty.windowsSummary == "--", "empty windows remain unknown")
        let keys = ["windowLf", "windowRf", "windowLr", "windowRr"]
        let cases: [([Int64], String)] = [
            ([-1, -1, -1, -1], "--"),
            ([-65535, -255, -2, -1], "--"),
            ([-1, 0, -1, -1], "已关"),
            ([-1, 1, -1, -1], "开 1 扇"),
            ([0, 0, 0, 0], "已关"),
            ([255, 0, 0, 0], "开 1 扇"),
            ([65535, 0, 0, 0], "开 1 扇"),
            ([255, 65535, -1, 0], "开 2 扇"),
            ([255, 255, 65535, 65535], "开 4 扇")
        ]
        for (values, expected) in cases {
            let metrics = Dictionary(uniqueKeysWithValues: zip(keys, values.map { JSONValue.integer($0) }))
            check(DmVehicleSnapshot.from(state(metrics)).windowsSummary == expected, "Android Z fallback for \(values)")
        }
        check(DmVehicleSnapshot.from(state(["windowLf": .integer(0)])).windowsSummary == "已关", "partial zero follows Android text without claiming complete telemetry")
        let merged = resolve(state(["windowLf": .integer(1)]), state(["windowRf": .integer(-1)])).snapshot
        check(merged.windowsSummary == "开 1 扇", "merged negative does not count open")
        let invalid = DmVehicleSnapshot.from(state(["windowLf": .number(.nan), "windowRf": .number(0.5), "windowMoon": .integer(1)]))
        check(invalid.windowsSummary == "--", "invalid side windows and separate moonroof do not count")
    }
    static func checkMoonroofPresentation() {
        check(DmVehicleSnapshot.empty.moonroofSummary == "--", "absent moonroof stays unknown")
        for sentinel in [-1, -10011] {
            let snapshot = DmVehicleSnapshot.from(state(["windowMoon": .integer(Int64(sentinel))]))
            check(snapshot.windowMoon == nil && !snapshot.hasAny, "negative moonroof sentinel is missing")
            check(snapshot.moonroofSummary == "--", "negative moonroof never reads open")
        }
        check(DmVehicleSnapshot.from(state(["windowMoon": .integer(0)])).moonroofSummary == "关闭", "zero moonroof is closed")
        for value in [1, 18, 255] {
            check(DmVehicleSnapshot.from(state(["windowMoon": .integer(Int64(value))])).moonroofSummary == "开启", "positive phone text convention preserved without physical enum inference")
        }
        let fallback = resolve(state(["windowMoon": .integer(0)]), state(["windowMoon": .integer(-1)]))
        check(fallback.snapshot.windowMoon == 0 && fallback.snapshot.moonroofSummary == "关闭", "unknown newer moonroof permits valid older fallback")
        check(fallback.receivedAt == base && fallback.sourceLabel == "MQTT/byd", "unknown moonroof does not refresh or claim provenance")
        let unknown = resolve(nil, state(["windowMoon": .integer(-1)]))
        check(!unknown.snapshot.hasAny && unknown.receivedAt == nil && unknown.sourceLabel == "--", "unknown-only moonroof has no display provenance")
        let mixed = resolve(state(["windowMoon": .integer(1)]), state(["windowMoon": .integer(-1), "socPct": .integer(80)]))
        check(mixed.snapshot.moonroofSummary == "开启" && mixed.snapshot.soc == 80 && mixed.sourceLabel == "MQTT/byd + 局域网/byd", "unknown field does not discard other valid fields")
    }
    static func checkLockPresentation() throws {
        check(DmVehicleSnapshot.empty.lockSummary == "--", "absent Boolean is unknown")
        let yes = DmVehicleSnapshot.from(state(["locked": .bool(true), "doorLock": .integer(0)]))
        let no = DmVehicleSnapshot.from(state(["locked": .bool(false), "doorLock": .integer(2)]))
        check(yes.lockSummary == "已锁" && yes.doorLock == 0, "Boolean true wins text without changing raw enum")
        check(no.lockSummary == "未锁" && no.doorLock == 2, "Boolean false is not missing or enum-derived")
        for value: JSONValue in [.null, .integer(0), .integer(1), .string("true"), .string("false")] {
            let result = resolve(nil, state(["locked": value]))
            check(result.snapshot.lockSummary == "--" && !result.snapshot.hasAny, "only strict Boolean accepted")
            check(result.receivedAt == nil && result.sourceLabel == "--", "invalid Boolean does not claim freshness or origin")
        }
        check(DmVehicleSnapshot.from(state(["doorLock": .integer(2)])).lockSummary == "--", "raw enum alone does not invent phone Boolean")
        let a = state(["locked": .bool(true)])
        let b = state(["locked": .bool(false)])
        let latest = resolve(a, b)
        check(latest.snapshot.lockSummary == "未锁" && latest.snapshot.hasAny, "false-only report displays data")
        check(latest.receivedAt == base.addingTimeInterval(10) && latest.sourceLabel == "局域网/byd", "Boolean follows winning receipt and source")
        let fallback = resolve(a, state(["locked": .null]))
        check(fallback.snapshot.lockSummary == "已锁" && fallback.receivedAt == base && fallback.sourceLabel == "MQTT/byd", "null fallback retains original receipt")
        check(resolve(a, b, delta: 0).snapshot.locked == false, "equal Boolean receipts prefer local")
        check(resolve(a, state(["locked": .bool(false)], id: "CAR-B")).snapshot.locked == false, "latest vehicle Boolean isolated")
        check(resolve(a, state(["locked": .bool(false)], source: "demo")).snapshot.locked == true, "demo Boolean excluded by real input")
        check(no.merged(with: yes).locked == false, "snapshot fill preserves false")
        check(DmVehicleSnapshot.empty.merged(with: yes).locked == true, "snapshot fill accepts Boolean")
        let decoded = try JSONDecoder().decode(JSONValue.self, from: Data("false".utf8))
        check(DmVehicleSnapshot.from(state(["locked": decoded])).lockSummary == "未锁", "JSON decoding preserves Boolean false")
    }
    static func main() throws {
        try checkLockPresentation()
        checkLampPresentation()
        checkWindowPresentation()
        checkMoonroofPresentation()
        let cloudNew = DmVehiclePresentation.resolve(
            mqtt: state(["socPct": .integer(20), "speedKph": .integer(11)]), mqttReceivedAt: base,
            local: nil, localReceivedAt: nil,
            cloud: state(["socPct": .integer(82), "fuelPct": .integer(55), "oilEnduranceKm": .integer(320), "hybridMileageKm": .integer(900)], source: "official-cloud"),
            cloudReceivedAt: base.addingTimeInterval(20))
        check(cloudNew.snapshot.soc == 82 && cloudNew.snapshot.fuelPct == 55, "newer official cloud fields replace stale same-vehicle values")
        check(cloudNew.snapshot.fuelRangeKm == 320 && cloudNew.snapshot.hybridMileageKm == 900, "cloud fuel range and hybrid mileage enter the shared snapshot")
        check(cloudNew.sourceLabel == "MQTT/byd + 官方云/official-cloud", "per-field display reports every contributing source")
        check(cloudNew.oldestFieldReceivedAt == base, "older still-displayed local field remains part of freshness")
        let cloudOnly = DmVehiclePresentation.resolve(mqtt: nil, mqttReceivedAt: nil,
            local: nil, localReceivedAt: nil,
            cloud: state(["socPct": .integer(82)], source: "official-cloud"),
            cloudReceivedAt: base.addingTimeInterval(20))
        check(cloudOnly.sourceLabel == "官方云/official-cloud", "cloud-only display reports its origin")
        check(cloudOnly.oldestFieldReceivedAt == base.addingTimeInterval(20), "cloud-only freshness uses the cloud receipt")
        let awaitingCloud = DmVehiclePresentation.resolve(
            mqtt: state(["socPct": .integer(20)], id: "CAR-A"), mqttReceivedAt: base,
            local: nil, localReceivedAt: nil, selectedVehicleID: "CAR-B")
        check(!awaitingCloud.snapshot.hasAny && awaitingCloud.sourceLabel == "--", "selected VIN isolates other vehicles while cloud telemetry is pending")

        check(!awaitingCloud.isExpired(at: base.addingTimeInterval(300)), "no first reading means no stale banner")
        check(!cloudOnly.isExpired(at: base.addingTimeInterval(140)), "exactly two minutes is still current")
        check(cloudOnly.isExpired(at: base.addingTimeInterval(141)), "real readings become stale after two minutes")

        let cloudOlder = DmVehiclePresentation.resolve(
            mqtt: state(["socPct": .integer(70), "speedKph": .integer(11)]), mqttReceivedAt: base.addingTimeInterval(30),
            local: nil, localReceivedAt: nil,
            cloud: state(["socPct": .integer(82), "fuelPct": .integer(55)], source: "official-cloud"),
            cloudReceivedAt: base.addingTimeInterval(20))
        check(cloudOlder.snapshot.soc == 70 && cloudOlder.snapshot.fuelPct == 55, "newer local same-vehicle fields win and cloud fills missing fields")
        check(cloudOlder.oldestFieldReceivedAt == base.addingTimeInterval(20), "old cloud fallback remains visible to stale-data calculation")
        check(cloudOlder.sourceLabel == "MQTT/byd + 官方云/official-cloud", "mixed same-vehicle fields report both contributing sources")

        let cloudOtherVehicle = DmVehiclePresentation.resolve(
            mqtt: state(["socPct": .integer(20), "speedKph": .integer(11)], id: "CAR-A"), mqttReceivedAt: base.addingTimeInterval(30),
            local: nil, localReceivedAt: nil,
            cloud: state(["socPct": .integer(82), "fuelPct": .integer(55)], id: "CAR-B", source: "official-cloud"),
            cloudReceivedAt: base.addingTimeInterval(20))
        check(cloudOtherVehicle.snapshot.soc == 82 && cloudOtherVehicle.snapshot.speedKph == nil, "official VIN identity isolates other local vehicle fields")
        check(cloudOtherVehicle.sourceLabel == "官方云/official-cloud", "discarded vehicle source does not leak into origin")

        let a = state(["socPct": .integer(80), "speedKph": .integer(10)])
        let b = state(["speedKph": .integer(20)])
        let merged = resolve(a, b)
        check(merged.snapshot.soc == 80 && merged.snapshot.speedKph == 20, "latest field wins, absent field falls back")
        check(merged.receivedAt == base.addingTimeInterval(10) && merged.oldestFieldReceivedAt == base, "per-field freshness")
        check(resolve(a, b, delta: -10).snapshot.speedKph == 10, "local is not always preferred")
        check(resolve(a, b, delta: 0).snapshot.speedKph == 20, "equal receipts prefer local")
        let other = resolve(a, state(["speedKph": .integer(30)], id: "CAR-B"))
        check(other.snapshot.soc == nil && other.snapshot.speedKph == 30, "distinct vehicles do not mix")
        check(resolve(a, state(["speedKph": .integer(99)], source: "demo")).snapshot.speedKph == 10, "demo cannot override real")
        check(resolve(nil, state(["speedKph": .integer(99)], source: "demo")).snapshot.speedKph == 99, "standalone demo works")
        check(resolve(a, state(["speedKph": .null])).snapshot.speedKph == 10, "null permits older cross-source fallback with old receipt")
        check(resolve(a, state(["motoSpeed": .integer(3000)])).receivedAt == base, "undisplayed fields do not refresh display")
        check(resolve(nil, state(["motoSpeed": .integer(3000)])).receivedAt == nil, "unknown-only frame has no display receipt")
        let ac = resolve(nil, state(["power": .integer(1), "temp": .integer(24), "airTemp": .integer(25)]))
        check(ac.snapshot.acPowerState == 1 && ac.snapshot.acTempRaw == 25 && ac.snapshot.hasAny, "aliases and canonical spelling, AC-only data")
        check(resolve(nil, state(["doorLock": .integer(1)])).snapshot.hasAny, "lock-only data")
        check(resolve(nil, state(["lampAbs": .integer(0)])).snapshot.hasAny, "lamp-only data")
        let invalid = resolve(nil, state(["airPowerState": .number(1e100), "doorLock": .number(0.9), "speedKph": .number(.infinity)]))
        check(!invalid.snapshot.hasAny && invalid.receivedAt == nil, "invalid numbers cannot become states or receipts")
        check(DmVehicleSnapshot.from(state(["lampAbs": .number(.nan)])).lampAbs == nil, "direct mapping rejects NaN")
        check(DmFormat.value(.infinity) == "--", "nonfinite formatting")
        check(!DmFormat.value(1e100).isEmpty && !DmFormat.tyre(1e100).isEmpty, "finite large formatting does not trap")
        check(DmFormat.value(12.6) == "13", "ordinary rounding unchanged")
        var aggregate = VehicleStateAggregator()
        _ = try aggregate.ingest(Data("★★★车辆状态★★★CAR-A\n{\"tempIn\":20}".utf8), fallbackVehicleId: "CAR-A", topic: "test", receivedAt: base)
        let categories = try aggregate.ingest(Data("★★★车速相关★★★CAR-A\n{\"speed\":40}".utf8), fallbackVehicleId: "CAR-A", topic: "test", receivedAt: base.addingTimeInterval(100))
        let categoryResult = DmVehiclePresentation.resolve(mqtt: categories, mqttReceivedAt: base.addingTimeInterval(100), local: state(["tempIn": .integer(22)]), localReceivedAt: base.addingTimeInterval(50))
        check(categoryResult.snapshot.insideTempC == 22 && categoryResult.snapshot.speedKph == 40, "category receipt beats aggregate receipt")
        check(categoryResult.oldestFieldReceivedAt == base.addingTimeInterval(50), "category freshness retained")
        check(DmVehiclePresentation.resolve(mqtt: a, mqttReceivedAt: nil, local: nil, localReceivedAt: nil).snapshot.hasAny == false, "missing receipt excluded")
        check(merged.sourceLabel == "MQTT/byd + 局域网/byd", "same producer over two contributing channels stays visibly mixed")
        check(resolve(nil, b).sourceLabel == "局域网/byd", "local-only origin")
        check(resolve(a, nil).sourceLabel == "MQTT/byd", "MQTT-only origin")
        check(resolve(b, b).sourceLabel == "局域网/byd", "fully overwritten channel no longer contributes")
        check(resolve(b, b, delta: -10).sourceLabel == "MQTT/byd", "older local values do not contribute")
        check(resolve(b, b, delta: 0).sourceLabel == "局域网/byd", "equal-receipt source follows value tie-break")
        check(other.sourceLabel == "局域网/byd", "vehicle isolation also removes old vehicle origin")
        check(resolve(a, state(["speedKph": .integer(99)], source: "demo")).sourceLabel == "MQTT/byd", "excluded local demo has no origin")
        check(resolve(state(["socPct": .integer(99)], source: "demo"), b).sourceLabel == "局域网/byd", "excluded MQTT demo cannot appear as fallback origin")
        check(resolve(nil, state(["speedKph": .integer(99)], source: "demo")).sourceLabel == "局域网/demo", "standalone demo remains explicitly labelled")
        check(resolve(a, state(["speedKph": .null])).sourceLabel == "MQTT/byd", "null-only local input contributes no origin")
        check(resolve(a, state(["motoSpeed": .integer(3000)])).sourceLabel == "MQTT/byd", "undisplayed fields contribute no origin")
        check(resolve(nil, state(["motoSpeed": .integer(3000)])).sourceLabel == "--", "unknown-only input has no display origin")
        check(invalid.sourceLabel == "--", "invalid-only input has no display origin")
        check(resolve(nil, nil).sourceLabel == "--", "no input has no display origin")
        check(resolve(a, state(["speedKph": .null], id: "CAR-B")).sourceLabel == "--", "empty latest vehicle does not leak old vehicle origin")
        check(resolve(state(["speedKph": .integer(99)], source: "demo"), state(["speedKph": .null])).sourceLabel == "--", "real input excludes demo even when real has no display values")
        check(ac.sourceLabel == "局域网/byd", "alias mapping records its winning origin")
        check(categoryResult.sourceLabel == "MQTT/byd + 局域网/byd", "category timestamps retain both actual contributors")
        let categoryFallback = DmVehiclePresentation.resolve(mqtt: categories, mqttReceivedAt: base.addingTimeInterval(100), local: state(["tempIn": .integer(22), "speedKph": .integer(50)]), localReceivedAt: base.addingTimeInterval(110))
        check(categoryFallback.sourceLabel == "局域网/byd", "category input fully overwritten has no origin")
        let noReceipt = DmVehiclePresentation.resolve(mqtt: a, mqttReceivedAt: nil, local: nil, localReceivedAt: nil)
        check(!noReceipt.snapshot.hasAny && noReceipt.sourceLabel == "--", "missing receipt excludes origin and values together")
        print("DM_SNAPSHOT_CONTRACT_PASS checks=\(checks)")
    }
}
