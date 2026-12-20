import Foundation

/// Android `w1.b` condition task type ordinal order. The ordinal is persisted on the wire.
public enum AndroidSceneTaskType: Int, Codable, CaseIterable, Identifiable {
    case date = 0, time, acState, compressState, frontDefrostState, rearDefrostState,
         insideTemp, outsideTemp, insidePM25, outsidePM25, gearBox, carSpeed,
         wheelAngle, wipeState, beltMain, shiftLight, brakeDeep, accelerateDeep,
         windowState, doorState, slopeState, mainSeatState, passengerSeatState,
         lowLightState, highLightState, position, drivingMile, evPercent, socValue,
         atHome, atAvc, atHzh, atFlowMap, bluetoothConnectState, bluetoothDevice,
         wifiConnectState, wifiName, mediaVolume, naviVolume, currentApp, powerSave,
         accOnTime, powerMode, cycleMode, mainDoorLock, weather, fan, parkingTime,
         beltPassenger, accState, week, autoHold, wipeWorkTime, accessibilityState,
         acTemp, acWind, musicPlay, backDoorState, hzhPkg, year, carOptionMode,
         holiday, sdkServer, beltRearLeft, beltRearMid, beltRearRight, energyFbState,
         fuelPercent, engineSpeed, fogLight, chargerState, motorPower, insideHumidity,
         systemUIMode, inCall, tyreLF, tyreRF, tyreLR, tyreRR

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .date: return "日期"
        case .time: return "时间"
        case .acState: return "空调状态"
        case .compressState: return "制冷状态"
        case .frontDefrostState: return "前除霜状态"
        case .rearDefrostState: return "后除霜状态"
        case .insideTemp: return "车内温度"
        case .outsideTemp: return "车外温度"
        case .insidePM25: return "车内 PM2.5"
        case .outsidePM25: return "车外 PM2.5"
        case .gearBox: return "档位"
        case .carSpeed: return "车速"
        case .wheelAngle: return "方向盘角度"
        case .wipeState: return "雨刮状态"
        case .beltMain: return "主驾安全带"
        case .shiftLight: return "转向拨杆"
        case .brakeDeep: return "刹车深度百分比"
        case .accelerateDeep: return "油门深度百分比"
        case .windowState: return "车窗状态"
        case .doorState: return "车门状态"
        case .slopeState: return "坡度"
        case .mainSeatState: return "主驾座椅状态"
        case .passengerSeatState: return "副驾座椅状态"
        case .lowLightState: return "近光灯状态"
        case .highLightState: return "远光灯状态"
        case .position: return "地理坐标"
        case .drivingMile: return "行驶距离"
        case .evPercent: return "电量百分比"
        case .socValue: return "SOC 值"
        case .atHome: return "在主页"
        case .atAvc: return "在 360 界面"
        case .atHzh: return "在使用画中画"
        case .atFlowMap: return "在使用悬浮地图"
        case .bluetoothConnectState: return "蓝牙连接状态"
        case .bluetoothDevice: return "蓝牙连接设备"
        case .wifiConnectState: return "WiFi 连接状态"
        case .wifiName: return "连接的 WiFi 名称"
        case .mediaVolume: return "媒体音量"
        case .naviVolume: return "导航音量"
        case .currentApp: return "当前应用"
        case .powerSave: return "保电状态"
        case .accOnTime: return "开机时长（秒）"
        case .powerMode: return "动力模式"
        case .cycleMode: return "空调循环模式"
        case .mainDoorLock: return "主驾门锁状态"
        case .weather: return "天气"
        case .fan: return "风量"
        case .parkingTime: return "驻车时长（秒）"
        case .beltPassenger: return "副驾安全带"
        case .accState: return "巡航状态"
        case .week: return "星期几"
        case .autoHold: return "自动驻车状态"
        case .wipeWorkTime: return "雨刮工作时间（秒）"
        case .accessibilityState: return "无障碍服务状态"
        case .acTemp: return "空调温度"
        case .acWind: return "空调风量"
        case .musicPlay: return "音乐播放状态"
        case .backDoorState: return "后备箱状态"
        case .hzhPkg: return "当前画中画应用"
        case .year: return "年"
        case .carOptionMode: return "行驶模式"
        case .holiday: return "假期"
        case .sdkServer: return "授时服务"
        case .beltRearLeft: return "左后安全带"
        case .beltRearMid: return "正后安全带"
        case .beltRearRight: return "右后安全带"
        case .energyFbState: return "能量回收状态"
        case .fuelPercent: return "油量百分比"
        case .engineSpeed: return "发动机转速"
        case .fogLight: return "雾灯"
        case .chargerState: return "充电枪状态"
        case .motorPower: return "功率状态"
        case .insideHumidity: return "车内湿度"
        case .systemUIMode: return "黑白模式"
        case .inCall: return "通话中"
        case .tyreLF: return "左前胎压"
        case .tyreRF: return "右前胎压"
        case .tyreLR: return "左后胎压"
        case .tyreRR: return "右后胎压"
        }
    }

    /// Conditions whose Android UI restricts comparison to equality.
    public var equalityOnly: Bool {
        switch self {
        case .wipeState, .windowState, .doorState, .weather, .accState,
             .backDoorState, .bluetoothConnectState, .wifiConnectState:
            return true
        default:
            return false
        }
    }
}

