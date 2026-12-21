import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(UIKit)
import UIKit
#endif
#if canImport(Darwin)
import Darwin
#endif

/// Only F is used by the observed CN API. S must be explicitly supported by the injected codec.
public enum OfficialCloudOuterMode: String, Sendable { case f = "F", s = "S" }

/// Byte-only boundary. The Swift wire adapter owns WatchPy formatting, device append and checkcode.
public protocol OfficialCloudOuterCodec: Sendable {
    func seal(_ wrappedUTF8: Data, mode: OfficialCloudOuterMode) throws -> String
    func open(_ encoded: String) throws -> Data
}

public struct OfficialCloudHTTPResponse: Sendable {
    public let statusCode: Int
    public let body: Data
    public init(statusCode: Int, body: Data) { self.statusCode = statusCode; self.body = body }
}

public protocol OfficialCloudHTTPTransport: Sendable {
    /// One send only. Implementations must not replay a control POST after ambiguous network failure.
    func send(_ request: URLRequest) async throws -> OfficialCloudHTTPResponse
}

/// Inject URLSession (including URLProtocol mocks). No request occurs during construction.
public final class OfficialURLSessionTransport: OfficialCloudHTTPTransport, @unchecked Sendable {
    private let session: URLSession
    public init(session: URLSession) { self.session = session }
    public func send(_ request: URLRequest) async throws -> OfficialCloudHTTPResponse {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw OfficialCloudError.invalidHTTPResponse }
        return OfficialCloudHTTPResponse(statusCode: http.statusCode, body: data)
    }
}

public protocol OfficialCloudClock: Sendable {
    func nowMilliseconds() -> Int64
    /// Monotonic time is used for deadlines and cached serial lifetime.
    func monotonicMilliseconds() -> Int64
    func sleep(milliseconds: Int64) async throws
}

public struct OfficialSystemClock: OfficialCloudClock {
    public init() {}
    public func nowMilliseconds() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
    public func monotonicMilliseconds() -> Int64 { Int64(ProcessInfo.processInfo.systemUptime * 1000) }
    public func sleep(milliseconds: Int64) async throws {
        guard milliseconds >= 0, milliseconds <= 600_000 else { throw OfficialCloudError.invalidField("sleep") }
        try Task.checkCancellation()
        try await Task<Never, Never>.sleep(nanoseconds: UInt64(milliseconds) * 1_000_000)
    }
}

public enum OfficialCloudError: Error, Equatable, Sendable, LocalizedError {
    case invalidField(String), invalidBase64, invalidHex, invalidUTF8, invalidJSON
    case oversizedResponse, crypto(Int32), invalidHTTPResponse, httpStatus(Int)
    case business(code: String, message: String)
    case missingToken, missingCloudPassword, missingUUID, authorizationExpired, authorizationBusy
    case missingVehicle, vehicleMismatch, staleAuthorization, missingRequestSerial
    case briefTimedOut(staleSnapshots: Int), persistence(Int32), persistenceCorrupt
    case operationBusy, outerModeUnsupported
    public var errorDescription: String? {
        switch self {
        case .invalidField(let field): return "Invalid field: \(field)."
        case .invalidBase64: return "Invalid canonical Base64 key."
        case .invalidHex: return "Invalid hexadecimal ciphertext."
        case .invalidUTF8: return "Expected valid UTF-8."
        case .invalidJSON: return "Expected a JSON object."
        case .oversizedResponse: return "Response exceeds the configured byte limit."
        case .crypto(let status): return "Crypto operation failed (\(status))."
        case .invalidHTTPResponse: return "Expected an HTTP response."
        case .httpStatus(let status): return "HTTP status \(status)."
        case .business(let code, _): return "Cloud business response code=\(code)."
        case .missingToken: return "The cloud session has no encryption token."
        case .missingCloudPassword: return "The cloud session has no command passWord."
        case .missingUUID: return "The create response has no uuid."
        case .authorizationExpired: return "Six QR rounds completed without authorization."
        case .authorizationBusy: return "QR authorization is already running."
        case .missingVehicle: return "The cloud session has no vehicle identity."
        case .vehicleMismatch: return "Cloud session and material vehicle identities differ."
        case .staleAuthorization: return "Authorization changed while the operation was running."
        case .missingRequestSerial: return "The cloud response has no requestSerial."
        case .briefTimedOut(let stale): return "Vehicle snapshot polling ended; stale snapshots=\(stale)."
        case .persistence(let status): return "Keychain operation failed (\(status))."
        case .persistenceCorrupt: return "Stored cloud record failed validation."
        case .operationBusy: return "A cloud business operation is already running."
        case .outerModeUnsupported: return "The selected outer mode has no adapter."
        }
    }
}

