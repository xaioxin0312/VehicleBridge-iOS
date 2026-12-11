import Foundation
import Combine
import CoreBluetooth
import UIKit

struct BLEScanDevice: Identifiable {
    let id: UUID
    var name: String
    var rssi: Int?
    var observedAt: Date
    var connectable: Bool?
}

struct BLEDeviceSnapshot: Codable, Sendable {
    let name: String
    let coreBluetoothIdentifier: String
    let identifierMeaning: String
    let scanRSSI: Int?
    let scanObservedAt: Date
    let rssiUnit: String
}

struct BLEDescriptorSnapshot: Codable, Sendable {
    let uuid: String
}

struct BLECharacteristicSnapshot: Codable, Sendable {
    let uuid: String
    let properties: [String]
    let propertiesRawValue: UInt
    var descriptorDiscovery: String
    var descriptors: [BLEDescriptorSnapshot]
}

struct BLEServiceSnapshot: Codable, Sendable {
    let uuid: String
    let isPrimary: Bool
    var characteristicDiscovery: String
    var characteristics: [BLECharacteristicSnapshot]
}

struct BLEDiagnosticIssue: Codable, Sendable {
    let time: Date
    let stage: String
    let domain: String
    let code: Int
    let message: String
}

struct BLEGATTShapeCandidate: Codable, Sendable {
    let label: String
    let serviceUUID: String
    let evidence: String
}

struct BLEDiagnosticReport: Codable, Sendable {
    let diagnosticID: UUID
    let samplingStartedAt: Date
    var samplingFinishedAt: Date?
    let device: BLEDeviceSnapshot
    var outcome: String
    var services: [BLEServiceSnapshot]
    var errors: [BLEDiagnosticIssue]
    var truncated: Bool
    var shapeCandidates: [BLEGATTShapeCandidate]
    let interpretation: String
}

// Explicit export allowlist: no scan list, advertisements, MQTT state or userInfo.
struct BLEDiagnosticExport: Codable, Sendable {
    let schemaVersion: Int
    let exportedAt: Date
    let scope: String
    let report: BLEDiagnosticReport
}

struct BLEShareFile: Identifiable {
    let id = UUID()
    let url: URL
    let exportedAt: Date
    let diagnosticID: UUID
}

// Every central and peripheral relay belongs to one operation generation. The
// central's callbacks are delivered on .main; relay closures are installed there.
private final class BLECentralRelay: NSObject, CBCentralManagerDelegate {
    var onState: ((CBCentralManager) -> Void)?
    var onDiscover: ((CBCentralManager, CBPeripheral, [String: Any], NSNumber) -> Void)?
    var onConnect: ((CBCentralManager, CBPeripheral) -> Void)?
    var onFail: ((CBCentralManager, CBPeripheral, Error?) -> Void)?
    var onDisconnect: ((CBCentralManager, CBPeripheral, Error?) -> Void)?

    func centralManagerDidUpdateState(_ central: CBCentralManager) { onState?(central) }
    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        onDiscover?(central, peripheral, advertisementData, RSSI)
    }
    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) { onConnect?(central, peripheral) }
    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) { onFail?(central, peripheral, error) }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) { onDisconnect?(central, peripheral, error) }
}

private final class BLEPeripheralRelay: NSObject, CBPeripheralDelegate {
    var onServices: ((CBPeripheral, Error?) -> Void)?
    var onCharacteristics: ((CBPeripheral, CBService, Error?) -> Void)?
    var onDescriptors: ((CBPeripheral, CBCharacteristic, Error?) -> Void)?
    var onInvalidation: ((CBPeripheral, [CBService]) -> Void)?

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) { onServices?(peripheral, error) }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) { onCharacteristics?(peripheral, service, error) }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverDescriptorsFor characteristic: CBCharacteristic, error: Error?) { onDescriptors?(peripheral, characteristic, error) }
    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) { onInvalidation?(peripheral, invalidatedServices) }
}

