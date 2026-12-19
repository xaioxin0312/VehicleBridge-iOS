import Foundation

// MARK: - 车况视图数据适配
// 把 VehicleState.metrics（平台无关的原始字段）映射成界面需要的展示值。
// 只做取值和格式化，不推断单位或伪造数据；缺值一律 nil，UI 显示 "--"。

// Local receipt times describe transport freshness, not vehicle sampling time.
struct DmVehiclePresentation {
    let snapshot: DmVehicleSnapshot
    let receivedAt: Date?
    let oldestFieldReceivedAt: Date?
    /// Only origins of fields that survive the same merge as the displayed values.
    let sourceLabel: String

    func isExpired(at now: Date) -> Bool {
        guard let oldestFieldReceivedAt else { return false }
        return now.timeIntervalSince(oldestFieldReceivedAt) > 120
    }

    static func resolve(mqtt: VehicleState?, mqttReceivedAt: Date?,
                        local: VehicleState?, localReceivedAt: Date?,
                        cloud: VehicleState? = nil, cloudReceivedAt: Date? = nil,
                        selectedVehicleID: String? = nil) -> DmVehiclePresentation {
        var inputs: [(state: VehicleState, receipt: Date, channel: String)] = []
        if let mqtt, let date = mqttReceivedAt { inputs.append((mqtt, date, "MQTT")) }
        if let local, let date = localReceivedAt { inputs.append((local, date, "局域网")) }
        if let cloud, let date = cloudReceivedAt { inputs.append((cloud, date, "官方云")) }
        // Keep the selected authorized VIN as an identity boundary even while its
        // first telemetry request is pending; never pair its identity with another car.
        let selectedIdentity = selectedVehicleID ?? cloud?.vehicleId
        if let selectedIdentity { inputs.removeAll { $0.0.vehicleId != selectedIdentity } }
        // A local demonstration must never replace real vehicle data.
        if inputs.contains(where: { $0.0.source != "demo" }) {
            inputs.removeAll { $0.0.source == "demo" }
        }
        // Equal transport receipt times deterministically prefer local; this is
        // a display tie-break, not a claim about Android command routing.
        inputs = inputs.enumerated().sorted {
            $0.element.1 == $1.element.1 ? $0.offset < $1.offset : $0.element.1 < $1.element.1
        }.map { $0.element }
        guard let latest = inputs.last else {
            return .init(snapshot: .empty, receivedAt: nil, oldestFieldReceivedAt: nil, sourceLabel: "--")
        }
        // Distinct configured vehicle identities are not a shared aggregation domain.
        inputs.removeAll { $0.0.vehicleId != latest.0.vehicleId }
        let aliases = ["power": "airPowerState", "temp": "airTemp", "wind": "airWindLevel",
                       "cycleMode": "airCycleMode", "frontDefrost": "airFrontDefrost",
                       "rearDefrost": "airRearDefrost"]
        let integerKeys: Set<String> = ["airPowerState", "airCycleMode", "airFrontDefrost", "airRearDefrost",
            "doorLock", "windowLf", "windowRf", "windowLr", "windowRr", "windowMoon",
            "lampAbs", "lampEps", "lampEsp", "lampSrs", "lampSvs"]
        let displayKeys = integerKeys.union(["socPct", "batteryRangeKm", "speedKph", "totalMileageKm", "fuelPct", "oilEnduranceKm", "hybridMileageKm",
            "tempIn", "tempOut", "airTemp", "airWindLevel", "inHumidity", "humidity", "warnings", "lfTyreP", "rfTyreP", "lbTyreP", "rbTyreP", "engineOn", "charging", "consumption", "doorOpen", "windowsOpen",
            "locked", "lfTyreT", "rfTyreT", "lbTyreT", "rbTyreT"])
        var fields: [String: JSONValue] = [:]
        var dates: [String: Date] = [:]
        var origins: [String: String] = [:]
        for (state, receipt, channel) in inputs {
            var observations: [([String: JSONValue], Date)] = []
            if state.legacyCategories.isEmpty {
                observations.append((state.metrics, receipt))
            } else {
                observations = state.legacyCategories.map { ($0.metrics, $0.receivedAt) }
            }
            for (metrics, date) in observations {
                for (rawKey, value) in metrics {
                    let key = aliases[rawKey] ?? rawKey
                    // Prefer canonical spelling if both forms occur in one frame.
                    if aliases[rawKey] != nil, metrics[key] != nil { continue }
                    guard displayKeys.contains(key) else { continue }
                    if key == "locked" || key == "engineOn" || key == "charging" {
                        guard case .bool = value else { continue }
                    } else if key == "consumption" {
                        guard case .string = value else { continue }
                    } else {
                        guard let number = value.number, number.isFinite else { continue }
                        if integerKeys.contains(key), Int(exactly: number) == nil { continue }
                        if (key == "windowsOpen" || key == "doorOpen"), Int(exactly: number) == nil { continue }
                        // Android phone text treats negative moonroof values as unknown.
                        if key == "windowMoon", number < 0 { continue }
                    }
                    if let previous = dates[key], previous > date { continue }
                    fields[key] = value
                    dates[key] = date
                    origins[key] = "\(channel)/\(state.source)"
                }
            }
        }
        let state = VehicleState(schema: latest.0.schema, vehicleId: latest.0.vehicleId,
                                 timestamp: nil, sequence: nil, source: latest.0.source,
                                 metrics: fields, raw: [:], diagnostics: [], legacy: false)
        let sources = Set(origins.values).sorted()
        let sourceLabel = sources.isEmpty ? "--" : sources.joined(separator: " + ")
        return .init(snapshot: .from(state), receivedAt: dates.values.max(),
                     oldestFieldReceivedAt: dates.values.min(), sourceLabel: sourceLabel)
    }
}

