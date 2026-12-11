import Foundation
import Combine
import UIKit

struct VehicleKeyDevice: Identifiable {
    let id: String
    let name: String
    let rssi: Int?
    let advertisedServices: [String]
    let configuredServiceAdvertised: Bool
    let hasGATT: Bool
    let gattComplete: Bool
    let matchesOriginalKeyProfile: Bool

    init?(_ record: NSDictionary) {
        guard let identifier = record["identifier"] as? String else { return nil }
        id = identifier
        let name = (record["name"] as? String ?? "").unicodeScalars.filter {
            !CharacterSet.controlCharacters.contains($0)
        }
        let cleaned = String(String.UnicodeScalarView(name)).trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = cleaned.isEmpty ? "未命名设备" : String(cleaned.prefix(80))
        let value = (record["rssi"] as? NSNumber)?.intValue
        rssi = value.flatMap { (-127 ... -1).contains($0) ? $0 : nil }
        advertisedServices = Array((record["services"] as? [String] ?? []).prefix(32))
        configuredServiceAdvertised = (record["configuredServiceAdvertised"] as? NSNumber)?.boolValue ?? false
        hasGATT = !(record["gattServices"] as? [NSDictionary] ?? []).isEmpty
        gattComplete = (record["gattComplete"] as? NSNumber)?.boolValue ?? false
        matchesOriginalKeyProfile = OriginalBydKeyProfile.matches(
            services: record["gattServices"] as? [NSDictionary] ?? [], complete: gattComplete)
    }
}

enum VehicleKeyCommand: UInt8, Identifiable {
    case unlock = 0x05
    case lock = 0x07
    var id: UInt8 { rawValue }
    var title: String { self == .unlock ? "手动解锁" : "手动上锁" }
    var symbol: String { self == .unlock ? "lock.open.fill" : "lock.fill" }
}

struct VehicleKeyResult: Identifiable {
    let id = UUID()
    let command: String
    let confirmed: Bool
    let message: String
    let receivedAt: Date
}

// This adapter owns no credential fields. The only stored credential is the
// ObjC transport's exact app-scoped, device-bound Keychain item.
@MainActor
final class VehicleKeyModel: ObservableObject {
    @Published private(set) var devices: [VehicleKeyDevice] = []
    @Published private(set) var message = ""
    @Published private(set) var lastResult: VehicleKeyResult?
    @Published private(set) var diagnosticsPageOpen = false
    @Published private(set) var temporarilyPaused = false
    @Published private(set) var stagedOfficialMaterial: BleCredentialSet?
    @Published private(set) var officialBinding: OfficialCloudPeripheralBinding?
    /// Persists association metadata separately; it never authorizes a BLE write.
    var onOfficialBinding: ((OfficialCloudPeripheralBinding) -> Void)?
    private let journal = VehicleCommandJournal()
    private var liveReservation: VehicleCommandJournal.Reservation?
    private let coordinator = SKCoordinator()
    private let diagnostics: BLEDiagnosticsManager
    private var diagnosticSubscription: AnyCancellable?