/// Diagnostic events intentionally carry no tokens, passwords, raw responses or key bytes.
public struct OfficialCloudIssue: Error, Sendable, Equatable {
    public let stage: String
    public let category: String
    public let round: Int?
    public enum TelemetryHint: String, Sendable {
        case waiting = "结果尚未就绪"
        case throttled = "请求频繁，请稍后再试"
        case authorization = "请检查云端授权"
        case parameters = "请求参数有误"
        case offline = "车辆离线"
        case noVehicleData = "云端暂无车况数据"
        case unrecognized = "未识别的云端提示"
        case absent = "云端未附说明"

        init(response: OfficialCloudObject) {
            let text = ["message", "msg", "errorMessage", "errorMsg"].compactMap { key -> String? in
                guard case .string(let value)? = response[key] else { return nil }
                return String(value.prefix(256)).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            }.filter { !$0.isEmpty }.joined(separator: " ")
            func contains(_ phrases: [String]) -> Bool { phrases.contains { text.contains($0) } }
            if text.isEmpty { self = .absent }
            else if contains(["频繁", "限流", "次数上限", "too many requests", "rate limit"]) { self = .throttled }
            else if contains(["登录失效", "登录过期", "重新登录", "授权过期", "无权限", "未授权", "无权访问", "token失效", "token expired", "unauthorized", "其他手表设备登录", "其他设备登录", "已在其他手表"]) { self = .authorization }
            else if contains(["参数错误", "参数异常", "参数不正确", "无效参数", "invalid parameter"]) { self = .parameters }
            else if contains(["车辆离线", "车辆不在线", "vehicle offline"]) { self = .offline }
            else if contains(["暂无车况数据", "暂无车辆数据", "暂无车况", "no vehicle data", "no telemetry data"]) { self = .noVehicleData }
            else if contains(["处理中", "尚未就绪", "结果未返回", "等待车辆", "not ready", "pending"]) { self = .waiting }
            else { self = .unrecognized }
        }
    }
    public enum TelemetryLayer: String, Sendable { case envelope = "外层", payload = "数据层" }
    public let telemetryHint: TelemetryHint?
    public let telemetryLayer: TelemetryLayer?
    /// 服务端返回的原始说明文本（已截断、已过滤控制字符）。
    /// 仅用于把 code 未知时的排查从“猜”变成“看”，不含 token/密钥。
    public let serverText: String?
    public init(stage: String, category: String, round: Int? = nil,
                telemetryHint: TelemetryHint? = nil, telemetryLayer: TelemetryLayer? = nil,
                serverText: String? = nil) {
        self.stage = stage; self.category = category; self.round = round
        self.telemetryHint = telemetryHint; self.telemetryLayer = telemetryLayer
        self.serverText = serverText
    }
    /// Cloud 9001 means a newer watch login superseded this credential.
    public var isCloudSessionSuperseded: Bool { category == "business:9001" }
    /// Some cloud operations recover the business code from a string payload.
    public var isCloudSessionUnavailable: Bool {
        isCloudSessionSuperseded || category == "authorization" || category == "cloudSessionSuperseded"
    }
    /// 从响应里抽取可直接展示的服务端说明，去掉控制字符并限制长度。
    public static func diagnosisText(_ response: OfficialCloudObject) -> String? {
        let keys = ["message", "msg", "errorMessage", "errorMsg", "errorCode", "detail", "desc"]
        let parts = keys.compactMap { key -> String? in
            guard let value = response[key]?.scalarString else { return nil }
            let cleaned = value.unicodeScalars
                .filter { $0.value >= 0x20 && $0.value != 0x7F }
                .map(String.init).joined()
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return cleaned.isEmpty ? nil : String(cleaned.prefix(200))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " / ")
    }
    public static func sanitized(_ error: Error, stage: String, round: Int? = nil) -> Self {
        let category: String
        if error is CancellationError { category = "cancelled" }
        else if let error = error as? OfficialCloudError {
            switch error {
            case .business(let code, _):
                // 诊断事件只保留稳定业务码；原始 message 可能包含账户、车辆或服务端内部信息。
                category = "business:\(String(code.prefix(48)))"
            case .httpStatus(let value): category = "http:\(value)"
            case .persistence(let value): category = "keychain:\(value)"
            default:
                let description = String(describing: error)
                category = description.split(separator: "(", maxSplits: 1, omittingEmptySubsequences: true)
                    .first.map(String.init) ?? "operationFailed"
            }
        } else if let error = error as? URLError { category = "transport:\(error.code.rawValue)" }
        else { category = "operationFailed" }
        return Self(stage: stage, category: category, round: round)
    }
}