struct DmVehicleSnapshot {
    let soc: Double?
    let rangeKm: Double?
    let speedKph: Double?
    let totalMileageKm: Double?
    let fuelPct: Double?
    let fuelRangeKm: Double?
    let hybridMileageKm: Double?
    let engineOn: Bool?
    let charging: Bool?
    let consumption: String?
    let doorOpen: Int?
    let windowsOpen: Int?

    let insideTempC: Double?
    let outsideTempC: Double?
    let insideHumidity: Double?
    let warnings: [String]?
    let acPowerState: Int?
    let acTempRaw: Double?
    let acWindLevel: Double?
    let acCycleMode: Int?
    let acFrontDefrost: Int?
    let acRearDefrost: Int?

    let doorLock: Int?
    /// Android phone summary uses this independent Boolean, not doorLock's enum.
    let locked: Bool?
    var lockSummary: String { locked.map { $0 ? "已锁" : "未锁" } ?? "--" }
    let windowLf: Int?
    let windowRf: Int?
    let windowLr: Int?
    let windowRr: Int?
    let windowMoon: Int?

    let tyreLf: Double?
    let tyreRf: Double?
    let tyreLb: Double?
    let tyreRb: Double?
    let tyreLfT: Double?
    let tyreRfT: Double?
    let tyreLbT: Double?
    let tyreRbT: Double?

    let lampAbs: Int?
    let lampEps: Int?
    let lampEsp: Int?
    let lampSrs: Int?
    let lampSvs: Int?

    var hasAny: Bool {
        locked != nil || soc != nil || rangeKm != nil || speedKph != nil || totalMileageKm != nil
            || fuelPct != nil || fuelRangeKm != nil || hybridMileageKm != nil
            || insideTempC != nil || outsideTempC != nil || insideHumidity != nil || warnings != nil || acTempRaw != nil || acWindLevel != nil
            || tyreLf != nil || tyreRf != nil || tyreLb != nil || tyreRb != nil
            || doorOpen != nil || windowsOpen != nil
            || tyreLfT != nil || tyreRfT != nil || tyreLbT != nil || tyreRbT != nil
            || acPowerState != nil || acCycleMode != nil || acFrontDefrost != nil || acRearDefrost != nil
            || doorLock != nil || windowLf != nil || windowRf != nil || windowLr != nil || windowRr != nil || windowMoon != nil
            || lampAbs != nil || lampEps != nil || lampEsp != nil || lampSrs != nil || lampSvs != nil
            || engineOn != nil || charging != nil || consumption != nil
    }
    /// Android f2/l.Z fallback: all negative/missing is unknown; otherwise
    /// count strictly positive values. This does not prove all four are reported.
    var windowsSummary: String {
        let values = [windowLf, windowRf, windowLr, windowRr].compactMap { $0 }
        guard values.contains(where: { $0 >= 0 }) else { return "--" }
        let open = values.filter { $0 > 0 }.count
        return open == 0 ? "已关" : "开 \(open) 扇"
    }