    init(diagnostics: BLEDiagnosticsManager) {
        self.diagnostics = diagnostics
        coordinator.link.codec = VehicleVerifiedCodec()
        coordinator.link.reserveCommand = { [weak self] sessionText, command in
            guard let self, Thread.isMainThread, !self.temporarilyPaused,
                  !self.blockedByDiagnostics, UIApplication.shared.applicationState == .active,
                  let sessionID = UUID(uuidString: sessionText) else { return nil }
            do {
                let reservation = try self.journal.reserve(sessionID: sessionID, command: command,
                                                           uptime: ProcessInfo.processInfo.systemUptime)
                self.liveReservation = reservation
                self.objectWillChange.send()
                return ["counter": NSNumber(value: reservation.counter),
                        "deadline": NSNumber(value: reservation.deadline),
                        "operationID": reservation.operationID.uuidString,
                        "sessionID": reservation.sessionID.uuidString]
            } catch {
                self.message = error.localizedDescription
                self.refresh()
                return nil
            }
        }
        coordinator.link.recordProtocolACK = { [weak self] operationText, sessionText, command, counter, uptime in
            guard let self, Thread.isMainThread, !self.temporarilyPaused,
                  !self.blockedByDiagnostics, UIApplication.shared.applicationState == .active,
                  let reservation = self.liveReservation,
                  reservation.operationID == UUID(uuidString: operationText),
                  reservation.sessionID == UUID(uuidString: sessionText),
                  reservation.command == command, reservation.counter == counter else { return false }
            do {
                try self.journal.recordProtocolACK(reservation, receivedUptime: uptime)
                self.objectWillChange.send()
                return true
            } catch {
                self.message = error.localizedDescription
                self.refresh()
                return false
            }
        }
        coordinator.onChange = { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
        diagnosticSubscription = diagnostics.objectWillChange.sink { [weak self] _ in
            // @Published sends before mutation; publish the barrier after it commits.
            DispatchQueue.main.async { [weak self] in self?.objectWillChange.send() }
        }
        refresh()
    }

    var status: String { coordinator.link.status }
    var selectedIdentifier: String? { coordinator.link.selectedIdentifier }
    var selectedDevice: VehicleKeyDevice? { devices.first { $0.id == selectedIdentifier } }
    var hasKey: Bool { coordinator.link.hasKey }
    var bindingMatchesSelection: Bool { coordinator.link.bindingMatchesSelection }
    var authenticated: Bool { coordinator.link.authenticated }
    var busy: Bool { coordinator.link.busy }
    var scanning: Bool { coordinator.link.scanning || coordinator.link.scanRequested }
    var hasOutstandingOperations: Bool { coordinator.link.hasOutstandingOperations }
    var blockedByDiagnostics: Bool { diagnosticsPageOpen || diagnostics.hasOutstandingOperations }
    var canScan: Bool { !temporarilyPaused && !hasOutstandingOperations && !blockedByDiagnostics }
    var canInspect: Bool { !temporarilyPaused && selectedDevice != nil && !hasOutstandingOperations && !blockedByDiagnostics }
    var canImport: Bool { !temporarilyPaused && selectedDevice != nil && !busy && !hasOutstandingOperations && !blockedByDiagnostics }
    var canAuthenticate: Bool { protocolSendEnabled && !temporarilyPaused && journal.ready && targetConfigurationComplete && bindingMatchesSelection && selectedDevice != nil && !hasOutstandingOperations && !blockedByDiagnostics }
    var canControl: Bool { protocolSendEnabled && !temporarilyPaused && journal.ready && authenticated && !busy && !blockedByDiagnostics }
    var canConfigureOriginalProfile: Bool {
        canImport && bindingMatchesSelection && selectedDevice?.matchesOriginalKeyProfile == true
    }
    var canBindOfficialDK: Bool {
        canImport && stagedOfficialMaterial?.family == .dk && stagedOfficialMaterial?.hasUsableMaterial == true
    }
    var journalStatus: String { journal.status }
    var needsPhysicalReview: Bool { journal.needsPhysicalReview }
    var manualACKsConfirmed: Bool { coordinator.manualACKsConfirmed }
    var protocolSendEnabled: Bool { coordinator.link.protocolSendEnabled }
    var targetConfigurationComplete: Bool { coordinator.link.targetConfigurationComplete }
    var targetConfigurationStatus: String { coordinator.link.targetConfigurationStatus }
    var automationSendEnabled: Bool { coordinator.automationSendEnabled }
    var automaticUnlock: Bool { coordinator.autoUnlock }
    var automaticLock: Bool { coordinator.autoLock }
    var nearRSSI: Int { coordinator.nearRSSI }
    var farRSSI: Int { coordinator.farRSSI }
    var automationStatus: String { coordinator.automationStatus }
    var beaconRequired: Bool { coordinator.beaconRequired }
    var beaconStatus: String { coordinator.beaconStatus }
    var signalRSSI: Int? {
        guard let number = coordinator.link.signalRSSI?.intValue, (-127 ... -1).contains(number) else { return nil }
        return number
    }
    var gattText: String { coordinator.gattDiagnosticText() }
    var diagnosticText: String { coordinator.diagnosticText() }
    var events: [String] { coordinator.link.events }
    var bindingText: String {
        if !hasKey { return "尚未导入钥匙" }
        return bindingMatchesSelection ? "钥匙已绑定当前所选 UUID" : "钥匙已保存；请选择原绑定设备，或为新设备重新导入"
    }
    var diagnosticBarrierText: String? {
        if diagnosticsPageOpen { return "高级只读诊断正在打开，钥匙 BLE 操作暂停。" }
        return diagnostics.hasOutstandingOperations ? "等待高级诊断旧连接的系统终止回调；完成后恢复钥匙入口。" : nil
    }

    private func refresh() {
        objectWillChange.send()
        devices = coordinator.link.devices.compactMap { VehicleKeyDevice($0 as NSDictionary) }
        journal.select(peerIdentifier: selectedIdentifier)
    }

    private func permitNewOperation() -> Bool {
        guard !temporarilyPaused else {
            message = "临时下车已暂停；请先显式结束暂停，再手动发起操作。"
            return false
        }
        guard !blockedByDiagnostics else {
            message = "请结束高级诊断并等待旧连接清理完成。"
            return false
        }
        guard UIApplication.shared.applicationState == .active else {
            message = "请回到前台后手动发起操作。"
            return false
        }
        message = ""
        return true
    }

    func startScan() {
        guard permitNewOperation(), canScan else { return }
        coordinator.link.startScan()
        refresh()
    }

    func stopScan() { coordinator.link.stopScan(); refresh() }
    func stopScanForLeavingPage() { if scanning { stopScan() } }
    func foregroundBecameActive() {
        if coordinator.link.scanRequested && !temporarilyPaused && !blockedByDiagnostics { coordinator.link.startScan() }
        refresh()
    }

    func select(_ device: VehicleKeyDevice) {
        guard permitNewOperation(), !authenticated,
              !hasOutstandingOperations || scanning else { return }
        do {
            try coordinator.link.select(identifier: device.id)
            coordinator.invalidateVerification()
        } catch { message = error.localizedDescription }
        refresh()
    }

    func inspectSelected() {
        guard permitNewOperation(), canInspect else { return }
        coordinator.link.inspectSelected()
        refresh()
    }

    func importTarget(from url: URL) {
        guard permitNewOperation(), canImport else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var data = try handle.read(upToCount: 4097) ?? Data()
            defer { data.resetBytes(in: 0..<data.count) }
            guard !data.isEmpty, data.count <= 4096 else { message = "目标 JSON 需为 1 至 4096 字节。"; return }
            try coordinator.link.importTarget(json: data)
            coordinator.invalidateVerification()
            if let counter = coordinator.link.configuredNextCounter {
                guard let explicit = UInt16(exactly: counter.int64Value) else { throw VehicleCommandJournal.JournalError.malformed }
                try journal.initializeIfAbsent(explicitNextCounter: explicit)
            }
            lastResult = nil
            message = targetConfigurationStatus
        } catch {
            let nsError = error as NSError
            message = nsError.domain == "SongKey16.BLE" ? nsError.localizedDescription : "读取目标文件失败，请重新选择本地 JSON。"
        }
        refresh()
    }

