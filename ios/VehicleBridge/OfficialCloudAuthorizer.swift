import Foundation
#if canImport(Security)
import Security
#endif
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension Notification.Name {
    static let officialCloudSessionDidChange = Notification.Name("VehicleBridge.officialCloudSessionDidChange")
}

private enum OfficialCloudSessionVault {
    #if canImport(Security)
    private static let service = "com.vehiclebridge.official-cloud.session.v1"
    private static let account = "active"

    private static func query() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: false,
         kSecUseDataProtectionKeychain as String: true]
    }

    static func load() throws -> OfficialAuthorizationSession? {
        var request = query()
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw OfficialCloudError.persistence(Int32(status))
        }
        guard data.count <= 262_144,
              let session = try? JSONDecoder().decode(OfficialAuthorizationSession.self, from: data),
              session.isTokenReady, (try? session.validate()) != nil else {
            throw OfficialCloudError.persistenceCorrupt
        }
        return session
    }

    static func save(_ session: OfficialAuthorizationSession) throws {
        try session.validate()
        guard session.isTokenReady else { throw OfficialCloudError.persistenceCorrupt }
        let data = try JSONEncoder().encode(session)
        guard data.count <= 262_144 else { throw OfficialCloudError.persistenceCorrupt }
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var request = query()
        let status = SecItemUpdate(request as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            request.merge(attributes) { _, next in next }
            let addStatus = SecItemAdd(request as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw OfficialCloudError.persistence(Int32(addStatus)) }
        } else if status != errSecSuccess {
            throw OfficialCloudError.persistence(Int32(status))
        }
    }

    static func clear() throws {
        let status = SecItemDelete(query() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw OfficialCloudError.persistence(Int32(status))
        }
    }
    #else
    // Linux contract tests inject a session loader. No pretend Keychain persistence.
    static func load() throws -> OfficialAuthorizationSession? { throw OfficialCloudError.persistence(-4) }
    static func save(_ session: OfficialAuthorizationSession) throws { throw OfficialCloudError.persistence(-4) }
    static func clear() throws {}
    #endif
}

/// Synchronous, process-local storage coordination. All default authorizers share `production`.
/// This lock does not coordinate other processes/extensions writing the same Keychain item.
/// Backend callbacks run under the lock and must not reenter the store; notifications run outside it.
public final class OfficialCloudSessionStore: @unchecked Sendable {
    public struct Snapshot: Sendable, Equatable {
        fileprivate let owner: UUID
        fileprivate let revision: UInt64
        public let session: OfficialAuthorizationSession?
    }

    static let production = OfficialCloudSessionStore(
        load: { try OfficialCloudSessionVault.load() },
        save: { try OfficialCloudSessionVault.save($0) },
        clear: { try OfficialCloudSessionVault.clear() },
        didChange: { NotificationCenter.default.post(name: .officialCloudSessionDidChange, object: nil) })

    private let lock = NSLock()
    private let owner = UUID()
    private var revision: UInt64 = 0
    private let load: @Sendable () throws -> OfficialAuthorizationSession?
    private let save: @Sendable (OfficialAuthorizationSession) throws -> Void
    private let remove: @Sendable () throws -> Void
    private let didChange: @Sendable () -> Void

    public init(load: @escaping @Sendable () throws -> OfficialAuthorizationSession?,
                save: @escaping @Sendable (OfficialAuthorizationSession) throws -> Void,
                clear: @escaping @Sendable () throws -> Void,
                didChange: @escaping @Sendable () -> Void = {}) {
        self.load = load; self.save = save; self.remove = clear; self.didChange = didChange
    }

    public func snapshot() throws -> Snapshot {
        lock.lock(); defer { lock.unlock() }
        return Snapshot(owner: owner, revision: revision, session: try load())
    }

    public func isCurrent(_ expected: Snapshot) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard expected.owner == owner, expected.revision == revision else { return false }
        return expected.session == (try load())
    }

    /// Comparison, backend write and revision change are one synchronous critical section.
    /// A rejected comparison never invokes the backend saver or change notification.
    public func compareAndSave(_ session: OfficialAuthorizationSession, expected: Snapshot) throws -> Snapshot? {
        let result: Snapshot? = try lockedCompareAndSave(session, expected: expected)
        if result != nil { didChange() }
        return result
    }

    private func lockedCompareAndSave(_ session: OfficialAuthorizationSession, expected: Snapshot) throws -> Snapshot? {
        lock.lock(); defer { lock.unlock() }
        guard expected.owner == owner, expected.revision == revision,
              expected.session == (try load()) else { return nil }
        try save(session)
        revision &+= 1
        return Snapshot(owner: owner, revision: revision, session: session)
    }

    public func clear() throws {
        // Advance even when the item is already nil (or deletion fails): pending work
        // must not resurrect a session after a user's clear attempt.
        lock.lock()
        revision &+= 1
        do { try remove() }
        catch { lock.unlock(); throw error }
        lock.unlock()
        didChange()
    }
}

/// Non-secret presentation state. Association is an identity binding, never a credential.
public struct OfficialCloudSessionSummary: Sendable, Equatable {
    public let authorizationID: UUID
    public let association: OfficialCloudVehicleAssociation?
    public let hasToken: Bool
    public let hasCloudPassword: Bool
    public let canReadVehicleData: Bool
    public let canControl: Bool
    public let maskedVIN: String
    public let model: String
    public let alias: String
    public let plate: String
    public let energyType: String
    public let vehicleBrand: String
}

// MARK: - 官方云扫码授权客户端
// 端点与请求结构严格照 phone-cloud-disassembly.txt 还原：
//   POST https://dilinkwatchapp-cn.byd.auto/ + path
//   body  = {"request": <WatchChan.b(body, "F", deviceMap, ?)>}
//   响应   = {code:"0", message:"", respondData: ...}
//
// 端点（WatchApiClient）：
//   watch/watchApp/login/watchLogin/createQrCode
//   watch/watchApp/login/watchLogin/getQRCodeStatus
//   watch/watchApp/login/watchLogin/getToken
//   watch/watchApp/login/watchLogin/getVehicleInfo
//   watch/discern/bluetooth/getWatchBlueInfo
//   watch/watchApp/login/watchLogin/getServerCurrentTime