/// Actual local description, independent of the Android watchOs protocol literal.
public struct OfficialCloudDevice: Codable, Sendable, Equatable {
    public var model: String
    public var brand: String
    public var name: String
    public var systemName: String
    public var systemVersion: String
    public init(model: String, brand: String, name: String, systemName: String, systemVersion: String) {
        self.model = model; self.brand = brand; self.name = name
        self.systemName = systemName; self.systemVersion = systemVersion
    }
    #if canImport(UIKit)
    @MainActor public static func current() -> Self {
        let device = UIDevice.current
        var hardware = utsname()
        uname(&hardware)
        let machineByteCount = MemoryLayout.size(ofValue: hardware.machine)
        let model = withUnsafePointer(to: &hardware.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: machineByteCount) {
                String(cString: $0)
            }
        }
        return Self(model: model, brand: "Apple", name: device.name,
                    systemName: device.systemName, systemVersion: device.systemVersion)
    }
    #endif
}

public struct OfficialCloudVehicle: Codable, Sendable, Equatable {
    public var vin: String
    public var autoType: String
    public var energyType: String
    public var tboxVersion: String
    public var airType: String
    public var plate: String
    public var model: String
    public var alias: String
    public init(vin: String = "", autoType: String = "", energyType: String = "0",
                tboxVersion: String = "1", airType: String = "", plate: String = "",
                model: String = "", alias: String = "") {
        self.vin = vin; self.autoType = autoType; self.energyType = energyType
        self.tboxVersion = tboxVersion; self.airType = airType
        self.plate = plate; self.model = model; self.alias = alias
    }
}