private struct BLERetiringSession {
    let central: CBCentralManager
    let relay: BLECentralRelay
    let peripheral: CBPeripheral
}

private enum BLEReportFileWriter {
    static func write(_ snapshot: BLEDiagnosticExport) throws -> URL {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(snapshot)
        let root = try FileManager.default.url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let directory = root.appendingPathComponent("BLEDiagnostics", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("BLE-diagnostic-\(UUID().uuidString).json")
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        return url
    }
}

@MainActor
final class BLEDiagnosticsManager: ObservableObject {
    enum Phase: Equatable {
        case idle, preparingScan, scanning, connecting, discovering
    }
    private enum Mode: Equatable { case scan, diagnostic }
    private enum GATTStage: Equatable {
        case none, services, characteristics(ObjectIdentifier), descriptors(ObjectIdentifier)
    }
    private enum Limit {
        static let scanSeconds: TimeInterval = 15
        static let connectionSeconds: TimeInterval = 20
        static let discoverySeconds: TimeInterval = 30
        static let devices = 80
        static let services = 32
        static let characteristics = 128
        static let descriptors = 256
        static let errors = 64
        static let retiringSessions = 4
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var devices: [BLEScanDevice] = []
    @Published private(set) var status = "点击扫描后才会请求蓝牙权限。"
    @Published private(set) var report: BLEDiagnosticReport?
    @Published private(set) var isExporting = false
    @Published private(set) var exportMessage = ""
    @Published private(set) var exportFile: BLEShareFile?

    private var generation = UUID()
    private var mode: Mode?
    private var central: CBCentralManager?
    private var centralRelay: BLECentralRelay?
    private var selectedPeripheral: CBPeripheral?
    private var peripheralRelay: BLEPeripheralRelay?
    private var connectionWasRequested = false
    private var retiring: [UUID: BLERetiringSession] = [:]
    private var deadline: DispatchWorkItem?
    private var gattStage: GATTStage = .none
    private var serviceQueue: [CBService] = []
    private var characteristicQueue: [CBCharacteristic] = []
    private var currentService: CBService?
    private var currentCharacteristic: CBCharacteristic?
    private var serviceIndices: [ObjectIdentifier: Int] = [:]
    private var characteristicIndices: [ObjectIdentifier: Int] = [:]
    private var characteristicCount = 0
    private var descriptorCount = 0
    private var lifecycleSubscription: AnyCancellable?
    private var exportRevision = UUID()
    private var exportBackgroundTask: UIBackgroundTaskIdentifier = .invalid

    init() {
        // Inactive also covers system permission and share UI. Only actual
        // backgrounding revokes BLE; the report and share snapshot stay alive.
        lifecycleSubscription = NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.stopForBackground() }
    }

    var isBusy: Bool { phase != .idle }
    // Key transport must also wait for terminal callbacks after this page closes.
    var hasOutstandingOperations: Bool { isBusy || central != nil || !retiring.isEmpty }
    var isScanning: Bool { phase == .scanning || phase == .preparingScan }
    var canStartScan: Bool { !isBusy && retiring.count < Limit.retiringSessions }
    var cleanupMessage: String? {
        guard !retiring.isEmpty else { return nil }
        return "仍在等待 \(retiring.count) 个旧连接的系统终止回调；同一 UUID 的新连接暂时停用。若长期未结束，可关闭并重开系统蓝牙。报告和已保存快照仍保留。"
    }

    func canDiagnose(_ device: BLEScanDevice) -> Bool {
        (phase == .idle || isScanning) && device.connectable != false &&
            !retiring.values.contains(where: { $0.peripheral.identifier == device.id }) &&
            retiring.count < Limit.retiringSessions
    }

