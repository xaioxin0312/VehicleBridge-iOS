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

enum VehicleKeyCommand: UInt8, Identifiable, CaseIterable {
    case unlock = 0x05
    case lock = 0x07
    case trunkOpen = 0x06
    case rearDoorOpen = 0x1A
    case rearDoorClose = 0x18
    case windowsClose = 0x0C
    case acOn = 0x03
    case acOff = 0x08
    case engineStart = 0x02
    case engineStop = 0x09
    case flash = 0x16
    case find = 0x0A

    static let allowed: Set<UInt8> = Set(allCases.map(\.rawValue))
    var id: UInt8 { rawValue }
    var title: String {
        switch self {
        case .unlock: return "解锁"
        case .lock: return "上锁"
        case .trunkOpen: return "开尾门"
        case .rearDoorOpen: return "开电尾门"
        case .rearDoorClose: return "关电尾门"
        case .windowsClose: return "升窗"
        case .acOn: return "开空调"
        case .acOff: return "关空调"
        case .engineStart: return "启动"
        case .engineStop: return "熄火"
        case .flash: return "闪灯"
        case .find: return "寻车"
        }
    }
    var symbol: String {
        switch self {
        case .unlock: return "lock.open.fill"
        case .lock: return "lock.fill"
        case .trunkOpen: return "car.side.fill"
        case .rearDoorOpen: return "door.garage.open"
        case .rearDoorClose: return "door.garage.closed"
        case .windowsClose: return "rectangle.on.rectangle"
        case .acOn: return "snowflake"
        case .acOff: return "wind"
        case .engineStart: return "power"
        case .engineStop: return "power.circle"
        case .flash: return "light.max"
        case .find: return "location.viewfinder"
        }
    }
    /// High-impact actions always require the explicit confirmation dialog.
    var requiresConfirmation: Bool {
        switch self {
        case .trunkOpen, .rearDoorOpen, .rearDoorClose, .engineStart, .engineStop: return true
        default: return false
        }
    }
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
    @Published private(set) var temporaryDepartureSuppressed = false
    @Published private(set) var temporaryExitEndsAt: Date?
    @Published private(set) var temporaryExitRemainingSeconds = 0
    @Published private(set) var temporaryExitStatus = "临时下车未启用"
    @Published private(set) var stagedOfficialMaterial: BleCredentialSet?
    @Published private(set) var officialBinding: OfficialCloudPeripheralBinding?
    @Published private(set) var rssiWaveform = BleRSSIWaveform()
    /// Persists association metadata separately; it never authorizes a BLE write.
    var onOfficialBinding: ((OfficialCloudPeripheralBinding) -> Void)?
    private let journal = VehicleCommandJournal()
    private var liveReservation: VehicleCommandJournal.Reservation?
    private let coordinator = SKCoordinator()
    private let cloudAuthorizer = OfficialCloudAuthorizer(transport: OfficialURLSessionTransport(session: .shared))
    private let diagnostics: BLEDiagnosticsManager
    private var diagnosticSubscription: AnyCancellable?
    private var credentialFamily: String? { coordinator.link.credentialFamily }
    private var temporaryExitTimer: Timer?
    private var temporaryExitStartedAt: Date?
    private var preferredAutomaticLock = false
    private let temporaryExitStartKey = "vehiclebridge.key.temporaryExitStartedAt"
    private let temporaryExitEndKey = "vehiclebridge.key.temporaryExitEndsAt"
    private let temporaryExitLockKey = "vehiclebridge.key.temporaryExitLockPreference"
    private let bleMasterKey = "dm.bleTotalSwitch"
    private let officialBindingStorageKey = "vehiclebridge.officialBleBinding.v1"
    private var officialSessionSubscription: AnyCancellable?
    private var lastWaveformPeer: String?
    private var lastRSSIObservationGeneration: UInt = 0
    private var wasAuthenticatedForWaveform = false