/// Cloud credentials never double as BLE password/DK. All token fields preserve their original text.
public struct OfficialAuthorizationSession: Codable, Sendable, Equatable {
    public let id: UUID
    public let watchImei: String
    public let device: OfficialCloudDevice
    public var signToken: String?
    public var encryToken: String?
    public var appChannel: String?
    public var userType: String?
    public var identifier: String?
    public var identifierType: String?
    public var objective: String?
    public var vehicleBrand: String?
    public var appVersion: String
    public var softType: String
    public var terminalType: String?
    public var cloudPassWord: String?
    public var support: String?
    public var timeBaseMilliseconds: Int64
    public var vehicle: OfficialCloudVehicle
    public init(id: UUID = UUID(), watchImei: String, device: OfficialCloudDevice) throws {
        guard try OfficialCloudCrypto.decodeBase64(watchImei).count == 32,
              watchImei == (try OfficialCloudCrypto.decodeBase64(watchImei)).base64EncodedString() else {
            throw OfficialCloudError.invalidField("watchImei32bytesBase64")
        }
        self.id = id; self.watchImei = watchImei; self.device = device
        self.appVersion = "470"; self.softType = "0"; self.timeBaseMilliseconds = 0
        self.vehicle = OfficialCloudVehicle()
    }
    public static func new(device: OfficialCloudDevice) throws -> Self {
        try Self(watchImei: OfficialCloudCrypto.randomBytes(count: 32).base64EncodedString(), device: device)
    }
    public var isTokenReady: Bool { !(signToken ?? "").isEmpty && !(encryToken ?? "").isEmpty }
    public var resolvedVIN: String {
        let objective = (objective ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return objective.isEmpty ? vehicle.vin.trimmingCharacters(in: .whitespacesAndNewlines) : objective
    }
    /// Includes account identity; two accounts for one VIN never share material records.
    public var vehicleAssociation: OfficialCloudVehicleAssociation? {
        let vin = resolvedVIN
        guard !vin.isEmpty else { return nil }
        return OfficialCloudVehicleAssociation(vin: vin, identifier: identifier ?? "", vehicleBrand: vehicleBrand ?? "")
    }
    public func validate() throws {
        _ = try Self(id: id, watchImei: watchImei, device: device)
        if let token = encryToken, !token.isEmpty { _ = try OfficialCloudCrypto.key32(token) }
    }
}

public struct OfficialCloudVehicleAssociation: Codable, Sendable, Equatable {
    public let vin: String
    public let identifier: String
    public let vehicleBrand: String
    public init(vin: String, identifier: String, vehicleBrand: String) {
        self.vin = vin; self.identifier = identifier; self.vehicleBrand = vehicleBrand
    }
}

public enum OfficialBleFamily: String, Codable, Sendable { case dk, legacy }

/// Staged cloud material only. No bridge to existing DK storage/counters is invoked automatically.
public struct BleCredentialSet: Codable, Sendable, Equatable {
    public let authorizationID: UUID
    public let association: OfficialCloudVehicleAssociation
    public let watchImei: String
    public let family: OfficialBleFamily
    public let dk: String?
    public let legacyBluetoothPassword: String?
    public let authBluetoothProtocol: String?
    public let authBluetoothProtocolState: String
    public let keyNumber: Int64?
    public let cloudBluetoothMAC: String?
    public let ownerPhone: String?
    public let phoneCandidates: [String]
    public let obtainedAtMilliseconds: Int64
    /// Original CredentialManager predicate, separate from the material family branch.
    public var credentialManagerNewMode: Bool {
        authBluetoothProtocol == "1" && authBluetoothProtocolState == "1" && !(dk ?? "").isEmpty
    }
    public var effectiveSavedProtocol: String? {
        if let value = authBluetoothProtocol, !value.isEmpty { return value }
        if !(dk ?? "").isEmpty { return "1" }
        if !(legacyBluetoothPassword ?? "").isEmpty { return "0" }
        return nil
    }
    public var hasUsableMaterial: Bool {
        family == .dk ? !(dk ?? "").isEmpty : !(legacyBluetoothPassword ?? "").isEmpty
    }
}

/// A cloud MAC is metadata, never a CoreBluetooth identifier. UI binds a locally discovered UUID explicitly.
public struct OfficialCloudPeripheralBinding: Codable, Sendable, Equatable {
    public let authorizationID: UUID
    public let association: OfficialCloudVehicleAssociation
    public let peripheralIdentifier: UUID
    public let cloudBluetoothMAC: String?
    public let boundAtMilliseconds: Int64
    public init(material: BleCredentialSet, peripheralIdentifier: UUID, boundAtMilliseconds: Int64) {
        self.authorizationID = material.authorizationID; self.association = material.association
        self.peripheralIdentifier = peripheralIdentifier; self.cloudBluetoothMAC = material.cloudBluetoothMAC
        self.boundAtMilliseconds = boundAtMilliseconds
    }
}

public struct OfficialQRCode: Sendable, Equatable {
    public let uuid: String
    public let text: String
    public let round: Int
    public let expiresAtMilliseconds: Int64
    public init(uuid: String, round: Int, expiresAtMilliseconds: Int64) throws {
        guard !uuid.isEmpty, uuid.utf8.count <= 4096,
              !uuid.unicodeScalars.contains(where: { $0.value < 0x20 }) else { throw OfficialCloudError.missingUUID }
        self.uuid = uuid; self.text = "watchQRCode://yangwang=SEC_PRE" + uuid
        self.round = round; self.expiresAtMilliseconds = expiresAtMilliseconds
    }
}

public struct OfficialCloudMaterialReport: Sendable {
    public let session: OfficialAuthorizationSession
    public let credentials: BleCredentialSet?
    public let issues: [OfficialCloudIssue]
}

public enum OfficialQRAuthEvent: Sendable {
    case roundStarted(Int)
    case qrReady(OfficialQRCode)
    case status(round: Int, rawCodeStatus: String?, rawAppChannel: String?, rawKeys: [String])
    case tokenReady(OfficialAuthorizationSession)
    case materialReady(BleCredentialSet)
    case materialUnavailable(OfficialCloudMaterialReport)
    case issue(OfficialCloudIssue)
    case cancelled
}

/// Only the 14 entries in WatchCloud.<clinit>, phone-cloud-disassembly:6102.
public enum OfficialCloudAction: String, CaseIterable, Sendable, Codable {
    case lock, unlock, acOn = "ac_on", acOff = "ac_off", off, flash, find, windows
    case airVent = "air_vent", start, trunkOpen = "trunk_open", trunkClose = "trunk_close"
    case bookingAir = "booking_air", bookingAirUppercase = "BOOKINGAIR"
    public var commandType: String {
        switch self {
        case .lock: return "LOCKDOOR"
        case .unlock: return "OPENDOOR"
        case .acOn: return "OPENAIR"
        case .acOff, .off: return "CLOSEAIR"
        case .flash: return "FLASHLIGHTNOWHISTLE"
        case .find: return "FINDCAR"
        case .windows: return "CLOSEWINDOW"
        case .airVent: return "DOWNWINDOW"
        case .start: return "RUNENGINENODRIVE"
        case .trunkOpen: return "OPENTRUNK"
        case .trunkClose: return "CLOSETRUNK"
        case .bookingAir, .bookingAirUppercase: return "BOOKINGAIR"
        }
    }
}

public enum OfficialCloudReceiptState: String, Codable, Sendable {
    case acceptedWithoutReceipt, confirmedByProtocol, failedByProtocol, pollingExhausted
    case deliveryUnknown, pollingInterrupted, cancelled
}
public enum OfficialCloudPhysicalActionState: String, Codable, Sendable { case notObserved }

public struct OfficialCloudCommandResult: Codable, Sendable, Equatable {
    public let operationID: UUID
    public let authorizationID: UUID
    public let association: OfficialCloudVehicleAssociation
    public let action: OfficialCloudAction
    public let requestSerial: String
    public let receiptUUID: String?
    public var protocolState: OfficialCloudReceiptState
    public let physicalState: OfficialCloudPhysicalActionState
    public var polls: Int
    public var rawReceipt: String?
    public var issue: OfficialCloudIssueRecord?
    public let startedAtMilliseconds: Int64
}
public struct OfficialCloudIssueRecord: Codable, Sendable, Equatable {
    public let stage: String
    public let category: String
    public init(_ issue: OfficialCloudIssue) { stage = issue.stage; category = issue.category }
}

public struct OfficialCloudBrief: Sendable, Equatable {
    public let association: OfficialCloudVehicleAssociation
    public let requestSerial: String
    public let snapshotTimeSeconds: Int64
    /// Android reads the vehicle telemetry fields directly from the decrypted result object.
    public let vehicle: OfficialCloudObject
    public let hvac: OfficialCloudObject?
    public let receivedAtMilliseconds: Int64
}

public struct OfficialCloudTelemetry: Sendable, Equatable, Codable {
    public let snapshotTimeSeconds: Int64
    public let elecPercent: Double?
    public let evEnduranceKm: Double?
    public let oilPercent: Double?
    public let oilEnduranceKm: Double?
    public let totalMileageKm: Double?
    public let hybridMileageKm: Double?
    public let engineOn: Bool?
    public let locked: Bool?
    public let windowsOpen: Int?
    public let doorOpen: Int?
    public let charging: Bool?
    public let consumption: String?
    public let insideTempC: Double?
    public let outsideTempC: Double?
    public let insideHumidity: Double?
    public let tyreLf: Double?
    public let tyreRf: Double?
    public let tyreLb: Double?
    public let tyreRb: Double?
    public let tyreLfT: Double?
    public let tyreRfT: Double?
    public let tyreLbT: Double?
    public let tyreRbT: Double?
    public let lampAbs: Int?
    public let lampEps: Int?
    public let lampEsp: Int?
    public let lampSrs: Int?
    public let lampSvs: Int?
    public let warnings: [String]?
    public let receivedAtMilliseconds: Int64