    /// Android phone text: negative is unknown, zero closed, positive open.
    var moonroofSummary: String {
        guard let value = windowMoon, value >= 0 else { return "--" }
        return value == 0 ? "关闭" : "开启"
    }

    private var lampValues: [Int?] { [lampAbs, lampEps, lampEsp, lampSrs, lampSvs] }
    var lampsReportedCount: Int { lampValues.compactMap { $0 }.count }
    /// Preserve the existing contract: 0 is normal; every nonzero value is an alert.
    var lampsWarningCount: Int { lampValues.compactMap { $0 }.filter { $0 != 0 }.count }
    var lampsKnown: Bool { lampsReportedCount == lampValues.count }
    /// All five reported values are 0; asynchronous snapshots are not a vehicle self-test.
    var lampsAllNormal: Bool { lampsKnown && lampsWarningCount == 0 }
    var lampsSummary: String {
        guard lampsReportedCount > 0 else { return "告警灯状态尚未上报（0/5）" }
        if lampsWarningCount > 0 {
            return "已上报 \(lampsReportedCount)/5 项告警灯 · \(lampsWarningCount) 项告警，请查看明细"
        }
        if lampsAllNormal { return "5 项告警灯已上报 · 全灭" }
        return "已上报 \(lampsReportedCount)/5 项告警灯 · 已报告项暂无告警"
    }

    static let empty = DmVehicleSnapshot(
        soc: nil, rangeKm: nil, speedKph: nil, totalMileageKm: nil, fuelPct: nil, fuelRangeKm: nil, hybridMileageKm: nil,
        engineOn: nil, charging: nil, consumption: nil, doorOpen: nil, windowsOpen: nil,
        insideTempC: nil, outsideTempC: nil, insideHumidity: nil, warnings: nil, acPowerState: nil, acTempRaw: nil,
        acWindLevel: nil, acCycleMode: nil, acFrontDefrost: nil, acRearDefrost: nil,
        doorLock: nil, locked: nil, windowLf: nil, windowRf: nil, windowLr: nil, windowRr: nil, windowMoon: nil,
        tyreLf: nil, tyreRf: nil, tyreLb: nil, tyreRb: nil,
        tyreLfT: nil, tyreRfT: nil, tyreLbT: nil, tyreRbT: nil,
        lampAbs: nil, lampEps: nil, lampEsp: nil, lampSrs: nil, lampSvs: nil
    )

    /// 多来源合并：先到先得，后来的只补空缺，避免不同类别帧互相覆盖。
    func merged(with newer: DmVehicleSnapshot) -> DmVehicleSnapshot {
        func pick<T>(_ a: T?, _ b: T?) -> T? { a ?? b }
        return DmVehicleSnapshot(
            soc: pick(soc, newer.soc), rangeKm: pick(rangeKm, newer.rangeKm),
            speedKph: pick(speedKph, newer.speedKph),
            totalMileageKm: pick(totalMileageKm, newer.totalMileageKm),
            fuelPct: pick(fuelPct, newer.fuelPct), fuelRangeKm: pick(fuelRangeKm, newer.fuelRangeKm),
            hybridMileageKm: pick(hybridMileageKm, newer.hybridMileageKm),
            engineOn: pick(engineOn, newer.engineOn), charging: pick(charging, newer.charging),
            consumption: pick(consumption, newer.consumption),
            doorOpen: pick(doorOpen, newer.doorOpen), windowsOpen: pick(windowsOpen, newer.windowsOpen),
            insideTempC: pick(insideTempC, newer.insideTempC),
            outsideTempC: pick(outsideTempC, newer.outsideTempC),
            insideHumidity: pick(insideHumidity, newer.insideHumidity),
            warnings: pick(warnings, newer.warnings),
            acPowerState: pick(acPowerState, newer.acPowerState),
            acTempRaw: pick(acTempRaw, newer.acTempRaw),
            acWindLevel: pick(acWindLevel, newer.acWindLevel),
            acCycleMode: pick(acCycleMode, newer.acCycleMode),
            acFrontDefrost: pick(acFrontDefrost, newer.acFrontDefrost),
            acRearDefrost: pick(acRearDefrost, newer.acRearDefrost),
            doorLock: pick(doorLock, newer.doorLock), locked: pick(locked, newer.locked),
            windowLf: pick(windowLf, newer.windowLf), windowRf: pick(windowRf, newer.windowRf),
            windowLr: pick(windowLr, newer.windowLr), windowRr: pick(windowRr, newer.windowRr),
            windowMoon: pick(windowMoon, newer.windowMoon),
            tyreLf: pick(tyreLf, newer.tyreLf), tyreRf: pick(tyreRf, newer.tyreRf),
            tyreLb: pick(tyreLb, newer.tyreLb), tyreRb: pick(tyreRb, newer.tyreRb),
            tyreLfT: pick(tyreLfT, newer.tyreLfT), tyreRfT: pick(tyreRfT, newer.tyreRfT),
            tyreLbT: pick(tyreLbT, newer.tyreLbT), tyreRbT: pick(tyreRbT, newer.tyreRbT),
            lampAbs: pick(lampAbs, newer.lampAbs), lampEps: pick(lampEps, newer.lampEps),
            lampEsp: pick(lampEsp, newer.lampEsp), lampSrs: pick(lampSrs, newer.lampSrs),
            lampSvs: pick(lampSvs, newer.lampSvs)
        )
    }