    func startScan() {
        guard UIApplication.shared.applicationState == .active, canStartScan else { return }
        devices = []
        status = "等待蓝牙权限和可用状态；扫描将在就绪后持续最多 15 秒。"
        installCentral(for: .scan)
        phase = .preparingScan
        armDeadline(seconds: Limit.connectionSeconds) { [weak self] in
            self?.stopScan(message: "蓝牙准备超时，请确认系统蓝牙和权限后重新点击扫描。")
        }
    }

    func stop() {
        if mode == .scan { stopScan(message: "扫描已停止，可手动选择列表中的设备。") }
        else if mode == .diagnostic { finish(outcome: "cancelledByUser", message: "本轮诊断已由用户停止。") }
    }

    func stopForBackground() {
        if mode == .scan { stopScan(message: "进入后台，扫描已停止；回到前台后手动重新扫描。") }
        else if mode == .diagnostic {
            appendIssue(stage: "lifecycle", message: "进入后台，已取消连接并保留所选设备的部分结果。")
            finish(outcome: "stoppedOnBackground", message: "进入后台，诊断已停止；部分结果可导出。")
        }
        devices = []
    }

    func stopForLeavingPage() {
        if mode == .scan { stopScan(message: "离开 BLE 页，扫描已停止。") }
        else if mode == .diagnostic { finish(outcome: "stoppedOnTabChange", message: "离开 BLE 页，诊断已停止；部分结果可导出。") }
    }

    func foregroundBecameActive() {
        guard UIApplication.shared.applicationState == .active, let central else { return }
        handleState(central, token: generation)
    }

    func diagnose(_ device: BLEScanDevice) {
        guard UIApplication.shared.applicationState == .active, canDiagnose(device),
              devices.contains(where: { $0.id == device.id }) else { return }
        if mode == .scan { stopScan(message: "扫描已停止。") }
        exportRevision = UUID()
        exportFile = nil
        exportMessage = ""
        report = BLEDiagnosticReport(
            diagnosticID: UUID(), samplingStartedAt: Date(), samplingFinishedAt: nil,
            device: BLEDeviceSnapshot(name: device.name, coreBluetoothIdentifier: device.id.uuidString,
                identifierMeaning: "本 App 的 CoreBluetooth UUID；非 MAC 地址，也非可移植车辆身份。",
                scanRSSI: device.rssi, scanObservedAt: device.observedAt, rssiUnit: "dBm; 127 is treated as unavailable"),
            outcome: "inProgress", services: [], errors: [], truncated: false, shapeCandidates: [],
            interpretation: "仅发现 GATT 结构和属性，不读取特征/描述符值、不写入、不订阅。形态相似不证明认证、车辆兼容性或数字钥匙能力；Legacy/KA 与 dkey 均未确认。")
        installCentral(for: .diagnostic)
        phase = .connecting
        status = "连接所选设备（最长 20 秒）；随后仅发现 GATT 结构。"
        armDeadline(seconds: Limit.connectionSeconds) { [weak self] in
            guard let self else { return }
            self.appendIssue(stage: "connect", message: "连接超过 20 秒，已取消。")
            self.finish(outcome: "connectionTimedOut", message: "连接超时；所选设备的部分结果可导出。")
        }
    }

    func exportSelected() {
        guard let report, !isExporting else { return }
        // Freeze the value before any asynchronous work or share lifecycle event.
        let snapshot = BLEDiagnosticExport(schemaVersion: 1, exportedAt: Date(),
            scope: "Selected device only; no values, secrets, advertisements or nearby-device list.", report: report)
        let revision = exportRevision
        isExporting = true
        exportMessage = "正在保存所选设备的 JSON 快照…"
        exportBackgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Save BLE diagnostic snapshot") { [weak self] in
            Task { @MainActor in self?.endExportBackgroundTask() }
        }
        Task { [weak self] in
            do {
                let url = try await Task.detached(priority: .utility) { try BLEReportFileWriter.write(snapshot) }.value
                guard let self else { return }
                self.isExporting = false
                self.endExportBackgroundTask()
                guard self.exportRevision == revision else { return }
                self.exportFile = BLEShareFile(url: url, exportedAt: snapshot.exportedAt, diagnosticID: snapshot.report.diagnosticID)
                self.exportMessage = "快照已保存到 App 的 Documents/BLEDiagnostics，可点击分享 JSON。"
            } catch {
                guard let self else { return }
                self.isExporting = false
                self.endExportBackgroundTask()
                if self.exportRevision == revision { self.exportMessage = "保存快照失败，请检查可用存储空间后重试。" }
            }
        }
    }