    /// Android's first realtime result can be a zero-filled placeholder with time=0.
    /// It may contain engineStatus=0, tyres 0 and HEV mileage, while battery/fuel/range/mileage are all 0.
    public var isZeroPlaceholder: Bool {
        guard snapshotTimeSeconds == 0 else { return false }
        return (elecPercent ?? 0) <= 0
            && (evEnduranceKm ?? 0) <= 0
            && (oilPercent ?? 0) <= 0
            && (oilEnduranceKm ?? 0) <= 0
            && (totalMileageKm ?? 0) <= 0
    }

    var hasMeasurements: Bool {
        elecPercent != nil || evEnduranceKm != nil || oilPercent != nil || oilEnduranceKm != nil
            || totalMileageKm != nil || hybridMileageKm != nil
            || engineOn != nil || locked != nil || windowsOpen != nil || doorOpen != nil
            || charging != nil || consumption != nil || insideTempC != nil || outsideTempC != nil
            || insideHumidity != nil || tyreLf != nil || tyreRf != nil || tyreLb != nil || tyreRb != nil
            || tyreLfT != nil || tyreRfT != nil || tyreLbT != nil || tyreRbT != nil
            || lampAbs != nil || lampEps != nil || lampEsp != nil || lampSrs != nil || lampSvs != nil
            || warnings != nil
    }

