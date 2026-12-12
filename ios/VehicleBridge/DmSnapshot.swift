import Foundation

// MARK: - 车况视图数据适配
// 把 VehicleState.metrics（平台无关的原始字段）映射成界面需要的展示值。
// 只做取值和格式化，不推断单位或伪造数据；缺值一律 nil，UI 显示 "--"。

struct DmVehicleSnapshot {
    let soc: Double?
    let rangeKm: Double?
    let speedKph: Double?
    let totalMileageKm: Double?
    let fuelPct: Double?

    let insideTempC: Double?
    let outsideTempC: Double?
    let acPowerState: Int?
    let acTempRaw: Double?
    let acWindLevel: Double?
    let acCycleMode: Int?
    let acFrontDefrost: Int?
    let acRearDefrost: Int?

    let doorLock: Int?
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
        [soc, rangeKm, speedKph, totalMileageKm, fuelPct, insideTempC, outsideTempC,
         tyreLf, tyreRf, tyreLb, tyreRb].contains { $0 != nil }
    }
    /// 五项告警灯全部已知且为 0（正常）时才算自检通过。
    var lampsAllNormal: Bool {
        guard let abs = lampAbs, let eps = lampEps, let esp = lampEsp,
              let srs = lampSrs, let svs = lampSvs else { return false }
        return abs == 0 && eps == 0 && esp == 0 && srs == 0 && svs == 0
    }
    var lampsKnown: Bool {
        [lampAbs, lampEps, lampEsp, lampSrs, lampSvs].allSatisfy { $0 != nil }
    }

    static let empty = DmVehicleSnapshot(
        soc: nil, rangeKm: nil, speedKph: nil, totalMileageKm: nil, fuelPct: nil,
        insideTempC: nil, outsideTempC: nil, acPowerState: nil, acTempRaw: nil,
        acWindLevel: nil, acCycleMode: nil, acFrontDefrost: nil, acRearDefrost: nil,
        doorLock: nil, windowLf: nil, windowRf: nil, windowLr: nil, windowRr: nil, windowMoon: nil,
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
            fuelPct: pick(fuelPct, newer.fuelPct),
            insideTempC: pick(insideTempC, newer.insideTempC),
            outsideTempC: pick(outsideTempC, newer.outsideTempC),
            acPowerState: pick(acPowerState, newer.acPowerState),
            acTempRaw: pick(acTempRaw, newer.acTempRaw),
            acWindLevel: pick(acWindLevel, newer.acWindLevel),
            acCycleMode: pick(acCycleMode, newer.acCycleMode),
            acFrontDefrost: pick(acFrontDefrost, newer.acFrontDefrost),
            acRearDefrost: pick(acRearDefrost, newer.acRearDefrost),
            doorLock: pick(doorLock, newer.doorLock),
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
        func n(_ key: String) -> Double? { state.metrics[key]?.number }
        func i(_ key: String) -> Int? { n(key).map { Int($0) } }
        return DmVehicleSnapshot(
            soc: n("socPct"), rangeKm: n("batteryRangeKm"), speedKph: n("speedKph"),
            totalMileageKm: n("totalMileageKm"), fuelPct: n("fuelPct"),
            insideTempC: n("tempIn"), outsideTempC: n("tempOut"),
            acPowerState: i("airPowerState") ?? i("power"),
            acTempRaw: n("airTemp") ?? n("temp"),
            acWindLevel: n("airWindLevel") ?? n("wind"),
            acCycleMode: i("airCycleMode") ?? i("cycleMode"),
            acFrontDefrost: i("airFrontDefrost") ?? i("frontDefrost"),
            acRearDefrost: i("airRearDefrost") ?? i("rearDefrost"),
            doorLock: i("doorLock"),
            windowLf: i("windowLf"), windowRf: i("windowRf"),
            windowLr: i("windowLr"), windowRr: i("windowRr"),
            windowMoon: i("windowMoon"),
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
        let text = decimals == 0 ? String(Int(v.rounded())) : String(format: "%.\(decimals)f", v)
        return text + unit
    }
    static func tyre(_ v: Double?) -> String {
        guard let v, v.isFinite else { return "--" }
        return String(Int(v.rounded()))
    }
    static func time(_ date: Date?) -> String {
        guard let date else { return "更新时间：--" }
        return "更新时间：" + date.formatted(date: .omitted, time: .standard)
    }
}
