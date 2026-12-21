import Foundation

/// Android-compatible LAN text command wire format from `y1.g.n`.
/// The target is the exact `currentCar` string (for example `车型=VIN`), not an arbitrary display label.
public enum LocalHeadUnitTextCommand {
    public static let maximumBytes = 60_000
    public static let statusCommand = "车辆状态"

    public static func query(vehicleId: String) throws -> Data {
        guard LocalTCPFrames.validVehicleId(vehicleId) else {
            throw LocalTCPFrames.Failure.invalidUTF8
        }
        let data = Data((vehicleId + "联动=" + statusCommand).utf8)
        guard data.count <= maximumBytes else { throw LocalTCPFrames.Failure.messageLimit }
        return data
    }

    public static func command(vehicleId: String, command: String) throws -> Data {
        guard LocalTCPFrames.validVehicleId(vehicleId) else {
            throw LocalTCPFrames.Failure.invalidUTF8
        }
        guard !command.unicodeScalars.contains(where: { $0.value == 0x0A || $0.value == 0x0D }) else {
            throw LocalTCPFrames.Failure.invalidUTF8
        }
        let value = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else {
            throw LocalTCPFrames.Failure.invalidUTF8
        }
        let data = Data((vehicleId + "联动=" + value).utf8)
        guard data.count <= maximumBytes else { throw LocalTCPFrames.Failure.messageLimit }
        return data
    }
}

/// Exact command labels recovered from Android MoreControlActivity.
public enum AndroidHeadUnitCommand {
    public static func acSummary(temperature: Double, wind: Int, mode: Int) -> String {
        let clampedWind = min(7, max(1, wind))
        let modeText: String
        switch mode {
        case 0: modeText = "制冷开"
        case 1: modeText = "制冷关"
        default: modeText = "通风"
        }
        var temp = String(format: "%.1f", temperature)
        while temp.hasSuffix("0") { temp.removeLast() }
        if temp.hasSuffix(".") { temp.removeLast() }
        return "温度:\(temp)▶风量:\(clampedWind)▶\(modeText)"
    }

    public static let acOff = "空调关"
    public static let frontDefrostOn = "前除霜开"
    public static let frontDefrostOff = "前除霜关"
    public static let rearDefrostOn = "后除霜开"
    public static let rearDefrostOff = "后除霜关"
    public static let innerCycle = "内循环"
    public static let outerCycle = "外循环"
    public static let closeSeat = "关闭座椅"
    public static let driverVent = "主驾通风"
    public static let driverHeat = "主驾加热"
    public static let passengerVent = "副驾通风"
    public static let passengerHeat = "副驾加热"
    public static let seatClose = "关闭座椅"
    public static let steeringWheelHeatOn = "方向盘加热开"
    public static let steeringWheelHeatOff = "方向盘加热关"

    public static let mediaPrevious = "上一曲"
    public static let mediaToggle = "暂停播放"
    public static let mediaNext = "下一曲"
    public static let screenPrevious = "上一页"
    public static let screenScreenshot = "截图"
    public static let screenNext = "下一页"
    public static func volume(_ value: Int) -> String { "音量 \(min(30, max(0, value)))" }

    public static func window(_ position: String, _ action: String) -> String {
        position + action
    }
    public static let windowsOpenAll = "一键开窗"
    public static let windowsHalfAll = "半开车窗"
    public static let windowsCloseAll = "一键关窗"
    public static let frontVent = "前排通风"
    public static let rearVent = "后排通风"
    public static let diagonalVent = "对角通风"
    public static let sunroofOpen = "打开天窗"
    public static let sunroofClose = "关闭天窗"
    public static let sunshadeOpen = "开遮阳帘"
    public static let sunshadeClose = "关遮阳帘"
}