    public init(snapshotTimeSeconds: Int64, elecPercent: Double?, evEnduranceKm: Double?,
                oilPercent: Double?, oilEnduranceKm: Double?, totalMileageKm: Double?,
                hybridMileageKm: Double?, receivedAtMilliseconds: Int64,
                engineOn: Bool? = nil, locked: Bool? = nil, windowsOpen: Int? = nil,
                doorOpen: Int? = nil, charging: Bool? = nil, consumption: String? = nil,
                insideTempC: Double? = nil, outsideTempC: Double? = nil, insideHumidity: Double? = nil,
                tyreLf: Double? = nil, tyreRf: Double? = nil, tyreLb: Double? = nil, tyreRb: Double? = nil,
                tyreLfT: Double? = nil, tyreRfT: Double? = nil, tyreLbT: Double? = nil, tyreRbT: Double? = nil,
                lampAbs: Int? = nil, lampEps: Int? = nil, lampEsp: Int? = nil,
                lampSrs: Int? = nil, lampSvs: Int? = nil, warnings: [String]? = nil) {
        self.snapshotTimeSeconds = snapshotTimeSeconds
        self.elecPercent = elecPercent
        self.evEnduranceKm = evEnduranceKm
        self.oilPercent = oilPercent
        self.oilEnduranceKm = oilEnduranceKm
        self.totalMileageKm = totalMileageKm
        self.hybridMileageKm = hybridMileageKm
        self.engineOn = engineOn
        self.locked = locked
        self.windowsOpen = windowsOpen
        self.doorOpen = doorOpen
        self.charging = charging
        self.consumption = consumption
        self.insideTempC = insideTempC
        self.outsideTempC = outsideTempC
        self.insideHumidity = insideHumidity
        self.tyreLf = tyreLf
        self.tyreRf = tyreRf
        self.tyreLb = tyreLb
        self.tyreRb = tyreRb
        self.tyreLfT = tyreLfT
        self.tyreRfT = tyreRfT
        self.tyreLbT = tyreLbT
        self.tyreRbT = tyreRbT
        self.lampAbs = lampAbs
        self.lampEps = lampEps
        self.lampEsp = lampEsp
        self.lampSrs = lampSrs
        self.lampSvs = lampSvs
        self.warnings = warnings
        self.receivedAtMilliseconds = receivedAtMilliseconds
    }