/// Android `w1.a` compare enum ordinal order.
public enum AndroidSceneCompare: Int, Codable, CaseIterable, Identifiable {
    case greater = 0, greaterOrEqual, less, lessOrEqual, equal, notEqual
    public var id: Int { rawValue }
    public var title: String {
        switch self {
        case .greater: return "大于"
        case .greaterOrEqual: return "大于等于"
        case .less: return "小于"
        case .lessOrEqual: return "小于等于"
        case .equal: return "等于"
        case .notEqual: return "不等于"
        }
    }
    public var symbol: String {
        switch self {
        case .greater: return ">"
        case .greaterOrEqual: return "≥"
        case .less: return "<"
        case .lessOrEqual: return "≤"
        case .equal: return "="
        case .notEqual: return "≠"
        }
    }
}

public struct AndroidSceneCondition: Codable, Equatable, Identifiable {
    public var id = UUID()
    public var taskType: Int
    public var compareType: Int
    public var expect: Double
    public var expectText: String?
    public var latitude: Double?
    public var longitude: Double?

    public var typeTitle: String {
        AndroidSceneTaskType(rawValue: taskType)?.title ?? "条件 \(taskType)"
    }
    public var compareTitle: String {
        AndroidSceneCompare(rawValue: compareType)?.title ?? "比较 \(compareType)"
    }
}

public struct AndroidScene: Codable, Equatable, Identifiable {
    public var id = UUID()
    public var name: String
    public var group: String
    public var state: Int
    public var delayTime: Int64
    public var runDelayTime: Int64
    public var runTask: String
    public var runNotTask: String
    public var conditions: [AndroidSceneCondition]

    public init(name: String = "", group: String = "未分组", state: Int = 1,
                delayTime: Int64 = 10, runDelayTime: Int64 = 0,
                runTask: String = "", runNotTask: String = "",
                conditions: [AndroidSceneCondition] = []) {
        self.name = name; self.group = group; self.state = state
        self.delayTime = delayTime; self.runDelayTime = runDelayTime
        self.runTask = runTask; self.runNotTask = runNotTask
        self.conditions = conditions
    }

    /// Wire JSON uses Android `w1.h.d` names and omits unset optional fields.
    public func androidObject() -> [String: Any] {
        var payload: [String: Any] = [
            "name": name,
            "group": group.isEmpty ? "未分组" : group,
            "state": state,
            "delayTime": delayTime,
            "runDelayTime": runDelayTime,
            "runTask": runTask,
            "runNotTask": runNotTask
        ]
        payload["conditions"] = conditions.map { condition -> [String: Any] in
            var item: [String: Any] = [
                "taskType": condition.taskType,
                "compareType": condition.compareType,
                "expect": condition.expect
            ]
            if let text = condition.expectText, !text.isEmpty { item["expectTxt"] = text }
            if let lat = condition.latitude, lat.isFinite, (-90.0 ... 90.0).contains(lat) { item["lat"] = lat }
            if let lng = condition.longitude, lng.isFinite, (-180.0 ... 180.0).contains(lng) { item["lng"] = lng }
            return item
        }
        return payload
    }

    /// Single scene in the Android array wrapper. Batch sync uses `androidObject()` to avoid nesting.
    public func androidJSON() throws -> Data {
        try JSONSerialization.data(withJSONObject: [androidObject()], options: [])
    }
}

public enum AndroidSceneSync {
    /// Exact AES-ECB PKCS#7 key from Android `b3.c0.b` (`MDizc0l1p5wyumv=`).
    public static let key = Data("MDizc0l1p5wyumv=".utf8)

    public static func encrypted(_ scenes: [AndroidScene]) throws -> String {
        let array = try JSONSerialization.data(withJSONObject: scenes.map { $0.androidObject() }, options: [])
        let keyBytes = Array(key)
        let padded = BydAES.ecbEncrypt(data: array, key: keyBytes)
        return padded.base64EncodedString()
    }

    /// Exact Android command: `<currentCar>同步=<base64(AES(json))>`.
    public static func command(vehicleId: String, scenes: [AndroidScene]) throws -> String {
        vehicleId + "同步=" + (try encrypted(scenes))
    }
}