    static func from(_ state: VehicleState) -> DmVehicleSnapshot {
        func n(_ key: String) -> Double? {
            guard let value = state.metrics[key]?.number, value.isFinite else { return nil }
            return value
        }
        func i(_ key: String) -> Int? { n(key).flatMap { Int(exactly: $0) } }
        return DmVehicleSnapshot(
            soc: n("socPct"), rangeKm: n("batteryRangeKm"), speedKph: n("speedKph"),
            totalMileageKm: n("totalMileageKm"), fuelPct: n("fuelPct"),
            fuelRangeKm: n("oilEnduranceKm"), hybridMileageKm: n("hybridMileageKm"),
            engineOn: { if case .bool(let value) = state.metrics["engineOn"] { return value }; return nil }(),
            charging: { if case .bool(let value) = state.metrics["charging"] { return value }; return nil }(),
            consumption: { if case .string(let value) = state.metrics["consumption"] { return value }; return nil }(),
            doorOpen: i("doorOpen"), windowsOpen: i("windowsOpen"),
            insideTempC: n("tempIn"), outsideTempC: n("tempOut"),
            insideHumidity: n("inHumidity") ?? n("humidity"),
            warnings: { if case .array(let values) = state.metrics["warnings"] { return values.map(\.display) }; return nil }(),
            acPowerState: i("airPowerState") ?? i("power"),
            acTempRaw: n("airTemp") ?? n("temp"),
            acWindLevel: n("airWindLevel") ?? n("wind"),
            acCycleMode: i("airCycleMode") ?? i("cycleMode"),
            acFrontDefrost: i("airFrontDefrost") ?? i("frontDefrost"),
            acRearDefrost: i("airRearDefrost") ?? i("rearDefrost"),
            doorLock: i("doorLock"),
            locked: { if case .bool(let value) = state.metrics["locked"] { return value }; return nil }(),
            windowLf: i("windowLf"), windowRf: i("windowRf"),
            windowLr: i("windowLr"), windowRr: i("windowRr"),
            windowMoon: i("windowMoon").flatMap { $0 >= 0 ? $0 : nil },
            tyreLf: n("lfTyreP"), tyreRf: n("rfTyreP"),
            tyreLb: n("lbTyreP"), tyreRb: n("rbTyreP"),
            tyreLfT: n("lfTyreT"), tyreRfT: n("rfTyreT"),
            tyreLbT: n("lbTyreT"), tyreRbT: n("rbTyreT"),
            lampAbs: i("lampAbs"), lampEps: i("lampEps"),
            lampEsp: i("lampEsp"), lampSrs: i("lampSrs"), lampSvs: i("lampSvs")
        )
    }
}

enum DmFormat {
    static func value(_ v: Double?, unit: String = "", decimals: Int = 0) -> String {
        guard let v, v.isFinite else { return "--" }
        let text = decimals == 0 ? String(format: "%.0f", v.rounded()) : String(format: "%.\(decimals)f", v)
        return text + unit
    }
    static func tyre(_ v: Double?) -> String {
        guard let v, v.isFinite else { return "--" }
        return String(format: "%.0f", v.rounded())
    }
    static func time(_ date: Date?) -> String {
        guard let date else { return "更新时间：--" }
        return "更新时间：" + date.formatted(date: .omitted, time: .standard)
    }
}