    public func merged(with supplemental: OfficialCloudTelemetry) -> OfficialCloudTelemetry {
        func quantity(_ primary: Double?, _ detail: Double?) -> Double? {
            if let primary, primary > 0 { return primary }
            if let detail, detail > 0 { return detail }
            return primary ?? detail
        }
        return OfficialCloudTelemetry(snapshotTimeSeconds: snapshotTimeSeconds > 0 ? snapshotTimeSeconds : supplemental.snapshotTimeSeconds,
            elecPercent: quantity(elecPercent, supplemental.elecPercent),
            evEnduranceKm: quantity(evEnduranceKm, supplemental.evEnduranceKm),
            oilPercent: quantity(oilPercent, supplemental.oilPercent),
            oilEnduranceKm: quantity(oilEnduranceKm, supplemental.oilEnduranceKm),
            totalMileageKm: quantity(totalMileageKm, supplemental.totalMileageKm),
            hybridMileageKm: quantity(hybridMileageKm, supplemental.hybridMileageKm),
            receivedAtMilliseconds: max(receivedAtMilliseconds, supplemental.receivedAtMilliseconds),
            engineOn: engineOn ?? supplemental.engineOn, locked: locked ?? supplemental.locked,
            windowsOpen: windowsOpen ?? supplemental.windowsOpen, doorOpen: doorOpen ?? supplemental.doorOpen,
            charging: charging ?? supplemental.charging, consumption: consumption ?? supplemental.consumption,
            insideTempC: insideTempC ?? supplemental.insideTempC, outsideTempC: outsideTempC ?? supplemental.outsideTempC,
            insideHumidity: insideHumidity ?? supplemental.insideHumidity,
            tyreLf: tyreLf ?? supplemental.tyreLf, tyreRf: tyreRf ?? supplemental.tyreRf,
            tyreLb: tyreLb ?? supplemental.tyreLb, tyreRb: tyreRb ?? supplemental.tyreRb,
            tyreLfT: tyreLfT ?? supplemental.tyreLfT, tyreRfT: tyreRfT ?? supplemental.tyreRfT,
            tyreLbT: tyreLbT ?? supplemental.tyreLbT, tyreRbT: tyreRbT ?? supplemental.tyreRbT,
            lampAbs: lampAbs ?? supplemental.lampAbs, lampEps: lampEps ?? supplemental.lampEps,
            lampEsp: lampEsp ?? supplemental.lampEsp, lampSrs: lampSrs ?? supplemental.lampSrs,
            lampSvs: lampSvs ?? supplemental.lampSvs,
            warnings: (warnings ?? []) + (supplemental.warnings ?? []).filter { !(warnings ?? []).contains($0) })
    }