    private func endExportBackgroundTask() {
        if exportBackgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(exportBackgroundTask)
            exportBackgroundTask = .invalid
        }
    }

    private func installCentral(for mode: Mode) {
        // A fresh central is never shared with an earlier scan or connection.
        generation = UUID()
        let token = generation
        self.mode = mode
        let relay = BLECentralRelay()
        relay.onState = { [weak self] central in self?.handleState(central, token: token) }
        relay.onDiscover = { [weak self] central, peripheral, advertisement, rssi in
            self?.handleDiscovery(central, peripheral: peripheral, advertisement: advertisement, rssi: rssi, token: token)
        }
        relay.onConnect = { [weak self] central, peripheral in self?.handleConnect(central, peripheral: peripheral, token: token) }
        relay.onFail = { [weak self] central, peripheral, error in self?.handleTerminal(central, peripheral: peripheral, error: error, failed: true, token: token) }
        relay.onDisconnect = { [weak self] central, peripheral, error in self?.handleTerminal(central, peripheral: peripheral, error: error, failed: false, token: token) }
        centralRelay = relay
        central = CBCentralManager(delegate: relay, queue: .main, options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }

    private func isCurrent(_ central: CBCentralManager, token: UUID) -> Bool {
        token == generation && self.central === central
    }

    private func accepts(_ peripheral: CBPeripheral, token: UUID) -> Bool {
        token == generation && selectedPeripheral === peripheral && mode == .diagnostic &&
            phase == .discovering && central?.state == .poweredOn &&
            peripheral.state == .connected && UIApplication.shared.applicationState != .background
    }

    private func handleState(_ central: CBCentralManager, token: UUID) {
        guard isCurrent(central, token: token) else {
            if let old = retiring[token], old.central === central {
                switch central.state {
                case .poweredOn: central.cancelPeripheralConnection(old.peripheral)
                case .unknown: break
                default: releaseRetired(token)
                }
            }
            return
        }
        if UIApplication.shared.applicationState == .background { stopForBackground(); return }
        switch central.state {
        case .poweredOn:
            guard UIApplication.shared.applicationState == .active else { return }
            if mode == .scan && phase == .preparingScan {
                phase = .scanning
                status = "正在前台扫描（最多 15 秒 / 80 台）；请手动选择设备。"
                central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
                armDeadline(seconds: Limit.scanSeconds) { [weak self] in self?.stopScan(message: "15 秒扫描结束；列表只供手动选择，不会导出周边设备。") }
            } else if mode == .diagnostic && phase == .connecting && !connectionWasRequested {
                guard let idString = report?.device.coreBluetoothIdentifier, let id = UUID(uuidString: idString),
                      let peripheral = central.retrievePeripherals(withIdentifiers: [id]).first else {
                    appendIssue(stage: "retrieve", message: "系统未返回所选设备的引用，请重新扫描。")
                    finish(outcome: "peripheralUnavailable", message: "所选设备引用已失效，请重新扫描。", terminal: true)
                    return
                }
                guard !retiring.values.contains(where: { $0.peripheral === peripheral || $0.peripheral.identifier == peripheral.identifier }) else {
                    appendIssue(stage: "retrieve", message: "上一次连接仍在清理，请等待断开后重新扫描。")
                    finish(outcome: "previousSessionRetiring", message: "设备连接仍在清理，请稍后重试。", terminal: true)
                    return
                }
                selectedPeripheral = peripheral
                let relay = BLEPeripheralRelay()
                relay.onServices = { [weak self] p, error in self?.handleServices(p, error: error, token: token) }
                relay.onCharacteristics = { [weak self] p, service, error in self?.handleCharacteristics(p, service: service, error: error, token: token) }
                relay.onDescriptors = { [weak self] p, characteristic, error in self?.handleDescriptors(p, characteristic: characteristic, error: error, token: token) }
                relay.onInvalidation = { [weak self] p, services in
                    guard let self, self.accepts(p, token: token), services.contains(where: { self.serviceIndices[ObjectIdentifier($0)] != nil }) else { return }
                    self.appendIssue(stage: "servicesChanged", message: "服务结构发生变化，已停止本轮诊断；请重新扫描。")
                    self.finish(outcome: "servicesChanged", message: "服务结构已变化；保留变化前的部分结果。")
                }
                peripheralRelay = relay
                peripheral.delegate = relay
                connectionWasRequested = true
                central.connect(peripheral, options: nil)
            }
        case .unknown:
            // The first unknown state is normal while preparing the central.
            // Once radio work has started, freeze instead of reusing stale work.
            if phase == .scanning || phase == .discovering || (phase == .connecting && connectionWasRequested) {
                stopForBluetoothReset()
            }
        case .resetting:
            if phase != .idle { stopForBluetoothReset(terminal: true) }
        case .poweredOff: failForBluetoothState("系统蓝牙已关闭。")
        case .unauthorized: failForBluetoothState("蓝牙权限未开启，请在系统设置中允许此 App 使用蓝牙。")
        case .unsupported: failForBluetoothState("此设备未提供可用的 BLE 中央模式。")
        @unknown default: failForBluetoothState("系统返回未知蓝牙状态。")
        }
    }

    private func stopForBluetoothReset(terminal: Bool = false) {
        if mode == .diagnostic {
            appendIssue(stage: "bluetoothState", message: "蓝牙状态发生重置，已停止诊断；请重新扫描。")
            finish(outcome: "bluetoothReset", message: "蓝牙已重置；部分结果可导出，请重新扫描后重试。", terminal: terminal)
        } else if mode == .scan {
            stopScan(message: "蓝牙状态发生重置，扫描已停止；就绪后请重新点击扫描。")
        }
    }

    private func failForBluetoothState(_ message: String) {
        if mode == .diagnostic {
            appendIssue(stage: "bluetoothState", message: message)
            finish(outcome: "bluetoothUnavailable", message: message, terminal: central?.state == .poweredOff || central?.state == .unauthorized || central?.state == .unsupported)
        } else { stopScan(message: message) }
    }

    private func handleDiscovery(_ central: CBCentralManager, peripheral: CBPeripheral, advertisement: [String: Any], rssi: NSNumber, token: UUID) {
        guard isCurrent(central, token: token), phase == .scanning, mode == .scan,
              UIApplication.shared.applicationState != .background else { return }
        let name = Self.displayName((advertisement[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name)
        let value = rssi.intValue == 127 ? nil : rssi.intValue
        let connectable = (advertisement[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue
        let item = BLEScanDevice(id: peripheral.identifier, name: name, rssi: value, observedAt: Date(), connectable: connectable)
        if let index = devices.firstIndex(where: { $0.id == item.id }) { devices[index] = item }
        else if devices.count < Limit.devices { devices.append(item) }
        if devices.count >= Limit.devices { stopScan(message: "已达到 80 台设备的列表上限，扫描已停止。") }
    }

    private func handleConnect(_ central: CBCentralManager, peripheral: CBPeripheral, token: UUID) {
        if let old = retiring[token], old.central === central, old.peripheral === peripheral {
            if central.state == .poweredOn { central.cancelPeripheralConnection(peripheral) }
            return
        }
        guard isCurrent(central, token: token), selectedPeripheral === peripheral, phase == .connecting else { return }
        guard UIApplication.shared.applicationState != .background else { stopForBackground(); return }
        phase = .discovering
        status = "已连接，仅发现服务、特征属性和描述符 UUID（最长 30 秒）。"
        gattStage = .services
        armDeadline(seconds: Limit.discoverySeconds) { [weak self] in
            guard let self else { return }
            self.appendIssue(stage: "gattDiscovery", message: "GATT 发现超过 30 秒，已取消并保留部分结果。")
            self.finish(outcome: "discoveryTimedOut", message: "GATT 发现超时；部分结果可导出。")
        }
        peripheral.discoverServices(nil)
    }

    private func handleTerminal(_ central: CBCentralManager, peripheral: CBPeripheral, error: Error?, failed: Bool, token: UUID) {
        if let old = retiring[token], old.central === central, old.peripheral === peripheral { releaseRetired(token); return }
        guard isCurrent(central, token: token), selectedPeripheral === peripheral, mode == .diagnostic else { return }
        appendIssue(stage: failed ? "connect" : "disconnect", error: error,
            message: failed ? "所选设备连接失败。" : "结构发现完成前，所选设备连接已断开。")
        finish(outcome: failed ? "connectionFailed" : "disconnected", message: "连接已结束；所选设备的部分结果可导出。", terminal: true)
    }

    private func handleServices(_ peripheral: CBPeripheral, error: Error?, token: UUID) {
        guard accepts(peripheral, token: token), gattStage == .services else { return }
        gattStage = .none
        if let error {
            appendIssue(stage: "discoverServices", error: error, message: "服务发现返回错误。")
            finish(outcome: "serviceDiscoveryFailed", message: "服务发现失败；部分结果可导出。")
            return
        }
        let all = peripheral.services ?? []
        if all.count > Limit.services { recordLimit("服务数量超过 32，结果已截断。") }
        var seen = Set<ObjectIdentifier>()
        serviceQueue = Array(all.filter { seen.insert(ObjectIdentifier($0)).inserted }.prefix(Limit.services))
        report?.services = serviceQueue.map { BLEServiceSnapshot(uuid: $0.uuid.uuidString, isPrimary: $0.isPrimary, characteristicDiscovery: "pending", characteristics: []) }
        serviceIndices = Dictionary(uniqueKeysWithValues: serviceQueue.enumerated().map { (ObjectIdentifier($0.element), $0.offset) })
        if serviceQueue.isEmpty { appendIssue(stage: "discoverServices", message: "未发现可列出的服务。") }
        discoverNextService(peripheral)
    }

    private func discoverNextService(_ peripheral: CBPeripheral) {
        guard phase == .discovering else { return }
        currentCharacteristic = nil
        characteristicQueue = []
        characteristicIndices = [:]
        guard !serviceQueue.isEmpty else {
            finish(outcome: report?.errors.isEmpty == true ? "completed" : "completedWithIssues", message: "GATT 结构诊断结束，已请求断开；可生成所选设备 JSON。")
            return
        }
        let service = serviceQueue.removeFirst()
        currentService = service
        gattStage = .characteristics(ObjectIdentifier(service))
        peripheral.discoverCharacteristics(nil, for: service)
    }

    private func handleCharacteristics(_ peripheral: CBPeripheral, service: CBService, error: Error?, token: UUID) {
        guard accepts(peripheral, token: token), currentService === service,
              gattStage == .characteristics(ObjectIdentifier(service)),
              peripheral.services?.contains(where: { $0 === service }) == true,
              let serviceIndex = serviceIndices[ObjectIdentifier(service)] else { return }
        gattStage = .none
        if let error {
            report?.services[serviceIndex].characteristicDiscovery = "error"
            appendIssue(stage: "discoverCharacteristics", error: error, message: "一个服务的特征发现返回错误。")
            discoverNextService(peripheral)
            return
        }
        let all = service.characteristics ?? []
        let capacity = max(0, Limit.characteristics - characteristicCount)
        if all.count > capacity { recordLimit("特征总数超过 128，结果已截断。") }
        var seen = Set<ObjectIdentifier>()
        characteristicQueue = Array(all.filter { $0.service === service && seen.insert(ObjectIdentifier($0)).inserted }.prefix(capacity))
        characteristicCount += characteristicQueue.count
        report?.services[serviceIndex].characteristicDiscovery = all.count > capacity ? "truncated" : "complete"
        report?.services[serviceIndex].characteristics = characteristicQueue.map {
            BLECharacteristicSnapshot(uuid: $0.uuid.uuidString, properties: Self.propertyNames($0.properties),
                propertiesRawValue: $0.properties.rawValue, descriptorDiscovery: "pending", descriptors: [])
        }
        characteristicIndices = Dictionary(uniqueKeysWithValues: characteristicQueue.enumerated().map { (ObjectIdentifier($0.element), $0.offset) })
        discoverNextDescriptor(peripheral)
    }

    private func discoverNextDescriptor(_ peripheral: CBPeripheral) {
        guard phase == .discovering, let service = currentService, let serviceIndex = serviceIndices[ObjectIdentifier(service)] else { return }
        guard !characteristicQueue.isEmpty else { discoverNextService(peripheral); return }
        let characteristic = characteristicQueue.removeFirst()
        if descriptorCount >= Limit.descriptors {
            if let index = characteristicIndices[ObjectIdentifier(characteristic)] {
                report?.services[serviceIndex].characteristics[index].descriptorDiscovery = "skippedAtLimit"
            }
            recordLimit("描述符总数达到 256，剩余描述符发现已跳过。")
            discoverNextDescriptor(peripheral)
            return
        }
        currentCharacteristic = characteristic
        gattStage = .descriptors(ObjectIdentifier(characteristic))
        peripheral.discoverDescriptors(for: characteristic)
    }

    private func handleDescriptors(_ peripheral: CBPeripheral, characteristic: CBCharacteristic, error: Error?, token: UUID) {
        guard accepts(peripheral, token: token), currentCharacteristic === characteristic,
              gattStage == .descriptors(ObjectIdentifier(characteristic)),
              let service = currentService, characteristic.service === service,
              service.characteristics?.contains(where: { $0 === characteristic }) == true,
              let serviceIndex = serviceIndices[ObjectIdentifier(service)],
              let index = characteristicIndices[ObjectIdentifier(characteristic)] else { return }
        gattStage = .none
        if let error {
            report?.services[serviceIndex].characteristics[index].descriptorDiscovery = "error"
            appendIssue(stage: "discoverDescriptors", error: error, message: "一个特征的描述符发现返回错误。")
        } else {
            let all = characteristic.descriptors ?? []
            let capacity = max(0, Limit.descriptors - descriptorCount)
            let descriptors = Array(all.prefix(capacity))
            descriptorCount += descriptors.count
            report?.services[serviceIndex].characteristics[index].descriptorDiscovery = all.count > capacity ? "truncated" : "complete"
            report?.services[serviceIndex].characteristics[index].descriptors = descriptors.map { BLEDescriptorSnapshot(uuid: $0.uuid.uuidString) }
            if all.count > capacity { recordLimit("描述符总数超过 256，结果已截断。") }
        }
        discoverNextDescriptor(peripheral)
    }

    private func appendIssue(stage: String, error: Error? = nil, message: String) {
        guard report != nil else { return }
        guard report!.errors.count < Limit.errors else { report?.truncated = true; return }
        let nsError = error as NSError?
        let knownDomains = ["CBErrorDomain", "CBATTErrorDomain", "NSPOSIXErrorDomain", "NSCocoaErrorDomain"]
        let domain = nsError.map { knownDomains.contains($0.domain) ? $0.domain : "CoreBluetooth" } ?? "BLEDiagnostics"
        report?.errors.append(BLEDiagnosticIssue(time: Date(), stage: stage, domain: domain, code: nsError?.code ?? 0, message: message))
    }

    private func recordLimit(_ message: String) {
        report?.truncated = true
        appendIssue(stage: "resourceLimit", message: message)
    }

    private func finish(outcome: String, message: String, terminal: Bool = false) {
        guard mode == .diagnostic else { return }
        report?.outcome = outcome
        report?.samplingFinishedAt = Date()
        report?.shapeCandidates = Self.shapeCandidates(report?.services ?? [])
        status = message
        retireCurrent(terminal: terminal)
    }

    private func stopScan(message: String) {
        guard mode == .scan else { return }
        status = message
        retireCurrent(terminal: true)
    }

    private func retireCurrent(terminal: Bool) {
        deadline?.cancel()
        deadline = nil
        let token = generation
        generation = UUID() // Invalidate timeout and peripheral callbacks first.
        if let central {
            if central.state == .poweredOn { central.stopScan() }
            selectedPeripheral?.delegate = nil
            if let peripheral = selectedPeripheral, connectionWasRequested, !terminal, let relay = centralRelay {
                // Keep this central alive until its terminal callback. Reconnection
                // to this identifier is blocked meanwhile; no delegate is reused.
                retiring[token] = BLERetiringSession(central: central, relay: relay, peripheral: peripheral)
                if central.state == .poweredOn { central.cancelPeripheralConnection(peripheral) }
            } else { central.delegate = nil }
        }
        central = nil
        centralRelay = nil
        selectedPeripheral = nil
        peripheralRelay = nil
        connectionWasRequested = false
        mode = nil
        phase = .idle
        gattStage = .none
        serviceQueue = []
        characteristicQueue = []
        currentService = nil
        currentCharacteristic = nil
        serviceIndices = [:]
        characteristicIndices = [:]
        characteristicCount = 0
        descriptorCount = 0
    }

    private func releaseRetired(_ token: UUID) {
        guard let old = retiring.removeValue(forKey: token) else { return }
        old.peripheral.delegate = nil
        old.central.delegate = nil
        // No report/status mutation: a newer selection owns those values.
        objectWillChange.send()
    }

    private func armDeadline(seconds: TimeInterval, action: @escaping @MainActor () -> Void) {
        deadline?.cancel()
        let token = generation
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.generation == token else { return }
            action()
        }
        deadline = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    private static func displayName(_ value: String?) -> String {
        let clean = String((value ?? "").unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }).trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? "未命名 BLE 设备" : String(clean.prefix(80))
    }

    private static func propertyNames(_ value: CBCharacteristicProperties) -> [String] {
        let names: [(CBCharacteristicProperties, String)] = [
            (.broadcast, "broadcast"), (.read, "read"), (.writeWithoutResponse, "writeWithoutResponse"),
            (.write, "write"), (.notify, "notify"), (.indicate, "indicate"),
            (.authenticatedSignedWrites, "authenticatedSignedWrites"), (.extendedProperties, "extendedProperties"),
            (.notifyEncryptionRequired, "notifyEncryptionRequired"), (.indicateEncryptionRequired, "indicateEncryptionRequired")
        ]
        return names.compactMap { value.contains($0.0) ? $0.1 : nil }
    }

    private static func shapeCandidates(_ services: [BLEServiceSnapshot]) -> [BLEGATTShapeCandidate] {
        services.compactMap { service in
            let writable = service.characteristics.contains { $0.properties.contains("write") || $0.properties.contains("writeWithoutResponse") }
            let notifiable = service.characteristics.contains { $0.properties.contains("notify") || $0.properties.contains("indicate") }
            guard writable && notifiable else { return nil }
            return BLEGATTShapeCandidate(label: "可写 + 通知属性的 GATT 形态候选", serviceUUID: service.uuid,
                evidence: "同一服务声明可写及 notify/indicate 特征；仅结构相似，未发送数据、订阅或认证，未确认 Legacy/KA、dkey 或车辆兼容性。")
        }
    }
}