    func clearTargetConfiguration() {
        coordinator.invalidateVerification(); coordinator.link.clearTargetConfiguration(); lastResult = nil; refresh()
    }

    func importKey(from url: URL) {
        guard permitNewOperation(), canImport else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var data = try handle.read(upToCount: 4097) ?? Data()
            defer { data.resetBytes(in: 0..<data.count) }
            guard !data.isEmpty, data.count <= 4096 else {
                message = "钥匙 JSON 需为 1 至 4096 字节。"
                return
            }
            // Parser errors are fixed strings; neither JSON nor key bytes are logged.
            try coordinator.link.importKey(json: data)
            coordinator.invalidateVerification()
            lastResult = nil
            message = "钥匙已与当前所选设备一同保存；请配置明确目标规则并显式连接，实车兼容性待验证。"
        } catch {
            // Do not surface file-provider paths or file contents in diagnostics.
            let nsError = error as NSError
            message = nsError.domain == "SongKey16.BLE" ? nsError.localizedDescription : "读取钥匙文件失败，请重新选择一个本地 JSON 文件。"
        }
        refresh()
    }

    /// Cloud refresh only stages material. Existing binding, counters and pending
    /// transactions are retained until a separate, explicit user action.
    func stageOfficialMaterial(_ material: BleCredentialSet?, authorizationID: UUID?) {
        guard let material, material.authorizationID == authorizationID else {
            stagedOfficialMaterial = nil
            return
        }
        stagedOfficialMaterial = material
    }

    func bindStagedOfficialDK(keyNumber: String) {
        guard permitNewOperation(), canBindOfficialDK,
              let material = stagedOfficialMaterial, let identifier = selectedIdentifier else { return }
        do {
            var prepared = try OfficialKeyBindingPreparation.prepare(
                material: material, peripheralIdentifier: identifier, explicitKeyNumber: keyNumber,
                boundAtMilliseconds: Int64(Date().timeIntervalSince1970 * 1000))
            defer { prepared.keyJSON.resetBytes(in: 0..<prepared.keyJSON.count) }
            try coordinator.link.importKey(json: prepared.keyJSON)
            coordinator.invalidateVerification()
            liveReservation = nil
            lastResult = nil
            officialBinding = prepared.binding
            onOfficialBinding?(prepared.binding)
            message = "官方 DK 已绑定所选本机设备；历史 counter 与未知结果记录保留。请配置已匹配的 GATT，再显式认证。"
        } catch {
            message = (error as? LocalizedError)?.errorDescription ?? "官方材料绑定失败；请核对材料与所选设备。"
        }
        refresh()
    }

    func configureOriginalTarget(counter: String) {
        guard permitNewOperation(), canConfigureOriginalProfile, let identifier = selectedIdentifier else { return }
        do {
            let value = try OriginalBydKeyProfile.explicitCounter(counter)
            let data = try OriginalBydKeyProfile.targetJSON(peripheralIdentifier: identifier, nextCounter: value)
            try coordinator.link.importTarget(json: data)
            coordinator.invalidateVerification()
            try journal.initializeIfAbsent(explicitNextCounter: value)
            lastResult = nil
            message = "已采用原版 APK 的精确 GATT 与 DK 规则；counter 按本机历史高水位保存，等待显式认证。"
        } catch is OriginalBydKeyProfile.ProfileError {
            message = "请填写明确的 0 至 65535 起始 counter；原版静态初值为 1。"
        } catch {
            message = (error as? LocalizedError)?.errorDescription ?? "目标配置保存失败；发送保持未就绪。"
        }
        refresh()
    }

    func removeKey() {
        coordinator.invalidateVerification()
        coordinator.link.removeKey()
        officialBinding = nil
        lastResult = nil
        message = "已请求移除本应用的绑定钥匙；请查看连接状态中的结果。"
        refresh()
    }

    func connect() {
        guard permitNewOperation(), canAuthenticate else { return }
        coordinator.invalidateVerification()
        lastResult = nil
        liveReservation = nil // Persistent pending/recovery metadata is never cleared here.
        coordinator.link.connect()
        refresh()
    }

    func disconnect() {
        coordinator.invalidateVerification()
        coordinator.link.disconnect()
        refresh()
    }

    func stopForBackground() {
        // The core also observes backgrounding. Revocation is idempotent and
        // clears manual proof even if BLE is already disconnected.
        coordinator.invalidateVerification()
        coordinator.link.disconnect()
        refresh()
    }

    func perform(_ command: VehicleKeyCommand) {
        guard permitNewOperation(), canControl else { return }
        message = "等待车辆协议确认；写入完成本身不代表执行成功。"
        let commandPeer = selectedIdentifier
        coordinator.manualControl(command.rawValue) { [weak self] confirmed, text in
            Task { @MainActor in
                guard let self, self.selectedIdentifier == commandPeer else { return }
                self.lastResult = VehicleKeyResult(command: command.title, confirmed: confirmed, message: text, receivedAt: Date())
                self.message = confirmed ? "已收到匹配的协议正回包，请现场核实物理门锁。" : "本次指令结果未确认；不会自动重发，请现场核实。"
                self.refresh()
            }
        }
        refresh()
    }

    func setAutomation(unlock: Bool, lock: Bool) {
        let increases = (unlock && !automaticUnlock) || (lock && !automaticLock)
        if increases && (!permitNewOperation() || temporarilyPaused) { return }
        do {
            try coordinator.setAutomation(unlock: unlock, lock: lock)
            message = ""
        } catch { message = error.localizedDescription }
        refresh()
    }

    func pauseForTemporaryExit() {
        temporarilyPaused = true
        coordinator.invalidateVerification()
        coordinator.link.disconnect()
        message = "临时下车暂停：已停止扫描、断开并关闭预览；计数与未知结果记录保留。"
        refresh()
    }

    func resumeAfterTemporaryExit() {
        temporarilyPaused = false
        coordinator.invalidateVerification()
        message = "已结束临时暂停；请显式扫描、选择和连接。预览与发送保持关闭，不自动重连。"
        refresh()
    }

    func recordLocalPhysicalReview() {
        guard permitNewOperation(), !hasOutstandingOperations else { return }
        do {
            try journal.recordLocalPhysicalReview()
            message = "已记录您完成现场核对；它不是车辆传感状态，不重发、不重置 counter。"
        } catch { message = error.localizedDescription }
        refresh()
    }

    func stopAutomation() {
        coordinator.invalidateVerification()
        message = "阈值预览已关闭；持久事务记录保留，实际锁态仍未知。"
        refresh()
    }

    func setThresholds(near: Int, far: Int) {
        guard permitNewOperation() else { return }
        do {
            try coordinator.setThresholds(near: near, far: far)
            message = "阈值已保存；预览已关闭，自动发送保持关闭。"
        } catch { message = error.localizedDescription }
        refresh()
    }

    func configureBeacon(uuid: String, major: String, minor: String) {
        guard permitNewOperation(), !busy else { return }
        guard let parsed = UUID(uuidString: uuid.trimmingCharacters(in: .whitespacesAndNewlines)),
              let parsedMajor = UInt16(major), let parsedMinor = UInt16(minor) else {
            message = "请填写真实 iBeacon UUID，以及 0 至 65535 的 major / minor。"
            return
        }
        coordinator.configureBeacon(uuid: parsed.uuidString, major: parsedMajor, minor: parsedMinor)
        message = "仅匹配此 UUID、major、minor 的真实广播。更改条件会关闭预览，持久事务记录保留。"
        refresh()
    }

    func disableBeacon() { coordinator.disableBeacon(); refresh() }
    func requestNotifications() { coordinator.requestNotifications(); message = "通知权限结果请在系统设置中查看。" }
    func clearMessage() { message = "" }
    func setDiagnosticsPageOpen(_ value: Bool) { diagnosticsPageOpen = value }
}