    private enum CodingKeys: String, CodingKey {
        case snapshotTimeSeconds, elecPercent, evEnduranceKm, oilPercent, oilEnduranceKm
        case totalMileageKm, hybridMileageKm, receivedAtMilliseconds
        case engineOn, locked, windowsOpen, doorOpen, charging, consumption
        case insideTempC, outsideTempC, insideHumidity
        case tyreLf, tyreRf, tyreLb, tyreRb, tyreLfT, tyreRfT, tyreLbT, tyreRbT
        case lampAbs, lampEps, lampEsp, lampSrs, lampSvs, warnings
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        snapshotTimeSeconds = try c.decodeIfPresent(Int64.self, forKey: .snapshotTimeSeconds) ?? 0
        elecPercent = try c.decodeIfPresent(Double.self, forKey: .elecPercent)
        evEnduranceKm = try c.decodeIfPresent(Double.self, forKey: .evEnduranceKm)
        oilPercent = try c.decodeIfPresent(Double.self, forKey: .oilPercent)
        oilEnduranceKm = try c.decodeIfPresent(Double.self, forKey: .oilEnduranceKm)
        totalMileageKm = try c.decodeIfPresent(Double.self, forKey: .totalMileageKm)
        hybridMileageKm = try c.decodeIfPresent(Double.self, forKey: .hybridMileageKm)
        engineOn = try c.decodeIfPresent(Bool.self, forKey: .engineOn)
        locked = try c.decodeIfPresent(Bool.self, forKey: .locked)
        windowsOpen = try c.decodeIfPresent(Int.self, forKey: .windowsOpen)
        doorOpen = try c.decodeIfPresent(Int.self, forKey: .doorOpen)
        charging = try c.decodeIfPresent(Bool.self, forKey: .charging)
        consumption = try c.decodeIfPresent(String.self, forKey: .consumption)
        insideTempC = try c.decodeIfPresent(Double.self, forKey: .insideTempC)
        outsideTempC = try c.decodeIfPresent(Double.self, forKey: .outsideTempC)
        insideHumidity = try c.decodeIfPresent(Double.self, forKey: .insideHumidity)
        tyreLf = try c.decodeIfPresent(Double.self, forKey: .tyreLf)
        tyreRf = try c.decodeIfPresent(Double.self, forKey: .tyreRf)
        tyreLb = try c.decodeIfPresent(Double.self, forKey: .tyreLb)
        tyreRb = try c.decodeIfPresent(Double.self, forKey: .tyreRb)
        tyreLfT = try c.decodeIfPresent(Double.self, forKey: .tyreLfT)
        tyreRfT = try c.decodeIfPresent(Double.self, forKey: .tyreRfT)
        tyreLbT = try c.decodeIfPresent(Double.self, forKey: .tyreLbT)
        tyreRbT = try c.decodeIfPresent(Double.self, forKey: .tyreRbT)
        lampAbs = try c.decodeIfPresent(Int.self, forKey: .lampAbs)
        lampEps = try c.decodeIfPresent(Int.self, forKey: .lampEps)
        lampEsp = try c.decodeIfPresent(Int.self, forKey: .lampEsp)
        lampSrs = try c.decodeIfPresent(Int.self, forKey: .lampSrs)
        lampSvs = try c.decodeIfPresent(Int.self, forKey: .lampSvs)
        warnings = try c.decodeIfPresent([String].self, forKey: .warnings)
        receivedAtMilliseconds = try c.decodeIfPresent(Int64.self, forKey: .receivedAtMilliseconds) ?? 0
    }
}