public actor OfficialCloudAuthorizer {
    public static let baseURL = "https://dilinkwatchapp-cn.byd.auto/"

    // 真实路径（不再使用错误的 watchApp/xxx 简写）
    private enum Path {
        static let createQrCode   = "watch/watchApp/login/watchLogin/createQrCode"
        static let qrStatus       = "watch/watchApp/login/watchLogin/getQRCodeStatus"
        static let token          = "watch/watchApp/login/watchLogin/getToken"
        static let vehicleInfo    = "watch/watchApp/login/watchLogin/getVehicleInfo"
        static let watchBlueInfo  = "watch/discern/bluetooth/getWatchBlueInfo"
        static let serverTime     = "watch/watchApp/login/watchLogin/getServerCurrentTime"
    }

    private let transport: OfficialCloudHTTPTransport
    private let clock: OfficialCloudClock
    private let codec: OfficialCloudOuterCodec
    private var running = false
    private let sessionLoader: @Sendable () throws -> OfficialAuthorizationSession?
    private let sessionStore: OfficialCloudSessionStore
    private let sessionClearer: @Sendable () -> Void
    private var operationGeneration: UInt64 = 0
    // Only locally issued receipts can be queried; caller edits cannot retarget a receipt.
    private var issuedControls: [UUID: OfficialCloudCommandResult] = [:]
    /// 服务器时间校正偏移（毫秒）。原版 timeBase：serverTime - localNow，仅当 |偏移| > timeSpan 时生效。
    private var timeBase: Int64 = 0
    private var calibrated = false
    /// 最近一次响应的可读预览，用于诊断（不含密钥）
    private var lastResponsePreview = ""
    private var lastEnvelopePreview = ""
    /// 已取得的最新快照秒数；用于判定服务端返回的快照是否陈旧（安卓 brief 的 minTimeMs 语义）。
    private var newestSnapshotSeconds: Int64?

    /// 与原版一致：reqTimestamp = 本地时间 + timeBase
    private func nowTimestamp() -> String { String(clock.nowMilliseconds() + timeBase) }

    public init(transport: OfficialCloudHTTPTransport,
                clock: OfficialCloudClock = OfficialSystemClock(),
                codec: OfficialCloudOuterCodec? = nil,
                sessionLoader: (@Sendable () throws -> OfficialAuthorizationSession?)? = nil,
                sessionSaver: (@Sendable (OfficialAuthorizationSession) throws -> Void)? = nil,
                sessionStore: OfficialCloudSessionStore? = nil) {
        self.transport = transport
        self.clock = clock
        self.codec = codec ?? WatchCloudOuterAdapter()
        let store: OfficialCloudSessionStore
        if let sessionStore {
            store = sessionStore
        } else if sessionLoader != nil || sessionSaver != nil {
            // Legacy injection remains source-compatible. Share an explicit store when
            // several authorizers need atomic coordination of an injected backend.
            store = OfficialCloudSessionStore(
                load: sessionLoader ?? { try OfficialCloudSessionVault.load() },
                save: sessionSaver ?? { try OfficialCloudSessionVault.save($0) },
                clear: {})
        } else {
            store = .production
        }
        self.sessionStore = store
        self.sessionLoader = { try store.snapshot().session }
        if sessionStore == nil && (sessionLoader != nil || sessionSaver != nil) {
            // Preserve legacy clear semantics (clear production, leave injected value
            // alone), while invalidating this wrapper's pending snapshots as well.
            self.sessionClearer = {
                try? store.clear()
                try? OfficialCloudSessionStore.production.clear()
            }
        } else {
            self.sessionClearer = { try? store.clear() }
        }
    }

    public var isRunning: Bool { running }

    public func hasStoredSession() -> Bool {
        (try? sessionLoader()) != nil
    }

    /// Android WatchQrService.clearSession(): cloud 9001 means another watch logging
    /// in superseded this credential. Clear the local session so old telemetry can't
    /// look like current vehicle data. Staged BLE material/device binding remain intact.
    public func invalidateSessionAfterCloudConflict(_ issue: OfficialCloudIssue, authorizationID: UUID) {
        guard issue.isCloudSessionSuperseded else { return }
        guard let current = try? sessionLoader(), current.id == authorizationID else { return }
        clearStoredSession()
    }



    /// 清除本机保存的云登录态；不触碰已暂存的蓝牙材料或设备绑定。
    public func clearStoredSession() {
        operationGeneration &+= 1
        issuedControls.removeAll()
        sessionClearer()
    }

    /// 使用 Keychain 中的登录态拉取最新车辆信息与蓝牙材料，不创建二维码。
    public func refreshSilently(
        onEvent: @escaping @Sendable (OfficialQRAuthEvent) -> Void
    ) async {
        guard !running else {
            onEvent(.issue(OfficialCloudIssue(stage: "silentRefresh", category: "authorizationBusy")))
            return
        }
        running = true
        let generation = operationGeneration
        defer { running = false }

        var session: OfficialAuthorizationSession
        let storedSnapshot: OfficialCloudSessionStore.Snapshot
        do {
            storedSnapshot = try sessionStore.snapshot()
            guard let stored = storedSnapshot.session else {
                onEvent(.issue(OfficialCloudIssue(stage: "silentRefresh", category: "noStoredSession")))
                return
            }
            session = stored
        } catch {
            onEvent(.issue(.sanitized(error, stage: "loadSession")))
            return
        }

        guard authorizationIsCurrent(generation, onEvent: onEvent) else { return }
        timeBase = session.timeBaseMilliseconds
        calibrated = false
        do { try await calibrateServerTime(session: &session) }
        catch {
            if let issue = error as? OfficialCloudIssue, issue.isCloudSessionSuperseded {
                invalidateSessionAfterCloudConflict(issue, authorizationID: session.id)
                onEvent(.issue(OfficialCloudIssue(stage: "silentRefresh", category: "cloudSessionSuperseded")))
                return
            }
            if let cloudError = error as? OfficialCloudError,
               case .business(let code, _) = cloudError, code == "9001",
               (try? sessionLoader()) != nil {
                clearStoredSession()
                onEvent(.issue(OfficialCloudIssue(stage: "silentRefresh", category: "cloudSessionSuperseded")))
                return
            }
            calibrated = true
        } // 校时失败时继续使用会话中最后保存的偏移
        guard authorizationIsCurrent(generation, onEvent: onEvent) else { return }
        guard (try? sessionStore.isCurrent(storedSnapshot)) == true else { onEvent(.cancelled); return }
        onEvent(.tokenReady(session))
        await refreshMaterials(session: &session, round: nil, generation: generation, expectedSnapshot: storedSnapshot, onEvent: onEvent)
    }

    /// 执行一次完整扫码授权：每轮约 110 秒，轮询 2500ms，最多 6 轮。
    public func authorize(device: OfficialCloudDevice,
                          onEvent: @escaping @Sendable (OfficialQRAuthEvent) -> Void) async {
        guard !running else {
            onEvent(.issue(OfficialCloudIssue(stage: "authorize", category: "authorizationBusy")))
            return
        }
        running = true
        let generation = operationGeneration
        defer { running = false }

        var session: OfficialAuthorizationSession
        let initialSnapshot: OfficialCloudSessionStore.Snapshot
        do {
            initialSnapshot = try sessionStore.snapshot()
            session = try OfficialAuthorizationSession.new(device: device)
        } catch {
            onEvent(.issue(.sanitized(error, stage: "session")))
            return
        }

        guard authorizationIsCurrent(generation, onEvent: onEvent) else { return }
        timeBase = 0
        calibrated = false
        for round in 1...6 {
            guard authorizationIsCurrent(generation, onEvent: onEvent) else { return }
            onEvent(.roundStarted(round))

            // 校时失败不阻断主流程：timeBase 保持 0 继续，二维码仍可生成与轮询。
            if !calibrated {
                if let _ = try? await calibrateServerTime(session: &session) {
                    // 已校时并同步保存到会话
                } else {
                    calibrated = true // 只尝试一次，避免每轮重复失败
                }
            }

            guard authorizationIsCurrent(generation, onEvent: onEvent) else { return }
            let qr: OfficialQRCode
            do {
                qr = try await createQrCode(session: session, round: round)
            } catch {
                guard authorizationIsCurrent(generation, onEvent: onEvent) else { return }
                onEvent(.issue(.sanitized(error, stage: "createQrCode", round: round)))
                continue
            }
            guard authorizationIsCurrent(generation, onEvent: onEvent) else { return }
            onEvent(.qrReady(qr))

            var authorized = false
            var polls = 0
            while polls < 44 {
                guard authorizationIsCurrent(generation, onEvent: onEvent) else { return }
                polls += 1
                do { try await clock.sleep(milliseconds: 2500) } catch { onEvent(.cancelled); return }
                guard authorizationIsCurrent(generation, onEvent: onEvent) else { return }
                do {
                    let status = try await queryQRStatus(session: session, uuid: qr.uuid)
                    guard authorizationIsCurrent(generation, onEvent: onEvent) else { return }
                    onEvent(.status(round: round, rawCodeStatus: status.codeStatus,
                                    rawAppChannel: status.appChannel, rawKeys: status.rawKeys))
                    if status.appChannelReady {
                        session.appChannel = status.appChannel
                        authorized = true
                        break
                    }
                } catch {
                    guard authorizationIsCurrent(generation, onEvent: onEvent) else { return }
                    onEvent(.issue(.sanitized(error, stage: "getQRCodeStatus", round: round)))
                }
            }
            guard authorized else { continue }

            var persistedSnapshot = initialSnapshot
            do {
                try await exchangeToken(session: &session, uuid: qr.uuid)
                guard authorizationIsCurrent(generation, onEvent: onEvent) else { return }
                do {
                    guard let saved = try sessionStore.compareAndSave(session, expected: initialSnapshot) else {
                        onEvent(.cancelled); return
                    }
                    persistedSnapshot = saved
                } catch {
                    onEvent(.issue(.sanitized(error, stage: "persistSession", round: round)))
                    return
                }
                onEvent(.tokenReady(session))
            } catch {
                guard authorizationIsCurrent(generation, onEvent: onEvent) else { return }
                onEvent(.issue(.sanitized(error, stage: "getToken", round: round)))
                continue
            }

            await refreshMaterials(session: &session, round: round, generation: generation, expectedSnapshot: persistedSnapshot, onEvent: onEvent)
            return
        }
        guard authorizationIsCurrent(generation, onEvent: onEvent) else { return }
        onEvent(.issue(OfficialCloudIssue(stage: "authorize", category: "authorizationExpired")))
    }

    private func authorizationIsCurrent(_ generation: UInt64,
                                        onEvent: @Sendable (OfficialQRAuthEvent) -> Void) -> Bool {
        guard !Task.isCancelled, generation == operationGeneration else {
            onEvent(.cancelled)
            return false
        }
        return true
    }

    private func refreshMaterials(
        session: inout OfficialAuthorizationSession,
        round: Int?,
        generation: UInt64,
        expectedSnapshot: OfficialCloudSessionStore.Snapshot,
        onEvent: @escaping @Sendable (OfficialQRAuthEvent) -> Void
    ) async {
        guard authorizationIsCurrent(generation, onEvent: onEvent) else { return }
        var vehicleInfo: OfficialCloudObject?
        do {
            vehicleInfo = try await fetchVehicleInfo(session: &session)
        } catch {
            guard authorizationIsCurrent(generation, onEvent: onEvent) else { return }
            if let issue = error as? OfficialCloudIssue, issue.isCloudSessionSuperseded {
                invalidateSessionAfterCloudConflict(issue, authorizationID: session.id)
                onEvent(.issue(OfficialCloudIssue(stage: "refreshMaterials", category: "cloudSessionSuperseded")))
                return
            }
            if let cloudError = error as? OfficialCloudError,
               case .business(let code, _) = cloudError, code == "9001",
               (try? sessionLoader()) != nil {
                clearStoredSession()
                onEvent(.issue(OfficialCloudIssue(stage: "refreshMaterials", category: "cloudSessionSuperseded")))
                return
            }
            onEvent(.issue(.sanitized(error, stage: "getVehicleInfo", round: round)))
        }

        guard authorizationIsCurrent(generation, onEvent: onEvent) else { return }
        let persistedSnapshot: OfficialCloudSessionStore.Snapshot
        do {
            guard let saved = try sessionStore.compareAndSave(session, expected: expectedSnapshot) else {
                onEvent(.cancelled); return
            }
            persistedSnapshot = saved
        } catch {
            onEvent(.issue(.sanitized(error, stage: "persistSession", round: round)))
            return
        }

        do {
            let material = try await fetchBleCredentials(session: session, vehicleInfo: vehicleInfo)
            guard authorizationIsCurrent(generation, onEvent: onEvent) else { return }
            guard (try? sessionStore.isCurrent(persistedSnapshot)) == true else { onEvent(.cancelled); return }
            onEvent(.materialReady(material))
        } catch {
            guard authorizationIsCurrent(generation, onEvent: onEvent) else { return }
            if let issue = error as? OfficialCloudIssue, issue.isCloudSessionSuperseded {
                if let current = try? sessionLoader() { invalidateSessionAfterCloudConflict(issue, authorizationID: current.id) }
                onEvent(.issue(OfficialCloudIssue(stage: "refreshMaterials", category: "cloudSessionSuperseded")))
                return
            }
            guard (try? sessionStore.isCurrent(persistedSnapshot)) == true else { onEvent(.cancelled); return }
            onEvent(.materialUnavailable(OfficialCloudMaterialReport(
                session: session,
                credentials: nil,
                issues: [OfficialCloudIssue.sanitized(error, stage: "getBleMaterial", round: round)])))
        }
    }

    // MARK: - Manual cloud control (phone-cloud-disassembly:1440–1648, 5485–6083)

    /// 摘要出口统一过滤明显无效的车型/别名字段。
    /// Build 6 曾把 durationType=2 之类数值写进 model 并持久化，旧会话会一直显示 "2"；
    /// 这里在出口处丢弃，不依赖用户重新授权。
    private func displayableModel(_ raw: String, vin: String) -> String {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.count > 1, value.count <= 64 else { return "" }
        if !vin.isEmpty, value.uppercased() == vin.uppercased() { return "" }
        if value.allSatisfy({ $0.isNumber || $0 == "." }) { return "" }
        guard value.filter({ $0.isLetter }).count >= 2 else { return "" }
        return value
    }

    public func storedSessionSummary() throws -> OfficialCloudSessionSummary? {
        guard let session = try sessionLoader() else { return nil }
        return makeSessionSummary(session)
    }

    /// Android lazily supplements plate/model from vehicleInfo, then watchBlueInfo.
    /// Persist only through the session store's compare-and-save so an old request
    /// cannot overwrite a newly authorized vehicle.
    public func refreshVehicleIdentity(authorizationID: UUID) async throws -> OfficialCloudSessionSummary {
        let baseline = try sessionStore.snapshot()
        guard var session = baseline.session, session.id == authorizationID, session.isTokenReady else {
            throw OfficialCloudError.staleAuthorization
        }
        try session.validate()
        let generation = operationGeneration
        let original = session
        do {
            let vehicleInfo = try await fetchVehicleInfo(session: &session)
            try checkIdentityRefresh(baseline, generation: generation)
            if session.vehicle.model.isEmpty || session.vehicle.plate.isEmpty || (session.vehicleBrand ?? "").isEmpty {
                let blueInfo = try await request(path: Path.watchBlueInfo, session: session, extra: [], mode: .login)
                try checkIdentityRefresh(baseline, generation: generation)
                let vin = session.resolvedVIN
                if session.vehicle.plate.isEmpty,
                   let value = vehicleField(in: blueInfo,
                       aliases: ["autoPlate", "plateNo", "plateNumber", "plate", "licensePlate", "auto_plate", "carPlate", "vehiclePlate", "carNumber"],
                       rejectingEqual: vin) { session.vehicle.plate = value }
                if session.vehicle.model.isEmpty, let value = vehicleModel(in: blueInfo, vin: vin) { session.vehicle.model = value }
                if (session.vehicleBrand ?? "").isEmpty,
                   let value = vehicleField(in: blueInfo, aliases: ["vehicleBrand", "vehicle_brand", "brandFlag", "brand", "carBrand"], rejectingEqual: vin) {
                    session.vehicleBrand = value
                }
            }
            _ = vehicleInfo
        } catch {
            if let issue = error as? OfficialCloudIssue, issue.isCloudSessionSuperseded {
                invalidateSessionAfterCloudConflict(issue, authorizationID: session.id)
            } else if let cloudError = error as? OfficialCloudError,
                      case .business(let code, _) = cloudError, code == "9001" {
                clearStoredSession()
            }
            throw error
        }
        try checkIdentityRefresh(baseline, generation: generation)
        if session != original {
            guard try sessionStore.compareAndSave(session, expected: baseline) != nil else {
                throw OfficialCloudError.staleAuthorization
            }
        }
        return makeSessionSummary(session)
    }

    private func checkIdentityRefresh(_ baseline: OfficialCloudSessionStore.Snapshot, generation: UInt64) throws {
        try Task.checkCancellation()
        guard generation == operationGeneration, try sessionStore.isCurrent(baseline) else {
            throw OfficialCloudError.staleAuthorization
        }
    }

    private func makeSessionSummary(_ session: OfficialAuthorizationSession) -> OfficialCloudSessionSummary {
        let vin = session.resolvedVIN
        let masked = vin.count > 8 ? String(vin.prefix(3)) + "••••••••" + String(vin.suffix(4)) : String(repeating: "•", count: vin.count)
        let validated = session.vehicleAssociation.flatMap {
            try? controlSession(authorizationID: session.id, association: $0)
        }
        let canReadVehicleData = session.isTokenReady && !vin.isEmpty
            && !session.vehicle.tboxVersion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return OfficialCloudSessionSummary(authorizationID: session.id, association: session.vehicleAssociation,
            hasToken: session.isTokenReady, hasCloudPassword: !(session.cloudPassWord ?? "").isEmpty,
            canReadVehicleData: canReadVehicleData,
            canControl: validated != nil && !(session.cloudPassWord ?? "").isEmpty,
            maskedVIN: masked, model: displayableModel(session.vehicle.model, vin: vin),
            alias: displayableModel(session.vehicle.alias, vin: vin),
            plate: session.vehicle.plate, energyType: session.vehicle.energyType,
            vehicleBrand: displayableModel(session.vehicleBrand ?? "", vin: vin))
    }

    /// Read cloud telemetry without requiring the command-only account identifier or password.
    public func fetchVehicleStatus(authorizationID: UUID, maximumPolls: Int = 6,
                                   includeStatusNow: Bool = false) async throws -> OfficialCloudTelemetry {
        while running {
            try Task.checkCancellation()
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        try Task.checkCancellation()
        guard (1...10).contains(maximumPolls) else { throw OfficialCloudError.invalidField("maximumPolls") }
        running = true
        defer { running = false }
        let generation = operationGeneration
        guard let session = try sessionLoader() else { throw OfficialCloudError.missingToken }
        try session.validate()
        guard session.id == authorizationID else { throw OfficialCloudError.staleAuthorization }
        guard session.isTokenReady else { throw OfficialCloudError.missingToken }
        let vin = session.resolvedVIN.trimmingCharacters(in: .whitespacesAndNewlines)
        let vehicleVIN = session.vehicle.vin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard vehicleVIN.isEmpty || vehicleVIN == vin else { throw OfficialCloudError.vehicleMismatch }
        let tboxVersion = session.vehicle.tboxVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !vin.isEmpty, !tboxVersion.isEmpty else { throw OfficialCloudError.missingVehicle }
        var serial = try await triggerTelemetrySerial(session: session, tboxVersion: tboxVersion, generation: generation)
        // A serial can arrive before the snapshot. Keep all extra reads within the original poll budget.
        // Android starts the first result lookup immediately after it receives the serial.
        // Only later polls sleep; Android's normal cadence is about 1.2 seconds.
        var delay: Int64?
        var extraReads = 0
        var staleSnapshots = 0
        var retriggered = false
        var provisional: OfficialCloudTelemetry?
        for index in 0..<maximumPolls {
            try checkTelemetrySession(session, generation: generation)
            if let delay { try await clock.sleep(milliseconds: delay) }
            try checkTelemetrySession(session, generation: generation)
            let params = OfficialCloudObject(strings: [
                ("vin", vin), ("energyType", session.vehicle.energyType),
                ("tboxVersion", tboxVersion), ("requestSerial", serial),
                ("version", session.appVersion), ("support", session.support ?? "")])
            let object: OfficialCloudObject
            do {
                object = try await telemetryRequest(params: params, session: session,
                                                    generation: generation, round: index + 1)
            } catch let issue as OfficialCloudIssue {
                // 29 has no confirmed meaning. Never repeat the trigger or a vehicle command.
                guard issue.category == "business:29", index + 1 < maximumPolls,
                      let hint = issue.telemetryHint,
                      [.absent, .waiting, .unrecognized, .noVehicleData].contains(hint)
                else { throw issue }
                if hint != .noVehicleData {
                    guard extraReads < 2 else { throw issue }
                    extraReads += 1
                }
                let previousDelay = delay ?? 1500
                delay = hint == .noVehicleData ? min(previousDelay * 2, 4000)
                    : (extraReads == 1 ? 2500 : 5000)
                continue
            }
            delay = 1200
            if let result = try measurement(object, vin: vin) {
                // Android 首个实时结果常是占位对象：time 为 0，电量/油量/续航/里程/胎压
                // 全为 0，仅 HEV 里程可能已有值。不能在这个阶段直接返回，否则界面只剩 HEV。
                if result.isZeroPlaceholder {
                    provisional = result
                    if index + 1 < maximumPolls {
                        continue
                    }
                }
                let supplemental: OfficialCloudTelemetry?
                if includeStatusNow {
                    do {
                        let statusObject = try await telemetryRequest(
                            params: OfficialCloudObject(strings: [("vin", vin)]),
                            session: session, generation: generation, statusNow: true)
                        supplemental = try measurement(statusObject, vin: vin)
                    } catch {
                        // 实时结果已经有效；statusNow 只负责补充详情，失败时保留主结果。
                        supplemental = nil
                    }
                } else {
                    supplemental = nil
                }
                return supplemental.map { result.merged(with: $0) } ?? result
            }
            // 安卓 brief$2：快照 time 早于要求即判为陈旧，丢弃并换新串号重触发一次。
            // minTimeMs 默认 0，只有服务端给出更早快照且已存在更新读数时才会走到这里。
            let stamp = Int64(object["time"]?.scalarString ?? "") ?? 0
            if stamp > 0, let known = newestSnapshotSeconds, stamp < known,
               !retriggered, index + 1 < maximumPolls {
                staleSnapshots += 1
                retriggered = true
                serial = try await triggerTelemetrySerial(session: session, tboxVersion: tboxVersion,
                                                          generation: generation)
                delay = 1200
                continue
            }
        }
        if let provisional { return provisional }
        throw OfficialCloudIssue(stage: "vehicleRealTimeResult", category: "noMeasurements",
                                 round: maximumPolls, serverText: staleSnapshots > 0
                                     ? "车况全是陈旧快照（丢弃 \(staleSnapshots) 次）" : nil)
    }

    private func measurement(_ object: OfficialCloudObject, vin: String, requireVIN: Bool = false) throws -> OfficialCloudTelemetry? {
        let identities = Set(deepStrings(in: object, aliases: ["vin", "vehicleVin", "frameNo", "vehicleNo"]))
        guard identities.isEmpty ? !requireVIN : identities == Set([vin]) else { throw OfficialCloudError.vehicleMismatch }
        // time 缺失不再直接判为无读数：部分回传只带指标不带时间戳。
        // 此时用 0 表示“时间未知”，由界面显式标注，避免把可用数据整条丢掉。
        var time: Int64 = 0
        if let raw = object["time"]?.scalarString ?? deepFirstString(in: object, aliases: ["time"]),
           let stamp = Int64(raw), stamp > 0 {
            let normalized = stamp >= 100_000_000_000 ? stamp / 1000 : stamp
            if normalized < 32_503_680_000 { time = normalized }
        }
        func number(_ aliases: [String]) -> Double? {
            for alias in aliases {
                for raw in deepStrings(in: object, aliases: [alias]) {
                    if let value = Double(raw), value.isFinite, value >= 0,
                       !alias.hasSuffix("Percent") || value <= 100 { return value }
                }
            }
            return nil
        }
        /// 电量/续航/油量/里程的回包常同时带归一化字段 0 占位和旧字段真实值。
        /// 同一指标优先取有效非零读数；只有全部同名值都为 0 时才保留 0。
        func quantity(_ aliases: [String], percent: Bool = false) -> Double? {
            var firstZero: Double?
            for alias in aliases {
                for raw in deepStrings(in: object, aliases: [alias]) {
                    guard let value = Double(raw), value.isFinite, value >= 0,
                          !percent || value <= 100 else { continue }
                    if value > 0 { return value }
                    if firstZero == nil { firstZero = value }
                }
            }
            return firstZero
        }
        func boolean(_ aliases: [String]) -> Bool? {
            for alias in aliases {
                for raw in deepStrings(in: object, aliases: [alias]) {
                    switch raw.lowercased() {
                    case "true", "1": return true
                    case "false", "0": return false
                    default: continue
                    }
                }
            }
            return nil
        }
        func integer(_ aliases: [String]) -> Int? {
            number(aliases).flatMap { Int(exactly: $0) }
        }
        func text(_ aliases: [String]) -> String? {
            for alias in aliases {
                for raw in deepStrings(in: object, aliases: [alias]) {
                    let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !value.isEmpty, value != "--", value.lowercased() != "null" { return value }
                }
            }
            return nil
        }
        func arrayNumber(_ aliases: [String], _ index: Int) -> Double? {
            let values = deepNumbers(in: object, aliases: aliases)
            return values.indices.contains(index) ? values[index] : nil
        }
        func firstNumber(_ aliases: [String]) -> Double? { number(aliases) }
        let tyrePressures = [
            firstNumber(["leftFrontTirepressure", "leftFrontTirePressure", "lfTyreP", "lfTireP"]),
            firstNumber(["rightFrontTirepressure", "rightFrontTirePressure", "rfTyreP", "rfTireP"]),
            firstNumber(["leftRearTirepressure", "leftRearTirePressure", "lbTyreP", "lrTyreP", "lbTireP"]),
            firstNumber(["rightRearTirepressure", "rightRearTirePressure", "rbTyreP", "rrTyreP", "rbTireP"])
        ]
        let tyreTemps = [
            firstNumber(["leftFrontTiretemperature", "leftFrontTireTemperature", "lfTyreT", "lfTireT"]),
            firstNumber(["rightFrontTiretemperature", "rightFrontTireTemperature", "rfTyreT", "rfTireT"]),
            firstNumber(["leftRearTiretemperature", "leftRearTireTemperature", "lbTyreT", "lrTyreT", "lbTireT"]),
            firstNumber(["rightRearTiretemperature", "rightRearTireTemperature", "rbTyreT", "rrTyreT", "rbTireT"])
        ]
        let pressureValues = tyrePressures.enumerated().map { $0.element ?? arrayNumber(["tires", "tirePressure", "tirepressure"], $0.offset) }
        let temperatureValues = tyreTemps.enumerated().map { $0.element ?? arrayNumber(["tire_temp", "tireTemp", "tireTemperature"], $0.offset) }
        let warningValues = deepTextArray(in: object, aliases: ["warnings", "warning", "rapidTireLeak", "tire_leak", "tireLeak"])
        let warnings: [String] = warningValues.isEmpty
            ? deepStrings(in: object, aliases: ["warnings", "warning"]).flatMap { raw -> [String] in
                guard let data = raw.data(using: .utf8),
                      let values = try? JSONSerialization.jsonObject(with: data) as? [Any] else { return [] }
                return values.compactMap { (value: Any) -> String? in
                    let text = String(describing: value).trimmingCharacters(in: .whitespacesAndNewlines)
                    return text.isEmpty ? nil : text
                }
            }
            : warningValues
        let totalMileage = quantity(["totalMileage", "total_mileage", "mileage", "totalMileageKm", "tM"])
        let reportedHybridMileage = quantity(["hevMileage", "hev_mileage", "hybridMileageKm", "hevM"])
        let hybridMileage: Double?
        if let totalMileage, let reportedHybridMileage, reportedHybridMileage > totalMileage {
            hybridMileage = 0
        } else {
            hybridMileage = reportedHybridMileage
        }
        let telemetry = OfficialCloudTelemetry(snapshotTimeSeconds: time,
            elecPercent: quantity(["elecPercent", "elec_percent", "soc", "battery", "socPct", "bP"], percent: true),
            evEnduranceKm: quantity(["evEndurance", "ev_endurance", "enduranceMileage", "endurance_mileage", "ev_range", "evRange", "batteryRangeKm", "bR"]),
            oilPercent: quantity(["oilPercent", "oil_percent", "fuel_level", "fuel", "fuelPct", "fP"], percent: true),
            oilEnduranceKm: quantity(["oilEndurance", "oil_endurance", "fuelRange", "fuel_range", "oilEnduranceKm", "fR"]),
            totalMileageKm: totalMileage,
            hybridMileageKm: hybridMileage,
            receivedAtMilliseconds: clock.nowMilliseconds(),
            engineOn: boolean(["engineOn", "engineStatus", "engine_on"]),
            locked: boolean(["locked"]),
            windowsOpen: integer(["windowsOpen"]),
            doorOpen: integer(["doorOpen"]),
            charging: boolean(["charging", "chargeState"]),
            consumption: text(["consumption", "totalConsumption", "totalConsumptionEn", "energyConsumption"]),
            insideTempC: firstNumber(["tempInCar", "in_car_temp", "temp_in_car", "tempIn", "tempInBt"]),
            outsideTempC: firstNumber(["tempOutCar", "out_car_temp", "temp_out_car", "tempOut"]),
            insideHumidity: firstNumber(["inHumidity", "insideHumidity", "humidity"]),
            tyreLf: pressureValues[0], tyreRf: pressureValues[1], tyreLb: pressureValues[2], tyreRb: pressureValues[3],
            tyreLfT: temperatureValues[0], tyreRfT: temperatureValues[1], tyreLbT: temperatureValues[2], tyreRbT: temperatureValues[3],
            lampAbs: integer(["lampAbs", "abs", "absStatus"]),
            lampEps: integer(["lampEps", "eps", "epsStatus"]),
            lampEsp: integer(["lampEsp", "ESP", "esp", "espStatus"]),
            lampSrs: integer(["lampSrs", "srs", "srsStatus"]),
            lampSvs: integer(["lampSvs", "svs", "svsStatus"]),
            warnings: warnings.isEmpty ? nil : warnings)
        guard telemetry.hasMeasurements else { return nil }
        if time > 0 { newestSnapshotSeconds = max(newestSnapshotSeconds ?? 0, time) }
        return telemetry
    }

    /// 回退读取：不要求 running 为空。
    /// 主查询在抛错后已经通过 defer 释放 running，但如果上层先拿到 issue 再调用，仍可能撞上残留标志；
    /// 这里只校验会话身份与 generation，避免回退被自身状态静默挡住。
    func reportedStatus(for summary: OfficialCloudSessionSummary, metadata: Bool) async throws -> OfficialCloudTelemetry? {
        try Task.checkCancellation()
        guard let session = try sessionLoader(), session.id == summary.authorizationID,
              session.isTokenReady, let association = session.vehicleAssociation, association == summary.association
        else { throw OfficialCloudError.staleAuthorization }
        try session.validate()
        let vin = association.vin
        let declared = session.vehicle.vin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !vin.isEmpty, declared.isEmpty || declared == vin else { throw OfficialCloudError.vehicleMismatch }
        let generation = operationGeneration
        let object: OfficialCloudObject
        if metadata {
            object = try await request(path: Path.vehicleInfo, session: session, extra: [], mode: .login)
        } else {
            object = try await telemetryRequest(params: OfficialCloudObject(strings: [("vin", vin)]),
                                                session: session, generation: generation, statusNow: true)
        }
        try checkTelemetrySession(session, generation: generation)
        let code = object["code"]?.scalarString ?? ""
        if !code.isEmpty, code != "0" {
            // 外层已放行的对象仍可能带数据层业务码，这里保留说明供上层展示。
            return nil
        }
        return try measurement(object, vin: vin, requireVIN: metadata)
    }

    // Only read-only vehicle status calls attach a poll number and check the decoded payload.
    private func telemetryRequest(params: OfficialCloudObject, session: OfficialAuthorizationSession,
                                  generation: UInt64, round: Int? = nil, statusNow: Bool = false) async throws -> OfficialCloudObject {
        let stage = statusNow ? "getStatusNow" : round == nil ? "vehicleRealTimeRequest" : "vehicleRealTimeResult"
        func validateResponse(_ object: OfficialCloudObject, layer: OfficialCloudIssue.TelemetryLayer) throws {
            guard let code = object["code"]?.scalarString, !code.isEmpty, code != "0" else { return }
            let numeric = (1...8).contains(code.utf8.count) && code.utf8.allSatisfy { (48...57).contains($0) }
            let safeCode = numeric ? code : "unknown"
            throw OfficialCloudIssue(stage: stage, category: "business:\(safeCode)", round: round,
                                     telemetryHint: .init(response: object), telemetryLayer: layer,
                                     serverText: OfficialCloudIssue.diagnosisText(object))
        }
        do {
            let request = try makeControlRequest(path: statusNow ? "watch/control/rc/getStatusNow" : "watch/vehicleInfo/vehicle/\(stage)", params: params, session: session)
            let response = try await transport.send(request)
            try checkTelemetrySession(session, generation: generation)
            let envelope = try unpackEnvelope(response)
            try validateResponse(envelope, layer: .envelope)
            let object = try controlObject(envelope, session: session)
            try validateResponse(object, layer: .payload)
            return object
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try checkTelemetrySession(session, generation: generation)
            if let issue = error as? OfficialCloudIssue {
                if issue.isCloudSessionSuperseded { invalidateSessionAfterCloudConflict(issue, authorizationID: session.id) }
                throw issue
            }
            let issue = OfficialCloudIssue.sanitized(error, stage: stage, round: round)
            if issue.isCloudSessionSuperseded { invalidateSessionAfterCloudConflict(issue, authorizationID: session.id) }
            throw issue
        }
    }

    private func triggerTelemetrySerial(session: OfficialAuthorizationSession, tboxVersion: String,
                                        generation: UInt64) async throws -> String {
        try checkTelemetrySession(session, generation: generation)
        let vin = session.resolvedVIN.trimmingCharacters(in: .whitespacesAndNewlines)
        let params = OfficialCloudObject(strings: [
            ("vin", vin), ("energyType", session.vehicle.energyType),
            ("version", session.appVersion), ("tboxVersion", tboxVersion)])
        let object = try await telemetryRequest(params: params, session: session, generation: generation)
        guard let serial = object["requestSerial"]?.scalarString,
              !serial.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw OfficialCloudIssue(stage: "vehicleRealTimeRequest", category: "missingRequestSerial")
        }
        return serial
    }

    private func checkTelemetrySession(_ session: OfficialAuthorizationSession, generation: UInt64) throws {
        try Task.checkCancellation()
        guard generation == operationGeneration else { throw CancellationError() }
        guard let current = try sessionLoader(), current == session else { throw OfficialCloudError.staleAuthorization }
    }

    /// Cooperative cancellation. A transport already sending a POST may still deliver it.
    /// The caller may also cancel its Task to stop URLSession immediately.
    public func cancelCurrentOperation() { operationGeneration &+= 1 }

    public func triggerVehicleStatus(authorizationID: UUID,
                                    association: OfficialCloudVehicleAssociation) async throws -> String {
        guard !running else { throw OfficialCloudError.operationBusy }
        running = true
        defer { running = false }
        let generation = operationGeneration
        let session = try controlSession(authorizationID: authorizationID, association: association)
        return try await triggerSerial(session: session, generation: generation)
    }

    /// One manual invocation, one control POST. An ambiguous delivery is returned, never replayed.
    /// Protocol confirmation is deliberately independent of physical execution (always notObserved).
    public func submitControl(action: OfficialCloudAction, temperature: Int? = nil,
                              authorizationID: UUID, association: OfficialCloudVehicleAssociation,
                              maximumReceiptPolls: Int = 10) async throws -> OfficialCloudCommandResult {
        guard !running else { throw OfficialCloudError.operationBusy }
        guard (0...10).contains(maximumReceiptPolls) else { throw OfficialCloudError.invalidField("maximumReceiptPolls") }
        running = true
        defer { running = false }
        let generation = operationGeneration
        let session = try controlSession(authorizationID: authorizationID, association: association)
        guard let password = session.cloudPassWord, !password.isEmpty else { throw OfficialCloudError.missingCloudPassword }
        let started = clock.nowMilliseconds()
        let serial = try await triggerSerial(session: session, generation: generation)
        // Android awake is best effort; a cancelled or changed identity must still stop submission.
        do { _ = try await controlRequest(path: "watch/control/rc/remoteAwakeRequest",
                    params: OfficialCloudObject(strings: [("vin", session.resolvedVIN)]), session: session) }
        catch { /* No wake retry. Recheck cancellation and current identity below. */ }
        try checkControlSession(session, generation: generation)
        let params = OfficialCloudObject(strings: [
            ("vin", session.resolvedVIN), ("tboxVersion", session.vehicle.tboxVersion),
            ("requestSerial", serial), ("autoType", session.vehicle.autoType), ("commandPwd", password),
            ("commandType", action.commandType),
            ("controlParamsMap", OfficialCloudWireAdapter.controlParams(action: action, temperature: temperature, airType: session.vehicle.airType)),
            ("source", "watch"), ("version", session.appVersion), ("deviceType", "0")])
        // Build and seal before entering the ambiguous-send boundary. Never fall back to plaintext.
        let request = try makeControlRequest(path: "watch/control/rc/remoteControl", params: params, session: session)
        try checkControlSession(session, generation: generation)
        var result = OfficialCloudCommandResult(operationID: UUID(), authorizationID: session.id,
            association: association, action: action, requestSerial: serial, receiptUUID: nil,
            protocolState: .deliveryUnknown, physicalState: .notObserved, polls: 0, rawReceipt: nil,
            issue: nil, startedAtMilliseconds: started)
        let object: OfficialCloudObject
        do {
            let response = try await transport.send(request)
            try checkControlSession(session, generation: generation)
            let envelope = try controlEnvelope(response)
            object = try controlObject(envelope, session: session)
            try checkControlSession(session, generation: generation)
        } catch {
            // Even an HTTP error or a damaged response can follow a delivered control command.
            // A late completion must not revive a cancelled/cleared operation as accepted.
            var issue = error
            if let cloudIssue = error as? OfficialCloudIssue, cloudIssue.isCloudSessionSuperseded {
                invalidateSessionAfterCloudConflict(cloudIssue, authorizationID: session.id)
            }
            do { try checkControlSession(session, generation: generation) }
            catch {
                issue = error
                result.protocolState = (error is CancellationError || Task.isCancelled) ? .cancelled : .pollingInterrupted
            }
            result.issue = OfficialCloudIssueRecord(.sanitized(issue, stage: "remoteControl"))
            rememberControl(result, session: session, generation: generation)
            return result
        }
        let uuid = object["uuid"]?.scalarString.flatMap { $0.isEmpty ? nil : $0 }
        result = OfficialCloudCommandResult(operationID: result.operationID, authorizationID: session.id,
            association: association, action: action, requestSerial: serial, receiptUUID: uuid,
            protocolState: .acceptedWithoutReceipt, physicalState: .notObserved, polls: 0, rawReceipt: nil,
            issue: nil, startedAtMilliseconds: started)
        rememberControl(result, session: session, generation: generation)
        guard uuid != nil else { return result }
        result = await pollControl(result, session: session, generation: generation, maximumPolls: maximumReceiptPolls)
        rememberControl(result, session: session, generation: generation)
        return result
    }

    /// Query only; never sends awake/trigger/control. Retains the original operation identity.
    public func queryControlReceipt(_ previous: OfficialCloudCommandResult,
                                    maximumPolls: Int = 10) async throws -> OfficialCloudCommandResult {
        guard !running else { throw OfficialCloudError.operationBusy }
        guard (1...10).contains(maximumPolls) else { throw OfficialCloudError.invalidField("maximumPolls") }
        guard let issued = issuedControls[previous.operationID], issued == previous else {
            throw OfficialCloudError.staleAuthorization
        }
        let session = try controlSession(authorizationID: previous.authorizationID, association: previous.association)
        guard previous.receiptUUID != nil else { return previous }
        if previous.protocolState == .confirmedByProtocol || previous.protocolState == .failedByProtocol { return previous }
        running = true
        defer { running = false }
        let generation = operationGeneration
        let result = await pollControl(previous, session: session, generation: generation, maximumPolls: maximumPolls)
        rememberControl(result, session: session, generation: generation)
        return result
    }

    private func rememberControl(_ result: OfficialCloudCommandResult, session: OfficialAuthorizationSession,
                                 generation: UInt64) {
        // A late response must never recreate history after cancellation or session removal.
        guard !Task.isCancelled, generation == operationGeneration,
              let current = try? sessionLoader(), current == session else { return }
        // Bounded, token-free in-memory history. No persistence/logging of requests or receipts.
        if issuedControls.count >= 32, issuedControls[result.operationID] == nil {
            if let oldest = issuedControls.values.min(by: { $0.startedAtMilliseconds < $1.startedAtMilliseconds }) {
                issuedControls.removeValue(forKey: oldest.operationID)
            }
        }
        issuedControls[result.operationID] = result
    }

    private func controlSession(authorizationID: UUID, association: OfficialCloudVehicleAssociation) throws -> OfficialAuthorizationSession {
        try Task.checkCancellation()
        guard let session = try sessionLoader() else { throw OfficialCloudError.missingToken }
        try session.validate()
        guard session.isTokenReady else { throw OfficialCloudError.missingToken }
        guard session.id == authorizationID else { throw OfficialCloudError.staleAuthorization }
        guard let current = session.vehicleAssociation, !current.identifier.isEmpty else { throw OfficialCloudError.missingVehicle }
        guard current == association else { throw OfficialCloudError.vehicleMismatch }
        let vehicleVIN = session.vehicle.vin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard vehicleVIN.isEmpty || vehicleVIN == current.vin else { throw OfficialCloudError.vehicleMismatch }
        guard !session.vehicle.tboxVersion.isEmpty, !session.appVersion.isEmpty else { throw OfficialCloudError.missingVehicle }
        return session
    }

    private func checkControlSession(_ session: OfficialAuthorizationSession, generation: UInt64) throws {
        try Task.checkCancellation()
        guard generation == operationGeneration else { throw CancellationError() }
        guard let current = try sessionLoader(), current == session else { throw OfficialCloudError.staleAuthorization }
    }

    private func triggerSerial(session: OfficialAuthorizationSession, generation: UInt64) async throws -> String {
        try checkControlSession(session, generation: generation)
        let obj = try await controlRequest(path: "watch/vehicleInfo/vehicle/vehicleRealTimeRequest",
            params: OfficialCloudObject(strings: [("vin", session.resolvedVIN), ("energyType", session.vehicle.energyType),
                ("version", session.appVersion), ("tboxVersion", session.vehicle.tboxVersion)]), session: session)
        try checkControlSession(session, generation: generation)
        guard let serial = obj["requestSerial"]?.scalarString, !serial.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw OfficialCloudError.missingRequestSerial
        }
        return serial
    }

    private func pollControl(_ previous: OfficialCloudCommandResult, session: OfficialAuthorizationSession,
                             generation: UInt64, maximumPolls: Int) async -> OfficialCloudCommandResult {
        var result = previous
        guard let uuid = result.receiptUUID, maximumPolls > 0 else { return result }
        for index in 0..<maximumPolls {
            do {
                try checkControlSession(session, generation: generation)
                if index > 0 { try await clock.sleep(milliseconds: 1500) }
                try checkControlSession(session, generation: generation)
                let request = try makeControlRequest(path: "watch/control/rc/remoteControlResult",
                    params: OfficialCloudObject(strings: [("vin", session.resolvedVIN), ("tboxVersion", session.vehicle.tboxVersion),
                        ("requestSerial", uuid), ("commandType", result.action.commandType), ("version", session.appVersion),
                        ("source", "watch"), ("deviceType", "0")]), session: session)
                result.polls += 1
                let envelope = try controlEnvelope(try await transport.send(request))
                let plain: String
                if let cipher = envelope["respondData"]?.scalarString, !cipher.isEmpty {
                    plain = try OfficialCloudCrypto.decrypt(cipher, base64Key: session.encryToken ?? "")
                } else { plain = "" }
                try checkControlSession(session, generation: generation)
                // Store only a recognized status marker, never the potentially sensitive plaintext.
                if let state = OfficialCloudWireAdapter.receiptState(plaintext: plain) {
                    result.protocolState = state
                    result.rawReceipt = state == .confirmedByProtocol ? "\"res\":2" : "\"res\":3"
                    result.issue = nil
                    return result
                }
            } catch {
                result.protocolState = (error is CancellationError || Task.isCancelled) ? .cancelled : .pollingInterrupted
                if let cloudIssue = error as? OfficialCloudIssue, cloudIssue.isCloudSessionSuperseded {
                    invalidateSessionAfterCloudConflict(cloudIssue, authorizationID: session.id)
                }
                result.issue = OfficialCloudIssueRecord(.sanitized(error, stage: "remoteControlResult"))
                return result
            }
        }
        result.protocolState = .pollingExhausted
        result.issue = nil
        return result
    }

    private func makeControlRequest(path: String, params: OfficialCloudObject,
                                    session: OfficialAuthorizationSession) throws -> URLRequest {
        let timestamp = String(clock.nowMilliseconds() + session.timeBaseMilliseconds)
        // loginBody accepts only the exact endpoint parameters, not watchInfo fields.
        let body = try OfficialCloudWireAdapter.loginBody(params, session: session, timestamp: timestamp)
        let sealed = try sealBody(body, session: session)
        var request = URLRequest(url: URL(string: Self.baseURL + path)!)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("android-" + UUID().uuidString, forHTTPHeaderField: "X-Request-id")
        request.setValue("okhttp/4.9.1", forHTTPHeaderField: "User-Agent")
        request.httpBody = Data(OfficialCloudWireAdapter.compactJSON(.object(OfficialCloudObject(strings: [("request", sealed)]))).utf8)
        return request
    }

    private func controlRequest(path: String, params: OfficialCloudObject,
                                session: OfficialAuthorizationSession) async throws -> OfficialCloudObject {
        let request = try makeControlRequest(path: path, params: params, session: session)
        return try controlObject(controlEnvelope(try await transport.send(request)), session: session)
    }

    private func controlEnvelope(_ response: OfficialCloudHTTPResponse) throws -> OfficialCloudObject {
        let envelope = try unpackEnvelope(response)
        if let code = envelope["code"]?.scalarString, !code.isEmpty, code != "0" {
            if code == "9001" {
                if let session = try? sessionLoader() {
                    invalidateSessionAfterCloudConflict(
                        OfficialCloudIssue(stage: "control", category: "business:9001"),
                        authorizationID: session.id)
                }
            }
            throw OfficialCloudError.business(code: code, message: "")
        }
        return envelope
    }

    private func unpackEnvelope(_ response: OfficialCloudHTTPResponse) throws -> OfficialCloudObject {
        guard (200...299).contains(response.statusCode) else { throw OfficialCloudError.httpStatus(response.statusCode) }
        guard response.body.count <= 2_097_152 else { throw OfficialCloudError.oversizedResponse }
        let raw = String(decoding: response.body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let envelope: OfficialCloudObject
        if let outer = try? OfficialCloudWireAdapter.parseObject(response.body) {
            if let sealed = outer["response"]?.scalarString, let opened = try? codec.open(sealed) {
                envelope = try OfficialCloudWireAdapter.parseObject(opened)
            } else { envelope = outer }
        } else {
            envelope = try OfficialCloudWireAdapter.parseObject(codec.open(raw))
        }
        return envelope
    }

    private func controlObject(_ envelope: OfficialCloudObject, session: OfficialAuthorizationSession) throws -> OfficialCloudObject {
        if let cipher = envelope["respondData"]?.scalarString, !cipher.isEmpty {
            let plain = try OfficialCloudCrypto.decrypt(cipher, base64Key: session.encryToken ?? "")
            return try OfficialCloudWireAdapter.parseObject(Data(plain.utf8))
        }
        return envelope
    }

    // MARK: - 校时

    /// 原版逻辑：取 serverTime 与 timeSpan；
    /// 若 serverTime 有效且 |serverTime - localNow| > timeSpan，则 timeBase = serverTime - localNow，否则 timeBase = 0。
    private func calibrateServerTime(session: inout OfficialAuthorizationSession) async throws {
        // serverTime() 使用 bodyWatchInfo（明文），并带两个空字段 objective / identifier
        let obj = try await request(path: Path.serverTime, session: session,
                                    extra: [("objective", .string("")), ("identifier", .string(""))],
                                    mode: .watchInfo)
        let serverTime = Int64(obj["serverTime"]?.scalarString ?? "0") ?? 0
        let timeSpan = Int64(obj["timeSpan"]?.scalarString ?? "0") ?? 0
        let localNow = clock.nowMilliseconds()
        if serverTime != 0 {
            let offset = serverTime - localNow
            timeBase = abs(offset) <= timeSpan ? 0 : offset
        } else {
            timeBase = 0
        }
        session.timeBaseMilliseconds = timeBase
        calibrated = true
    }

    // MARK: - 请求层（严格照 WatchApiClient.post / business）

    /// WatchChan.b：对 body 做 F 模式封装，返回封装后的字符串。
    private func sealBody(_ body: String, session: OfficialAuthorizationSession) throws -> String {
        let wrapped = try OfficialCloudWireAdapter.wrapDevice(
            body: body,
            deviceFields: OfficialCloudWireAdapter.deviceFields(session: session),
            serviceTime: String(clock.nowMilliseconds()))
        return try codec.seal(wrapped, mode: .f)
    }

    /// 请求体构造模式（原版三类接口用法不同）
    private enum BodyMode {
        /// bodyWatchInfo：明文参数 + sign（createQrCode / getServerCurrentTime）
        case watchInfo
        /// bodyParams：encryData 加密 + sign，key=watchImei，includeSession=false，includeChannel=false（getQRCodeStatus）
        case encrypted
        /// bodyParams：encryData + sign，key=watchImei，includeSession=false，includeChannel=true（getToken）
        case encryptedChannel
        /// bodyLoginParams：登录态，key=encryToken，includeSession=true（getVehicleInfo / getWatchBlueInfo）
        case login
    }

    /// bodyWatchInfo：参数 + sign（key = watchImei），明文 WatchPy 序列化，不含 encryData。
    private func bodyWatchInfo(session: OfficialAuthorizationSession,
                               extra: [(String, OfficialCloudValue)] = []) throws -> String {
        var params = watchInfoParams(session: session, extra: extra)
        let sign = try OfficialCloudCrypto.sign(params, signKey: session.watchImei)
        params["sign"] = .string(sign)
        return OfficialCloudWireAdapter.watchPyValue(.object(params))
    }

    private func watchInfoParams(session: OfficialAuthorizationSession,
                                 extra: [(String, OfficialCloudValue)] = []) -> OfficialCloudObject {
        // WatchApiClient(..., null, null, null, ...) substitutes WATCH/byd/WATCH for the
        // three watch-device fields. Local iPhone device values never go on the wire.
        var params = OfficialCloudObject(strings: [
            ("watchImei", session.watchImei),
            ("watchModel", OfficialCloudWireAdapter.watchDeviceModel),
            ("watchBrand", OfficialCloudWireAdapter.watchDeviceBrand),
            ("watchName", OfficialCloudWireAdapter.watchDeviceName),
            ("reqTimestamp", nowTimestamp()),
            ("watchAppVersion", OfficialCloudWireAdapter.watchAppVersion),
            ("watchOs", OfficialCloudWireAdapter.watchOSLiteral),
        ])
        for (k, v) in extra { params[k] = v }
        return params
    }

    /// bodyParams callers pass their own map, not the bodyWatchInfo identity fields.
    private func bodyParamsParams(extra: [(String, OfficialCloudValue)]) -> OfficialCloudObject {
        var params = OfficialCloudObject()
        for (k, v) in extra { params[k] = v }
        return params
    }

    private func request(path: String, session: OfficialAuthorizationSession,
                         extra: [(String, OfficialCloudValue)] = [],
                         mode: BodyMode = .watchInfo) async throws -> OfficialCloudObject {
        let body: String
        switch mode {
        case .watchInfo:
            body = try bodyWatchInfo(session: session, extra: extra)
        case .encrypted:
            // bodyParams({uuid}, watchImei, null, false, false)：encryData + sign
            let params = bodyParamsParams(extra: extra)
            body = try OfficialCloudWireAdapter.bodyParams(
                params,
                session: session,
                encryptionKey: session.watchImei,
                signKey: session.watchImei,
                timestamp: nowTimestamp(),
                includeSession: false,
                includeChannel: false)
        case .encryptedChannel:
            // getToken：bodyParams({uuid}, watchImei, null, false, true) —— includeChannel=true 带上 appChannel
            let params = bodyParamsParams(extra: extra)
            body = try OfficialCloudWireAdapter.bodyParams(
                params,
                session: session,
                encryptionKey: session.watchImei,
                signKey: session.watchImei,
                timestamp: nowTimestamp(),
                includeSession: false,
                includeChannel: true)
        case .login:
            // 安卓 bodyLoginParams=0x295698：params 只有 appVersion / softType，
            // 外加非空时的 terminalType；不含 watchModel/watchBrand/watchName/watchOs。
            // 之前误用 watchInfoParams，把 watch 身份字段一起塞进登录态请求，
            // 服务端按登录态校验参数即返回 business:273（getVehicleInfo 失败）。
            var params = OfficialCloudObject(strings: [
                ("appVersion", session.appVersion),
                ("softType", session.softType),
            ])
            if let terminal = session.terminalType?
                .trimmingCharacters(in: .whitespacesAndNewlines), !terminal.isEmpty {
                params["terminalType"] = .string(terminal)
            }
            for (k, v) in extra { params[k] = v }
            body = try OfficialCloudWireAdapter.bodyParams(
                params,
                session: session,
                encryptionKey: session.encryToken ?? "",
                signKey: session.signToken ?? session.watchImei,
                timestamp: nowTimestamp(),
                includeSession: true,
                includeChannel: true)
        }
        let req = makeRequest(path: path, session: session, body: body)

        let response = try await transport.send(req)
        guard (200...299).contains(response.statusCode) else {
            throw OfficialCloudError.httpStatus(response.statusCode)
        }
        guard response.body.count <= 2_097_152 else { throw OfficialCloudError.oversizedResponse }

        // 响应可能是 F 封装（与请求对称）：先尝试解密，失败则按明文解析。
        let raw = String(decoding: response.body, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        lastEnvelopePreview = String(raw.prefix(120))

        // 主要形态：{"response":"F<密文>"} —— 取出 response 字段再解密
        if let outer = try? OfficialCloudWireAdapter.parseObject(response.body),
           let sealed = outer["response"]?.scalarString ?? outer["respondData"]?.scalarString
                        ?? outer["data"]?.scalarString,
           let opened = try? codec.open(sealed) {
            return try unwrap(opened, session: session, mode: mode)
        }
        // 整个 body 就是纯密文
        if let opened = try? codec.open(raw), opened.count > 1 {
            return try unwrap(opened, session: session, mode: mode)
        }
        // 明文 JSON 直接走
        return try unwrap(response.body, session: session, mode: mode)
    }

    /// WatchChan.b(body, "F", deviceMap, _) + {"request": ...} + 真实请求头
    private func makeRequest(path: String, session: OfficialAuthorizationSession,
                             body: String) -> URLRequest {
        var req = URLRequest(url: URL(string: Self.baseURL + path)!)
        req.httpMethod = "POST"
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue("android-" + UUID().uuidString, forHTTPHeaderField: "X-Request-id")
        req.setValue("okhttp/4.9.1", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 30

        // 外层封装；封装失败时退回原 body，并由 unwrap 的 code 判定暴露真实错误
        if let sealed = try? sealBody(body, session: session) {
            let envelope = OfficialCloudObject(strings: [("request", sealed)])
            req.httpBody = Data(OfficialCloudWireAdapter.compactJSON(.object(envelope)).utf8)
        } else {
            req.httpBody = Data(body.utf8)
        }
        return req
    }

    /// business/unwrap：解析解密后的业务 JSON（可能仍包一层 response/respondData）。
    private func unwrap(_ data: Data, session: OfficialAuthorizationSession,
                        mode: BodyMode) throws -> OfficialCloudObject {
        lastResponsePreview = String(decoding: data.prefix(300), as: UTF8.self)
        if data.isEmpty { throw OfficialCloudError.invalidJSON }
        let obj: OfficialCloudObject
        do {
            obj = try OfficialCloudWireAdapter.parseObject(data)
        } catch {
            throw OfficialCloudError.business(code: "unparsable", message: lastResponsePreview)
        }
        if let code = obj["code"]?.scalarString, !code.isEmpty, code != "0" {
            if code == "9001" {
                let issue = OfficialCloudIssue(stage: "request", category: "business:9001")
                invalidateSessionAfterCloudConflict(issue, authorizationID: session.id)
            }
            throw OfficialCloudError.business(code: code, message: obj["message"]?.scalarString ?? "")
        }
        // 内层解密 key：login 模式用 encryToken，其余用 watchImei
        let innerKey = (mode == .login) ? (session.encryToken ?? session.watchImei) : session.watchImei
        for key in ["respondData", "response", "data"] {
            guard let inner = obj[key], let cipher = inner.scalarString, !cipher.isEmpty else { continue }
            if let plain = try? OfficialCloudCrypto.decrypt(cipher, base64Key: innerKey),
               let decrypted = plain.data(using: .utf8) {
                if let nested = try? OfficialCloudWireAdapter.parseObject(decrypted) {
                    return nested
                }
                throw OfficialCloudError.business(code: "plainNotJSON",
                                                  message: String(plain.prefix(200)))
            }
            if let opened = try? codec.open(cipher),
               let nested = try? OfficialCloudWireAdapter.parseObject(opened) {
                return nested
            }
            if let direct = try? OfficialCloudWireAdapter.parseObject(Data(cipher.utf8)) {
                return direct
            }
        }
        return obj
    }

    // MARK: - 具体接口

    private func createQrCode(session: OfficialAuthorizationSession, round: Int) async throws -> OfficialQRCode {
        let obj = try await request(path: Path.createQrCode, session: session,
                                    extra: [])
        for key in ["uuid", "qrCode", "qrCodeId", "qrcode", "qr", "id", "code"] {
            if let value = obj[key]?.scalarString, !value.isEmpty, value.count >= 8 {
                return try OfficialQRCode(uuid: value, round: round,
                                          expiresAtMilliseconds: clock.nowMilliseconds() + 110_000)
            }
        }
        let keys = obj.fields.map { $0.key }.joined(separator: ",")
        throw OfficialCloudError.business(
            code: "noUUID",
            message: "keys=[\(keys)] resp=\(lastResponsePreview) env=\(lastEnvelopePreview)")
    }

    private func queryQRStatus(session: OfficialAuthorizationSession, uuid: String) async throws -> QRStatus {
        let obj = try await request(path: Path.qrStatus, session: session,
                                    extra: [("uuid", .string(uuid))], mode: .encrypted)
        let codeStatus = obj["codeStatus"]?.scalarString ?? obj["status"]?.scalarString
        let appChannel = obj["appChannel"]?.scalarString
        return QRStatus(codeStatus: codeStatus, appChannel: appChannel,
                        rawKeys: obj.fields.map { $0.key })
    }

    private func exchangeToken(session: inout OfficialAuthorizationSession, uuid: String) async throws {
        // WatchApiClient.getToken only puts {"uuid": ...} in the encrypted params map.
        // appChannel is added to the signature and envelope by includeChannel=true.
        let extra: [(String, OfficialCloudValue)] = [("uuid", .string(uuid))]
        // getToken 用 bodyParams（encryData 加密），includeChannel=true 带上 appChannel
        let obj = try await request(path: Path.token, session: session,
                                    extra: extra, mode: .encryptedChannel)
        session.signToken = obj["signToken"]?.scalarString ?? obj["sign"]?.scalarString
        session.encryToken = obj["encryToken"]?.scalarString
        session.cloudPassWord = obj["passWord"]?.scalarString ?? obj["cloudPassWord"]?.scalarString
        if let userType = obj["userType"]?.scalarString, !userType.isEmpty { session.userType = userType }
        session.identifier = obj["identifier"]?.scalarString
        session.identifierType = obj["identifierType"]?.scalarString
        session.objective = obj["objective"]?.scalarString
        session.vehicleBrand = obj["vehicleBrand"]?.scalarString
        session.support = obj["support"]?.scalarString
        // 安卓 getToken=0x296730 还会写回这三个字段，它们随后参与车况请求参数：
        //   appVersion -> vehicleRealTimeRequest/Result 的 version
        //   softType / terminalType -> bodyLoginParams
        // 之前漏写，导致车况请求 version 恒为本地默认 "470"，与服务端登记的版本不一致。
        if let value = obj["appVersion"]?.scalarString, !value.isEmpty { session.appVersion = value }
        if let value = obj["softType"]?.scalarString, !value.isEmpty { session.softType = value }
        if let value = obj["terminalType"]?.scalarString, !value.isEmpty { session.terminalType = value }
        if let channel = obj["appChannel"]?.scalarString, !channel.isEmpty { session.appChannel = channel }
        guard session.isTokenReady else { throw OfficialCloudError.missingToken }
    }

    /// 车辆资料字段只按协议里真实存在的键取值。
    /// 原实现用 type/model/energy 这类过宽别名做深度遍历，会把 durationType=2 之类的字段当成车型，
    /// 于是「车型」显示成 "2"、后续「车辆资料」通道因缺少 time 被判为无读数。这里改为精确键 + 值校验。
    private func fetchVehicleInfo(session: inout OfficialAuthorizationSession) async throws -> OfficialCloudObject {
        let obj = try await request(path: Path.vehicleInfo, session: session,
                                    extra: [], mode: .login)
        var vehicle = session.vehicle
        let vin = vehicleVin(in: obj) ?? vehicle.vin
        vehicle.vin = vin
        if let value = vehicleField(in: obj, aliases: ["autoType"], rejectingEqual: vin) { vehicle.autoType = value }
        if let value = vehicleField(in: obj, aliases: ["energyType"], rejectingEqual: vin, allowNumeric: true) { vehicle.energyType = value }
        if let value = vehicleField(in: obj, aliases: ["tboxVersion", "tBoxVersion"], rejectingEqual: vin, allowNumeric: true) { vehicle.tboxVersion = value }
        if let value = vehicleField(in: obj, aliases: ["airType"], rejectingEqual: vin) { vehicle.airType = value }
        if let value = vehicleField(in: obj, aliases: ["autoPlate", "plateNo", "plateNumber", "plate", "licensePlate", "auto_plate", "carPlate", "vehiclePlate", "carNumber"], rejectingEqual: vin) { vehicle.plate = value }
        if let value = vehicleModel(in: obj, vin: vin) { vehicle.model = value }
        if let value = vehicleField(in: obj, aliases: ["vehicleName", "alias", "nickName"], rejectingEqual: vin) { vehicle.alias = value }
        session.vehicle = vehicle
        if let identifier = deepFirstString(in: obj, aliases: ["identifier", "userIdentifier", "accountIdentifier"]), !identifier.isEmpty {
            session.identifier = identifier
        }
        if let identifierType = deepFirstString(in: obj, aliases: ["identifierType", "userIdentifierType"]), !identifierType.isEmpty {
            session.identifierType = identifierType
        }
        if let objective = deepFirstString(in: obj, aliases: ["objective"]) {
            session.objective = objective
        } else if session.resolvedVIN.isEmpty,
                  let vin = deepFirstString(in: obj, aliases: ["vin", "vehicleVin", "vehicleVIN", "frameNo", "vehicleNo"]) {
            session.objective = vin
        }
        if let brand = deepFirstString(in: obj, aliases: ["vehicleBrand", "vehicle_brand", "brandFlag", "brandName", "brand", "carBrand"]) {
            session.vehicleBrand = brand
        }
        return obj
    }

    /// VIN 只接受 17 位、字母数字且不含 I/O/Q 的形态；否则返回 nil，不猜测。
    private func vehicleVin(in object: OfficialCloudObject) -> String? {
        for key in ["vin", "vehicleVin", "frameNo", "vehicleNo"] {
            guard let raw = deepFirstString(in: object, aliases: [key]) else { continue }
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard value.count == 17,
                  value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
                  !value.contains("I"), !value.contains("O"), !value.contains("Q") else { continue }
            return value
        }
        return nil
    }

    /// 精确键取值：过滤空串与 VIN 回显；展示字段默认过滤纯数字，协议枚举可显式放行。
    private func vehicleField(in object: OfficialCloudObject,
                             aliases: [String],
                             rejectingEqual vin: String,
                             allowNumeric: Bool = false) -> String? {
        for alias in aliases {
            guard let raw = deepFirstString(in: object, aliases: [alias]) else { continue }
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            if value.uppercased() == vin.uppercased() { continue }
            guard allowNumeric || value.contains(where: { $0.isLetter }) else { continue }
            return value
        }
        return nil
    }

    /// 车型不接受纯数字与 VIN 前缀式取值；命中这些形态时视为未识别，避免把 "2" 显示成车型。
    private func vehicleModel(in object: OfficialCloudObject, vin: String) -> String? {
        for alias in ["modelName", "displayModelName", "vehicleName", "model", "model_name", "vehicleModel", "seriesName", "autoTypeName", "autoType", "carModel", "autoModel"] {
            guard let raw = deepFirstString(in: object, aliases: [alias]) else { continue }
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, value.count > 1, value.count <= 64 else { continue }
            if value.uppercased() == vin.uppercased() { continue }
            if value.allSatisfy({ $0.isNumber || $0 == "." }) { continue }
            let letters = value.filter { $0.isLetter }
            guard letters.count >= 2 else { continue }
            return value
        }
        return nil
    }

    private func fetchBleCredentials(session: OfficialAuthorizationSession,
                                     vehicleInfo: OfficialCloudObject?) async throws -> BleCredentialSet {
        // 安卓先取 vehicleInfo，再取 watchBlueInfo；每个字段均 vehicleInfo 优先，空值才回退。
        let blueInfo = try await request(path: Path.watchBlueInfo, session: session,
                                         extra: [], mode: .login)
        let sources = [vehicleInfo, Optional(blueInfo)]
        func first(_ aliases: [String]) -> String? {
            for source in sources {
                if let source, let value = deepFirstString(in: source, aliases: aliases) { return value }
            }
            return nil
        }

        let dk = first(["dk", "bleDkKey", "ble_dk_key", "bleKaKey", "ble_ka_key", "bleKdKey", "ble_kd_key", "ka", "kd", "bluetoothKey"])
        let legacy = first(["bluetoothPassword", "password", "passWord", "blePassword", "ble_password", "bluetoothPwd", "pwd", "blePassWord"])
        let protocolValue = first(["authBluetoothProtocol", "bluetoothProtocol", "bleProtocol", "authProtocol", "protocol"])
        let protocolState = first(["authBluetoothProtocolState", "bluetoothProtocolState", "bleProtocolState", "protocolState", "state"]) ?? "0"
        let keyNumber = first(["keyNo", "keyNumber", "keyNum", "keynum", "bleKeyNo", "bleKeyNumber"]).flatMap(parseInteger)
        let mac = first(["mac", "bluetoothMac", "bluetoothMAC", "bleMac", "ble_mac", "bluetoothAddress", "bleAddress"])
        let ownerPhone = first(["ownerPhone", "phone", "mobile", "userPhone", "telephone", "phoneNumber"])
        let phoneAliases = ["ownerPhone", "phone", "mobile", "userPhone", "telephone", "phoneNumber"]
        var phoneCandidates: [String] = []
        for source in sources.compactMap({ $0 }) {
            for value in deepStrings(in: source, aliases: phoneAliases) where !phoneCandidates.contains(value) {
                phoneCandidates.append(value)
            }
        }
        let family: OfficialBleFamily?
        if !(dk ?? "").isEmpty {
            family = .dk
        } else if !(legacy ?? "").isEmpty || protocolValue == "0" {
            family = .legacy
        } else {
            family = nil
        }
        guard let family else { throw OfficialCloudError.invalidField("materialFamily") }

        let association = session.vehicleAssociation
            ?? OfficialCloudVehicleAssociation(vin: session.objective ?? "",
                                               identifier: session.identifier ?? "",
                                               vehicleBrand: session.vehicleBrand ?? "")
        let material = BleCredentialSet(
            authorizationID: session.id,
            association: association,
            watchImei: session.watchImei,
            family: family,
            dk: dk,
            legacyBluetoothPassword: legacy,
            authBluetoothProtocol: protocolValue,
            authBluetoothProtocolState: protocolState,
            keyNumber: keyNumber.map(Int64.init),
            cloudBluetoothMAC: mac,
            ownerPhone: ownerPhone,
            phoneCandidates: phoneCandidates,
            obtainedAtMilliseconds: clock.nowMilliseconds())
        guard material.hasUsableMaterial else {
            throw OfficialCloudError.invalidField("material")
        }
        return material
    }

    // Android deepStr/walk：按响应遍历顺序找值，根节点深度为 0，最多递归到 6 层。
    private func deepFirstString(in object: OfficialCloudObject,
                                 aliases: [String],
                                 maxDepth: Int = 6) -> String? {
        deepFirstString(in: .object(object), aliases: aliases, depth: 0, maxDepth: maxDepth)
    }

    private func deepStrings(in object: OfficialCloudObject,
                             aliases: [String],
                             maxDepth: Int = 8) -> [String] {
        var result: [String] = []
        collectStrings(in: .object(object), aliases: Set(aliases.map(normalizeFieldKey)), depth: 0,
                       maxDepth: maxDepth, into: &result)
        return result
    }

    private func deepNumbers(in object: OfficialCloudObject,
                             aliases: [String],
                             maxDepth: Int = 6) -> [Double] {
        var result: [Double] = []
        collectNumbers(in: .object(object), aliases: Set(aliases.map(normalizeFieldKey)), depth: 0,
                       maxDepth: maxDepth, into: &result)
        return result.filter { $0.isFinite }
    }

    private func deepTextArray(in object: OfficialCloudObject,
                               aliases: [String],
                               maxDepth: Int = 6) -> [String] {
        var result: [String] = []
        collectTextArray(in: .object(object), aliases: Set(aliases.map(normalizeFieldKey)), depth: 0,
                         maxDepth: maxDepth, into: &result)
        var seen = Set<String>()
        return result.filter {
            !$0.isEmpty && $0 != "--" && $0.lowercased() != "null" && seen.insert($0).inserted
        }
    }

    private func collectNumbers(in value: OfficialCloudValue,
                                aliases: Set<String>, depth: Int, maxDepth: Int,
                                into result: inout [Double]) {
        guard depth <= maxDepth else { return }
        switch value {
        case .object(let object):
            for field in object.fields {
                if aliases.contains(normalizeFieldKey(field.key)) {
                    appendNumbers(from: field.value, into: &result)
                }
                if depth < maxDepth {
                    collectNumbers(in: field.value, aliases: aliases, depth: depth + 1,
                                   maxDepth: maxDepth, into: &result)
                }
            }
        case .array(let values):
            for child in values { appendNumbers(from: child, into: &result) }
        case .string, .number, .bool, .null:
            break
        }
    }

    private func appendNumbers(from value: OfficialCloudValue, into result: inout [Double]) {
        switch value {
        case .number(let raw), .string(let raw):
            if let number = Double(raw), number.isFinite { result.append(number) }
        case .array(let values):
            for child in values { appendNumbers(from: child, into: &result) }
        case .object, .bool, .null:
            break
        }
    }

    private func collectTextArray(in value: OfficialCloudValue,
                                  aliases: Set<String>, depth: Int, maxDepth: Int,
                                  into result: inout [String]) {
        guard depth <= maxDepth else { return }
        switch value {
        case .object(let object):
            for field in object.fields {
                if aliases.contains(normalizeFieldKey(field.key)) {
                    appendTextValues(from: field.value, into: &result)
                }
                if depth < maxDepth {
                    collectTextArray(in: field.value, aliases: aliases, depth: depth + 1,
                                     maxDepth: maxDepth, into: &result)
                }
            }
        case .array(let values):
            for child in values {
                if case .object = child {
                    collectTextArray(in: child, aliases: aliases, depth: depth + 1,
                                     maxDepth: maxDepth, into: &result)
                }
            }
        case .string, .number, .bool, .null:
            break
        }
    }

    private func appendTextValues(from value: OfficialCloudValue, into result: inout [String]) {
        switch value {
        case .string(let raw), .number(let raw):
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { result.append(value) }
        case .array(let values):
            for child in values { appendTextValues(from: child, into: &result) }
        case .object, .bool, .null:
            break
        }
    }

    private func deepFirstString(in value: OfficialCloudValue,
                                 aliases: [String],
                                 depth: Int,
                                 maxDepth: Int) -> String? {
        var values: [String] = []
        collectStrings(in: value, aliases: Set(aliases.map(normalizeFieldKey)), depth: depth,
                       maxDepth: maxDepth, into: &values)
        return values.first
    }

    private func collectStrings(in value: OfficialCloudValue,
                                aliases: Set<String>,
                                depth: Int,
                                maxDepth: Int,
                                into result: inout [String]) {
        guard depth <= maxDepth else { return }
        switch value {
        case .object(let object):
            for field in object.fields {
                if aliases.contains(normalizeFieldKey(field.key)), let scalar = cleanedScalar(field.value) {
                    result.append(scalar)
                }
                if depth < maxDepth {
                    collectStrings(in: field.value, aliases: aliases, depth: depth + 1,
                                   maxDepth: maxDepth, into: &result)
                }
            }
        case .array(let values):
            guard depth < maxDepth else { return }
            for child in values {
                collectStrings(in: child, aliases: aliases, depth: depth + 1,
                               maxDepth: maxDepth, into: &result)
            }
        case .string(let text):
            // 云端部分回包会把完整车况 JSON 再包成字符串；只展开看起来是对象的有限长度文本。
            if depth < maxDepth, let nested = nestedJSONObject(text) {
                collectStrings(in: .object(nested), aliases: aliases, depth: depth + 1,
                               maxDepth: maxDepth, into: &result)
            }
        case .number, .bool, .null:
            break
        }
    }

    private func nestedJSONObject(_ text: String) -> OfficialCloudObject? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, trimmed.count <= 1_000_000, trimmed.first == "{" else { return nil }
        return try? OfficialCloudWireAdapter.parseObject(Data(trimmed.utf8))
    }

    private func cleanedScalar(_ value: OfficialCloudValue) -> String? {
        switch value {
        case .string(let text), .number(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case .bool(let flag): return flag ? "true" : "false"
        case .object, .array, .null: return nil
        }
    }

    private func normalizeFieldKey(_ value: String) -> String {
        value.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    private func parseInteger(_ value: String) -> Int? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = Int(trimmed) { return exact }
        guard let decimal = Double(trimmed), decimal.isFinite,
              decimal.rounded(.towardZero) == decimal else { return nil }
        return Int(exactly: decimal)
    }

    private struct QRStatus: Sendable {
        let codeStatus: String?
        let appChannel: String?
        let rawKeys: [String]
        var appChannelReady: Bool { !(appChannel ?? "").isEmpty && appChannel != "0" }
    }
}