    init(diagnostics: BLEDiagnosticsManager) {
        self.diagnostics = diagnostics
        coordinator.link.codec = VehicleVerifiedCodec()
        restoreTemporaryExitState()
        coordinator.link.reserveCommand = { [weak self] sessionText, command in
            guard let self, Thread.isMainThread,
                  !self.blockedByDiagnostics, UIApplication.shared.applicationState == .active,
                  let sessionID = UUID(uuidString: sessionText) else { return nil }
            do {
                let reservation: VehicleCommandJournal.Reservation
                if self.credentialFamily == "legacy" {
                    let operation = UUID()
                    let sequence = try self.journal.reserveLegacy(operationID: operation)
                    let now = ProcessInfo.processInfo.systemUptime
                    reservation = .init(operationID: operation, sessionID: sessionID, command: command,
                                        counter: sequence, startedUptime: now)
                } else {
                    reservation = try self.journal.reserve(sessionID: sessionID, command: command,
                                                           uptime: ProcessInfo.processInfo.systemUptime)
                }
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
            guard let self, Thread.isMainThread,
                  !self.blockedByDiagnostics, UIApplication.shared.applicationState == .active,
                  let reservation = self.liveReservation,
                  reservation.operationID == UUID(uuidString: operationText),
                  reservation.sessionID == UUID(uuidString: sessionText),
                  reservation.command == command, reservation.counter == counter else { return false }
            do {
                if self.credentialFamily == "legacy" {
                    try self.journal.recordLegacyProtocolACK(reservation.operationID)
                } else {
                    try self.journal.recordProtocolACK(reservation, receivedUptime: uptime)
                }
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
        coordinator.onAutomaticResult = { [weak self] command, confirmed in
            Task { @MainActor in
                BleFeedback.play(confirmed: confirmed)
                self?.verifyCloudLock(command: command, confirmed: confirmed)
            }
        }
        diagnosticSubscription = diagnostics.objectWillChange.sink { [weak self] _ in
            // @Published sends before mutation; publish the barrier after it commits.
            DispatchQueue.main.async { [weak self] in self?.objectWillChange.send() }
        }
        restoreAutomationPreferences()
        restoreOfficialBinding()
        officialSessionSubscription = NotificationCenter.default.publisher(for: .officialCloudSessionDidChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.reconcileStagedOfficialMaterial() }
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
    var bleMasterEnabled: Bool { UserDefaults.standard.bool(forKey: bleMasterKey) }
    var canScan: Bool { bleMasterEnabled && !hasOutstandingOperations && !blockedByDiagnostics }
    var canInspect: Bool { selectedDevice != nil && !hasOutstandingOperations && !blockedByDiagnostics }
    var canImport: Bool { selectedDevice != nil && !busy && !hasOutstandingOperations && !blockedByDiagnostics }
    var canAuthenticate: Bool {
        bleMasterEnabled && credentialFamily == "dk" && protocolSendEnabled && journal.ready && targetConfigurationComplete
            && bindingMatchesSelection && selectedDevice != nil && !hasOutstandingOperations && !blockedByDiagnostics
    }
    var canControl: Bool {
        guard bleMasterEnabled else { return false }
        if credentialFamily == "legacy" {
            return protocolSendEnabled && journal.legacyReady && authenticated && !busy && !blockedByDiagnostics
        }
        return protocolSendEnabled && journal.ready && authenticated && !busy && !blockedByDiagnostics
    }
    var canConfigureOriginalProfile: Bool {
        canImport && bindingMatchesSelection && selectedDevice?.matchesOriginalKeyProfile == true
    }
    var canBindOfficialDK: Bool {
        canImport && stagedOfficialMaterial?.family == .dk && stagedOfficialMaterial?.hasUsableMaterial == true
            && stagedOfficialMaterial.map(stagedMaterialMatchesCurrentSession) == true
    }
    var canBindOfficialLegacy: Bool {
        canImport && stagedOfficialMaterial?.family == .legacy
            && stagedOfficialMaterial?.hasUsableMaterial == true
            && legacyUID(from: stagedOfficialMaterial) != nil
            && stagedOfficialMaterial.map(stagedMaterialMatchesCurrentSession) == true
    }
    private func legacyUID(from material: BleCredentialSet?) -> String? {
        guard let material, material.family == .legacy else { return nil }
        let phone = material.ownerPhone ?? material.phoneCandidates.first ?? ""
        let digits = phone.filter { $0.isNumber }
        return digits.count == 11 && digits.first == "1" ? digits : nil
    }
    var canAuthenticateLegacy: Bool {
        bleMasterEnabled && protocolSendEnabled && credentialFamily == "legacy"
            && targetConfigurationComplete && bindingMatchesSelection && selectedDevice != nil
            && !hasOutstandingOperations && !blockedByDiagnostics
    }
    var journalStatus: String { credentialFamily == "legacy" ? journal.legacyStatus : journal.status }
    var needsPhysicalReview: Bool { credentialFamily == "legacy" ? journal.legacyNeedsReview : journal.needsPhysicalReview }
    var manualACKsConfirmed: Bool { coordinator.manualACKsConfirmed }
    var protocolSendEnabled: Bool { coordinator.link.protocolSendEnabled }
    var targetConfigurationComplete: Bool { coordinator.link.targetConfigurationComplete }
    var targetConfigurationStatus: String { coordinator.link.targetConfigurationStatus }
    var automationSendEnabled: Bool { coordinator.automationSendEnabled }
    var automaticUnlock: Bool { bleMasterEnabled && coordinator.autoUnlock }
    var automaticLock: Bool { bleMasterEnabled && (temporaryDepartureSuppressed ? preferredAutomaticLock : coordinator.autoLock) }
    var nearRSSI: Int { coordinator.nearRSSI }
    var farRSSI: Int { coordinator.farRSSI }
    var rssiSmoothingAlpha: Double { coordinator.rssiSmoothingAlpha }
    var automationStatus: String { coordinator.automationStatus }
    var beaconRequired: Bool { coordinator.beaconRequired }
    var beaconStatus: String { coordinator.beaconStatus }
    var motionPowerSavingEnabled: Bool { coordinator.motionPowerSavingEnabled }
    var motionPowerStatus: String { coordinator.motionPowerStatus }
    var signalRSSI: Int? {
        guard let number = coordinator.link.signalRSSI?.intValue, (-127 ... -1).contains(number) else { return nil }
        return number
    }
    var vehicleStatusText: String {
        guard let status = coordinator.link.vehicleStatusObservation, coordinator.link.vehicleStatusObservationAt > 0 else {
            return "尚未收到车辆 0x3D 状态帧"
        }
        let age = max(0, Int(ProcessInfo.processInfo.systemUptime - coordinator.link.vehicleStatusObservationAt))
        let locks: String
        if (status["locksLocked"] as? NSNumber)?.boolValue == true { locks = "已上锁" }
        else if (status["locksUnlocked"] as? NSNumber)?.boolValue == true { locks = "已解锁" }
        else { locks = "锁态未知/混合" }
        let closures = (status["closuresClosed"] as? NSNumber)?.boolValue == true ? "门盖已关" : "门盖未全关/未知"
        let gear = (status["powerGearRaw"] as? NSNumber)?.intValue ?? -1
        return "\(closures) · \(locks) · 档位原始值 \(gear)（不作驻车推断） · \(age) 秒前"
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

    private func restoreTemporaryExitState() {
        let defaults = UserDefaults.standard
        guard let started = defaults.object(forKey: temporaryExitStartKey) as? Double,
              let ends = defaults.object(forKey: temporaryExitEndKey) as? Double,
              started.isFinite, ends.isFinite, ends > started,
              started <= Date().timeIntervalSince1970,
              ends - started >= 60, ends - started <= 720 * 60 else {
            defaults.removeObject(forKey: temporaryExitStartKey)
            defaults.removeObject(forKey: temporaryExitEndKey)
            defaults.removeObject(forKey: temporaryExitLockKey)
            return
        }
        preferredAutomaticLock = defaults.bool(forKey: temporaryExitLockKey)
        temporaryDepartureSuppressed = true
        temporarilyPaused = true
        temporaryExitStartedAt = Date(timeIntervalSince1970: started)
        temporaryExitEndsAt = Date(timeIntervalSince1970: ends)
        refreshTemporaryExitState()
    }

    private func refreshTemporaryExitState() {
        guard let endsAt = temporaryExitEndsAt else { return }
        guard endsAt.timeIntervalSinceNow > 0 else {
            finishTemporaryExit(expired: true)
            return
        }
        let wasSuppressed = temporaryDepartureSuppressed
        temporaryDepartureSuppressed = true
        temporarilyPaused = true // Legacy UI alias: this now means departure-only suppression.
        temporaryExitRemainingSeconds = max(1, Int(ceil(endsAt.timeIntervalSinceNow)))
        temporaryExitStatus = "临时离车抑制中，剩余 \(countdownText(temporaryExitRemainingSeconds))"
        if !wasSuppressed {
            preferredAutomaticLock = bleMasterEnabled
                ? coordinator.autoLock
                : DmAndroidSettingsStore.shared.bleAutomation.lockOnLeave
            UserDefaults.standard.set(preferredAutomaticLock, forKey: temporaryExitLockKey)
            if bleMasterEnabled {
                try? coordinator.setAutomation(unlock: coordinator.autoUnlock, lock: false)
            }
        }
        if temporaryExitTimer == nil {
            temporaryExitTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
                guard self != nil else { timer.invalidate(); return }
                Task { @MainActor [weak self] in self?.refreshTemporaryExitState() }
            }
        }
    }

    private func finishTemporaryExit(expired: Bool) {
        let wasSuppressed = temporaryDepartureSuppressed
        temporaryExitTimer?.invalidate()
        temporaryExitTimer = nil
        temporaryExitStartedAt = nil
        temporaryExitEndsAt = nil
        temporaryExitRemainingSeconds = 0
        temporaryDepartureSuppressed = false
        temporarilyPaused = false
        UserDefaults.standard.removeObject(forKey: temporaryExitStartKey)
        UserDefaults.standard.removeObject(forKey: temporaryExitEndKey)
        UserDefaults.standard.removeObject(forKey: temporaryExitLockKey)
        temporaryExitStatus = expired ? "临时下车时长已结束" : "临时下车已提前结束"
        if wasSuppressed {
            if bleMasterEnabled {
                try? coordinator.setAutomation(unlock: coordinator.autoUnlock, lock: preferredAutomaticLock)
            }
            preferredAutomaticLock = bleMasterEnabled
                ? coordinator.autoLock
                : DmAndroidSettingsStore.shared.bleAutomation.lockOnLeave
        }
    }

    private func countdownText(_ seconds: Int) -> String {
        let hours = seconds / 3600
        let minutes = (seconds % 3600) / 60
        let remainder = seconds % 60
        return hours > 0
            ? String(format: "%02d:%02d:%02d", hours, minutes, remainder)
            : String(format: "%02d:%02d", minutes, remainder)
    }

    private func refresh() {
        objectWillChange.send()
        devices = coordinator.link.devices.compactMap { VehicleKeyDevice($0 as NSDictionary) }
        journal.select(peerIdentifier: selectedIdentifier)
        if !temporaryDepartureSuppressed { preferredAutomaticLock = coordinator.autoLock }
        updateRSSIWaveform()
    }

    private func updateRSSIWaveform() {
        let peer = selectedIdentifier
        if peer != lastWaveformPeer {
            lastWaveformPeer = peer
            rssiWaveform.clear()
            lastRSSIObservationGeneration = coordinator.rssiObservationGeneration
        } else {
            let generation = coordinator.rssiObservationGeneration
            if generation != lastRSSIObservationGeneration {
                lastRSSIObservationGeneration = generation
                rssiWaveform.append(time: coordinator.lastObservedRSSIAt,
                                    rssi: Int(coordinator.lastObservedRSSI))
            }
        }
        let authenticated = coordinator.link.authenticated
        if wasAuthenticatedForWaveform && !authenticated {
            rssiWaveform.clear()
            lastRSSIObservationGeneration = coordinator.rssiObservationGeneration
        }
        wasAuthenticatedForWaveform = authenticated
    }

    private func permitNewOperation() -> Bool {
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
        guard bleMasterEnabled else { message = "请先打开蓝牙钥匙总开关"; return }
        guard permitNewOperation(), canScan else { return }
        coordinator.link.startScan()
        refresh()
    }

    func stopScan() { coordinator.link.stopScan(); refresh() }
    func stopScanForLeavingPage() { if scanning { stopScan() } }
    func foregroundBecameActive() {
        refreshTemporaryExitState()
        if coordinator.link.scanRequested && !blockedByDiagnostics { coordinator.link.startScan() }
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
        guard let material, material.authorizationID == authorizationID,
              stagedMaterialMatchesCurrentSession(material) else {
            stagedOfficialMaterial = nil
            return
        }
        stagedOfficialMaterial = material
    }

    private func stagedMaterialMatchesCurrentSession(_ material: BleCredentialSet) -> Bool {
        guard let snapshot = try? OfficialCloudSessionStore.production.snapshot(),
              let session = snapshot.session, session.id == material.authorizationID,
              let association = session.vehicleAssociation else { return false }
        return association == material.association
    }

    private func reconcileStagedOfficialMaterial() {
        guard let material = stagedOfficialMaterial,
              !stagedMaterialMatchesCurrentSession(material) else { return }
        stagedOfficialMaterial = nil
        message = "云会话或车辆已切换，旧蓝牙材料已清除；请重新获取当前车辆材料。"
        refresh()
    }

    private func restoreAutomationPreferences() {
        let config = DmAndroidSettingsStore.shared.bleAutomation
        preferredAutomaticLock = config.lockOnLeave
        guard bleMasterEnabled else {
            try? coordinator.setAutomation(unlock: false, lock: false)
            return
        }
        do {
            try coordinator.setAutomation(unlock: config.unlockOnApproach,
                                          lock: temporaryDepartureSuppressed ? false : config.lockOnLeave)
        } catch {
            message = error.localizedDescription
        }
    }

    private func restoreOfficialBinding() {
        guard let data = UserDefaults.standard.data(forKey: officialBindingStorageKey),
              data.count <= 16_384,
              let binding = try? JSONDecoder().decode(OfficialCloudPeripheralBinding.self, from: data) else {
            UserDefaults.standard.removeObject(forKey: officialBindingStorageKey)
            officialBinding = nil
            return
        }
        officialBinding = binding
    }

    private func persistOfficialBinding(_ binding: OfficialCloudPeripheralBinding?) {
        guard let binding, let data = try? JSONEncoder().encode(binding), data.count <= 16_384 else {
            UserDefaults.standard.removeObject(forKey: officialBindingStorageKey)
            return
        }
        UserDefaults.standard.set(data, forKey: officialBindingStorageKey)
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
            persistOfficialBinding(prepared.binding)
            onOfficialBinding?(prepared.binding)
            message = "官方 DK 已绑定所选本机设备；历史 counter 与未知结果记录保留。请配置已匹配的 GATT，再显式认证。"
        } catch {
            message = (error as? LocalizedError)?.errorDescription ?? "官方材料绑定失败；请核对材料与所选设备。"
        }
        refresh()
    }

    func bindStagedOfficialLegacy() {
        guard permitNewOperation(), canBindOfficialLegacy,
              let material = stagedOfficialMaterial, let identifier = selectedIdentifier else { return }
        guard let uidText = legacyUID(from: material) else {
            message = "云材料未返回可用的 11 位手机号/UID；Legacy 认证保持不变。"
            refresh(); return
        }
        guard let password = material.legacyBluetoothPassword,
              let pwd14 = try? LegacyKeyCore.password14(hex: password) else {
            message = "Legacy 蓝牙密码不是有效的 28/32 位十六进制；认证保持不变。"
            refresh(); return
        }
        var uid = Data(uidText.utf8)
        var checked = pwd14
        defer {
            uid.resetBytes(in: 0..<uid.count)
            checked.resetBytes(in: 0..<checked.count)
        }
        do {
            try coordinator.link.importLegacyCredential(uid: uid, password14: checked)
            coordinator.invalidateVerification()
            liveReservation = nil
            lastResult = nil
            officialBinding = OfficialCloudPeripheralBinding(
                material: material, peripheralIdentifier: UUID(uuidString: identifier)!,
                boundAtMilliseconds: Int64(Date().timeIntervalSince1970 * 1000))
            if let binding = officialBinding {
                persistOfficialBinding(binding)
                onOfficialBinding?(binding)
            }
            message = "Legacy 凭据已绑定所选本机设备；请在钥匙页生成或导入匹配的 Legacy 目标配置，再显式认证。"
        } catch {
            message = (error as? LocalizedError)?.errorDescription ?? "Legacy 材料绑定失败；认证保持不变。"
        }
        refresh()
    }

    func configureLegacyTarget() {
        guard permitNewOperation(), canImport, let identifier = selectedIdentifier else { return }
        do {
            let data = try OriginalBydKeyProfile.legacyTargetJSON(peripheralIdentifier: identifier)
            try coordinator.link.importTarget(json: data)
            coordinator.invalidateVerification()
            lastResult = nil
            message = "已为所选设备生成 Legacy/KA 目标配置；仍是未验证声明，需真机联调确认服务与参数。"
        } catch {
            message = (error as? LocalizedError)?.errorDescription ?? "Legacy 目标配置生成失败；发送保持未就绪。"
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
        persistOfficialBinding(nil)
        lastResult = nil
        message = "已请求移除本应用的绑定钥匙；请查看连接状态中的结果。"
        refresh()
    }

    func connect() {
        guard bleMasterEnabled else { message = "请先打开蓝牙钥匙总开关"; return }
        guard permitNewOperation(), canAuthenticate || canAuthenticateLegacy else { return }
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
        // The BLE core retains only an already-authenticated idle link for
        // background notifications. Revoke preview proof in all cases; the
        // user preference controls whether that idle link is retained.
        coordinator.invalidateVerification()
        rssiWaveform.clear()
        lastRSSIObservationGeneration = coordinator.rssiObservationGeneration
        if !DmAndroidSettingsStore.shared.keepAliveEnabled {
            coordinator.link.disconnect()
        }
        refresh()
    }

    func perform(_ command: VehicleKeyCommand) {
        guard bleMasterEnabled else { message = "请先打开蓝牙钥匙总开关"; return }
        guard permitNewOperation(), canControl else { return }
        message = "等待车辆协议确认；写入完成本身不代表执行成功。"
        let commandPeer = selectedIdentifier
        coordinator.manualControl(command.rawValue) { [weak self] confirmed, text in
            Task { @MainActor in
                guard let self, self.selectedIdentifier == commandPeer else { return }
                self.lastResult = VehicleKeyResult(command: command.title, confirmed: confirmed, message: text, receivedAt: Date())
                self.message = confirmed ? "已收到匹配的协议正回包，请现场核实车辆实际动作。" : "本次指令结果未确认；不会自动重发，请现场核实。"
                BleFeedback.play(confirmed: confirmed)
                self.verifyCloudLock(command: command.rawValue, confirmed: confirmed)
                self.refresh()
            }
        }
        refresh()
    }

    private func verifyCloudLock(command: UInt8, confirmed: Bool) {
        guard confirmed, command == VehicleKeyCommand.lock.rawValue else { return }
        guard let snapshot = try? OfficialCloudSessionStore.production.snapshot(),
              let session = snapshot.session else {
            message = "锁车已收到协议回包；当前无云端会话，未做云端复核，请现场确认。"
            return
        }
        let authorizationID = session.id
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let telemetry = try await self.cloudAuthorizer.fetchVehicleStatus(
                    authorizationID: authorizationID, maximumPolls: 3)
                guard let current = try? OfficialCloudSessionStore.production.snapshot(),
                      current.session?.id == authorizationID else { return }
                switch telemetry.locked {
                case .some(true):
                    self.message = "锁车已收到协议回包；云端复核显示已锁。云端结果仍不等同于现场车辆状态。"
                case .some(false):
                    self.message = "锁车已收到协议回包，但云端复核仍显示未锁；请现场确认车辆状态。"
                case .none:
                    self.message = "锁车已收到协议回包；云端复核未返回锁态，请现场确认。"
                }
            } catch {
                guard let current = try? OfficialCloudSessionStore.production.snapshot(),
                      current.session?.id == authorizationID else { return }
                self.message = "锁车已收到协议回包；云端复核失败，请现场确认。"
            }
            self.refresh()
        }
    }

    func setAutomation(unlock: Bool, lock: Bool) {
        let increasesUnlock = unlock && !automaticUnlock
        let increasesEffectiveLock = lock && !automaticLock && !temporaryDepartureSuppressed
        if increasesUnlock || increasesEffectiveLock {
            guard bleMasterEnabled else { message = "请先打开蓝牙钥匙总开关"; return }
            if !permitNewOperation() { return }
        }
        preferredAutomaticLock = lock
        if temporaryDepartureSuppressed {
            UserDefaults.standard.set(lock, forKey: temporaryExitLockKey)
        }
        do {
            try coordinator.setAutomation(unlock: unlock, lock: temporaryDepartureSuppressed ? false : lock)
            var config = DmAndroidSettingsStore.shared.bleAutomation
            config.unlockOnApproach = unlock
            config.lockOnLeave = lock
            DmAndroidSettingsStore.shared.bleAutomation = config
            message = ""
        } catch { message = error.localizedDescription }
        refresh()
    }

    func setMotionPowerSavingEnabled(_ enabled: Bool) {
        coordinator.setMotionPowerSavingEnabled(enabled)
        refresh()
    }

    func setBleMasterEnabled(_ enabled: Bool) {
        if bleMasterEnabled == enabled { return }
        UserDefaults.standard.set(enabled, forKey: bleMasterKey)
        if enabled {
            restoreAutomationPreferences()
            message = "蓝牙钥匙总开关已开启；自动解锁/上锁与蓝牙直控可用"
        } else {
            coordinator.link.stopScan()
            coordinator.invalidateVerification()
            coordinator.link.disconnect()
            rssiWaveform.clear()
            lastRSSIObservationGeneration = coordinator.rssiObservationGeneration
            message = "蓝牙钥匙总开关已关闭；自动解锁/上锁与蓝牙直控已停用"
        }
        refresh()
    }

    func pauseForTemporaryExit(durationMinutes: Int = 30) {
        let duration = min(720, max(1, durationMinutes))
        let started = Date()
        let ends = started.addingTimeInterval(TimeInterval(duration * 60))
        temporaryExitStartedAt = started
        temporaryExitEndsAt = ends
        let defaults = UserDefaults.standard
        defaults.set(started.timeIntervalSince1970, forKey: temporaryExitStartKey)
        defaults.set(ends.timeIntervalSince1970, forKey: temporaryExitEndKey)
        refreshTemporaryExitState()
        message = "已启用临时离车抑制，时长 \(duration) 分钟；扫描、连接、手动操作与走近解锁预览保持可用。"
        refresh()
    }

    func resumeAfterTemporaryExit() {
        finishTemporaryExit(expired: false)
        message = "已提前结束临时离车抑制；不自动重连。"
        refresh()
    }

    func recordLocalPhysicalReview() {
        guard permitNewOperation(), !hasOutstandingOperations else { return }
        do {
            if credentialFamily == "legacy" {
                try journal.recordLegacyPhysicalReview()
            } else {
                try journal.recordLocalPhysicalReview()
            }
            message = "已记录您完成现场核对；它不是车辆传感状态，不重发、不重置 counter。"
        } catch { message = error.localizedDescription }
        refresh()
    }

    private func clearAutomaticLockPreference() {
        preferredAutomaticLock = false
        if temporaryDepartureSuppressed {
            UserDefaults.standard.set(false, forKey: temporaryExitLockKey)
        }
    }

    func stopAutomation() {
        clearAutomaticLockPreference()
        coordinator.invalidateVerification()
        message = "阈值预览已关闭；持久事务记录保留，实际锁态仍未知。"
        refresh()
    }

    func setThresholds(near: Int, far: Int) {
        guard permitNewOperation() else { return }
        do {
            try coordinator.setThresholds(near: near, far: far)
            clearAutomaticLockPreference()
            message = "阈值已保存；预览已关闭，自动发送保持关闭。"
        } catch { message = error.localizedDescription }
        refresh()
    }

    func setRSSISmoothingAlpha(_ alpha: Double) {
        guard !blockedByDiagnostics else { message = "诊断操作进行中，暂不能修改 RSSI 平滑系数。"; return }
        do {
            try coordinator.setRSSISmoothingAlpha(alpha)
            message = "RSSI 平滑系数已保存。"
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
        clearAutomaticLockPreference()
        message = "仅匹配此 UUID、major、minor 的真实广播。更改条件会关闭预览，持久事务记录保留。"
        refresh()
    }

    func disableBeacon() {
        coordinator.disableBeacon()
        clearAutomaticLockPreference()
        refresh()
    }
    func requestNotifications() { coordinator.requestNotifications(); message = "通知权限结果请在系统设置中查看。" }
    func clearMessage() { message = "" }
    func setDiagnosticsPageOpen(_ value: Bool) { diagnosticsPageOpen = value }
}
