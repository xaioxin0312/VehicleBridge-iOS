import Foundation
import Combine

@MainActor
final class DmAndroidSettingsStore: ObservableObject {
    static let shared = DmAndroidSettingsStore()
    private let defaults = UserDefaults.standard
    private let noticeKey = "dm.notifications.enabledApps"
    private let keepAliveKey = "dm.keepAlive.enabled"
    private let widgetKey = "dm.widget.config"
    private let autoKey = "dm.ble.automation"

    @Published var notificationApps: Set<String> {
        didSet { defaults.set(Array(notificationApps), forKey: noticeKey) }
    }
    @Published var keepAliveEnabled: Bool {
        didSet { defaults.set(keepAliveEnabled, forKey: keepAliveKey) }
    }
    @Published var widgetConfig: WidgetConfig {
        didSet { if let data = try? JSONEncoder().encode(widgetConfig) { defaults.set(data, forKey: widgetKey) } }
    }
    @Published var bleAutomation: BleAutomationConfig {
        didSet { if let data = try? JSONEncoder().encode(bleAutomation) { defaults.set(data, forKey: autoKey) } }
    }

    struct WidgetConfig: Codable, Equatable {
        var theme: String = "跟随主题"
        var opacity: Double = 0.9
        var buttons: [String] = ["解锁", "锁车", "关车窗", "开后备箱"]
    }

    struct BleAutomationConfig: Codable, Equatable {
        var unlockOnApproach = false
        var lockOnLeave = false
        var closeWindowsOnLeave = true
        var stallOnLeave = false
        var unlockOpensAC = false
        var temporaryDeparture = false
    }

    private init() {
        notificationApps = Set(defaults.stringArray(forKey: noticeKey) ?? [])
        keepAliveEnabled = defaults.bool(forKey: keepAliveKey)
        if let data = defaults.data(forKey: widgetKey), let value = try? JSONDecoder().decode(WidgetConfig.self, from: data) {
            widgetConfig = value
        } else {
            widgetConfig = WidgetConfig()
        }
        if let data = defaults.data(forKey: autoKey), let value = try? JSONDecoder().decode(BleAutomationConfig.self, from: data) {
            bleAutomation = value
        } else {
            bleAutomation = BleAutomationConfig()
        }
    }

    func setNotificationApp(_ app: String, enabled: Bool) {
        if enabled { notificationApps.insert(app) } else { notificationApps.remove(app) }
    }
}

/// 数据备份和恢复：导出可导入的 JSON 包，内容包含车辆场景、自定义命令和兼容设置。
@MainActor
enum DmBackupCodec {
    static let schema = "vehiclebridge.backup.v1"

    struct Payload: Codable {
        var schema: String
        var exportedAt: Int64
        var settings: DmAndroidSettingsStore.WidgetConfig?
        var bleAutomation: DmAndroidSettingsStore.BleAutomationConfig?
        var scenes: [AndroidScene]
        var customCommands: [[String: String]]
        var cloudData: Data?
        var notificationApps: [String]?
        var keepAliveEnabled: Bool?
        var themeMode: String?
        var confirmControl: Bool?
        var cardOpacity: Double?
    }

    static func export(settings: DmAndroidSettingsStore = .shared) -> Data {
        let defaults = UserDefaults.standard
        let scenes: [AndroidScene]
        if let data = defaults.data(forKey: "dmqtt_scenes.items"),
           let decoded = try? JSONDecoder().decode([AndroidScene].self, from: data) {
            scenes = decoded
        } else {
            scenes = []
        }
        let commands: [[String: String]]
        if let data = defaults.data(forKey: "dm.custom.headUnit.commands"),
           let decoded = try? JSONDecoder().decode([DmMoreControlView.CustomHeadUnitCommand].self, from: data) {
            commands = decoded.map { ["id": $0.id.uuidString, "name": $0.name, "command": $0.command] }
        } else {
            commands = []
        }
        let payload = Payload(schema: schema,
                              exportedAt: Int64(Date().timeIntervalSince1970 * 1000),
                              settings: settings.widgetConfig,
                              bleAutomation: settings.bleAutomation,
                              scenes: scenes,
                              customCommands: commands,
                              cloudData: defaults.data(forKey: "vehicle.lastReport.v1"),
                               notificationApps: settings.notificationApps.sorted(),
                               keepAliveEnabled: settings.keepAliveEnabled,
                               themeMode: defaults.string(forKey: "dm.themeMode") ?? DmThemeMode.system.rawValue,
                               confirmControl: defaults.object(forKey: "dm.confirmControl") as? Bool ?? false,
                               cardOpacity: defaults.object(forKey: "dm.cardOpacity") as? Double ?? 90.0)
        return (try? JSONEncoder().encode(payload)) ?? Data()
    }

    static func restore(_ data: Data, settings: DmAndroidSettingsStore = .shared) -> Bool {
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data),
              payload.schema == schema else { return false }
        let defaults = UserDefaults.standard
        if let encoded = try? JSONEncoder().encode(payload.scenes) {
            defaults.set(encoded, forKey: "dmqtt_scenes.items")
        }
        let restoredCommands = payload.customCommands.compactMap { item -> DmMoreControlView.CustomHeadUnitCommand? in
            guard let name = item["name"], let command = item["command"] else { return nil }
            return DmMoreControlView.CustomHeadUnitCommand(id: UUID(uuidString: item["id"] ?? "") ?? UUID(),
                                                           name: name, command: command)
        }
        if let encoded = try? JSONEncoder().encode(restoredCommands) {
            defaults.set(encoded, forKey: "dm.custom.headUnit.commands")
        }
        if let apps = payload.notificationApps { settings.notificationApps = Set(apps) }
        if let keepAlive = payload.keepAliveEnabled { settings.keepAliveEnabled = keepAlive }
        if let theme = payload.themeMode { defaults.set(theme, forKey: "dm.themeMode") }
        if let confirm = payload.confirmControl { defaults.set(confirm, forKey: "dm.confirmControl") }
        if let opacity = payload.cardOpacity, opacity.isFinite {
            defaults.set(min(100, max(30, opacity)), forKey: "dm.cardOpacity")
        }
        if let widget = payload.settings { settings.widgetConfig = widget }
        if let ble = payload.bleAutomation { settings.bleAutomation = ble }
        if let cloud = payload.cloudData {
            defaults.set(cloud, forKey: "vehicle.lastReport.v1")
        } else {
            defaults.removeObject(forKey: "vehicle.lastReport.v1")
        }
        return true
    }
}

