import Foundation
#if canImport(Security)
import Security
#endif

enum HeadUnitPairingError: LocalizedError {
    case invalidJSON, oversized, invalid(String), storage(Int32), missingSecret
    var errorDescription: String? {
        switch self {
        case .invalidJSON: return "配对内容须为单一严格 UTF-8 JSON 对象（无重复字段）"
        case .oversized: return "配对 JSON 超过 2900 字节"
        case .invalid(let field): return "配对字段错误：\(field)"
        case .storage(let code): return "配对凭据存储错误（Keychain \(code)）"
        case .missingSecret: return "配对密码未在本机 Keychain 中找到，请重新导入"
        }
    }
}

/// Shared by import and command-result parsing. Reject duplicate keys before decoding:
/// JSONDecoder alone accepts ambiguous objects containing the same key twice.
enum HeadUnitJSON {
    static func object(_ data: Data, maximumBytes: Int) throws -> [String: JSONValue] {
        guard !data.isEmpty, data.count <= maximumBytes, String(data: data, encoding: .utf8) != nil else { throw HeadUnitPairingError.invalidJSON }
        var validator = Validator(bytes: Array(data))
        try validator.document()
        guard let object = try? JSONDecoder().decode([String: JSONValue].self, from: data) else { throw HeadUnitPairingError.invalidJSON }
        return object
    }

    private struct Validator {
        let bytes: [UInt8]
        var index = 0
        mutating func whitespace() { while index < bytes.count, [9, 10, 13, 32].contains(bytes[index]) { index += 1 } }
        mutating func take(_ byte: UInt8) -> Bool {
            whitespace()
            guard index < bytes.count, bytes[index] == byte else { return false }
            index += 1
            return true
        }
        mutating func document() throws {
            whitespace()
            guard index < bytes.count, bytes[index] == 123 else { throw HeadUnitPairingError.invalidJSON }
            try value(depth: 0)
            whitespace()
            guard index == bytes.count else { throw HeadUnitPairingError.invalidJSON }
        }
        mutating func string() throws -> String {
            whitespace()
            let start = index
            guard index < bytes.count, bytes[index] == 34 else { throw HeadUnitPairingError.invalidJSON }
            index += 1
            while index < bytes.count {
                let byte = bytes[index]
                index += 1
                if byte == 34 {
                    guard let result = try? JSONDecoder().decode(String.self, from: Data(bytes[start..<index])) else { throw HeadUnitPairingError.invalidJSON }
                    return result
                }
                if byte == 92 { guard index < bytes.count else { throw HeadUnitPairingError.invalidJSON }; index += 1 }
                else if byte < 32 { throw HeadUnitPairingError.invalidJSON }
            }
            throw HeadUnitPairingError.invalidJSON
        }
        mutating func value(depth: Int) throws {
            whitespace()
            guard depth < 32, index < bytes.count else { throw HeadUnitPairingError.invalidJSON }
            switch bytes[index] {
            case 123:
                index += 1
                var keys = Set<String>()
                if take(125) { return }
                repeat {
                    let key = try string()
                    guard keys.insert(key).inserted, take(58) else { throw HeadUnitPairingError.invalidJSON }
                    try value(depth: depth + 1)
                    if take(125) { return }
                    guard take(44) else { throw HeadUnitPairingError.invalidJSON }
                } while true
            case 91:
                index += 1
                if take(93) { return }
                repeat {
                    try value(depth: depth + 1)
                    if take(93) { return }
                    guard take(44) else { throw HeadUnitPairingError.invalidJSON }
                } while true
            case 34: _ = try string()
            case 116: try literal("true")
            case 102: try literal("false")
            case 110: try literal("null")
            default:
                let start = index
                while index < bytes.count, (48...57).contains(bytes[index]) || [43, 45, 46, 69, 101].contains(bytes[index]) { index += 1 }
                let token = String(decoding: bytes[start..<index], as: UTF8.self)
                guard token.range(of: "^-?(0|[1-9][0-9]*)(\\.[0-9]+)?([eE][+-]?[0-9]+)?$", options: .regularExpression) != nil else { throw HeadUnitPairingError.invalidJSON }
            }
        }
        mutating func literal(_ text: String) throws {
            let literal = Array(text.utf8)
            guard index + literal.count <= bytes.count, Array(bytes[index..<(index + literal.count)]) == literal else { throw HeadUnitPairingError.invalidJSON }
            index += literal.count
        }
    }
}

struct HeadUnitPairing: Equatable, CustomStringConvertible {
    static let schema = "vehiclebridge/pairing/1"
    static let maximumBytes = 2900
    let vehicleId: String
    let displayName: String
    let headUnitAddress: String
    let phoneAddress: String
    let stateTopic: String
    let commandTopic: String
    let responseTopic: String
    let username: String
    let password: String

    /// Includes all routing fields, never the secret. Used to isolate late replies.
    var routingIdentity: String { [vehicleId, phoneAddress, stateTopic, commandTopic, responseTopic].joined(separator: "\u{0}") }
    var description: String { "HeadUnitPairing(vehicleId: \(vehicleId), phoneAddress: \(displayAddress(phoneAddress)), password: <hidden>)" }

    func displayAddress(_ value: String) -> String {
        let display = MQTTWire.displayAddress(value)
        return password.isEmpty ? display : display.replacingOccurrences(of: password, with: "••••")
    }

    static func parse(_ text: String) throws -> Self { try parse(Data(text.utf8)) }
    static func parse(_ data: Data) throws -> Self {
        guard data.count <= maximumBytes else { throw HeadUnitPairingError.oversized }
        let object = try HeadUnitJSON.object(data, maximumBytes: maximumBytes)
        return try validated(object)
    }
    /// Reloading normalized metadata is not a second QR import: adding defaults or
    /// JSON escaping can exceed the original 2900-byte presentation budget.
    fileprivate static func validated(_ object: [String: JSONValue]) throws -> Self {
        guard Set(object.keys).isSubset(of: ["schema", "vehicleId", "displayName", "mqtt"]), object["schema"]?.string == schema else { throw HeadUnitPairingError.invalid("schema 或未识别字段") }
        let id = try requiredString(object, "vehicleId")
        try validateVehicleId(id)
        let suppliedName = try optionalString(object, "displayName")
        let name = suppliedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? id : suppliedName
        guard MQTTWire.validString(name), name.utf8.count <= 65535 else { throw HeadUnitPairingError.invalid("displayName") }
        guard case .object(let mqtt)? = object["mqtt"], Set(mqtt.keys).isSubset(of: ["headUnitAddress", "phoneAddress", "fromHeadUnitTopic", "toHeadUnitTopic", "responseTopic", "username", "password"]) else { throw HeadUnitPairingError.invalid("mqtt 须为对象且仅使用合同字段") }
        let head = try requiredString(mqtt, "headUnitAddress")
        try validateAddress(head, allowedSchemes: ["mqtt", "mqtts"])
        let suppliedPhone = try optionalString(mqtt, "phoneAddress")
        let phone: String
        if suppliedPhone.isEmpty {
            guard URLComponents(string: head)?.scheme?.lowercased() == "mqtts" else { throw HeadUnitPairingError.invalid("mqtt 车机入口需明确 phoneAddress 的 mqtts/wss 入口") }
            phone = head
        } else { phone = suppliedPhone }
        try validateAddress(phone, allowedSchemes: ["mqtts", "wss"])
        let state = try requiredString(mqtt, "fromHeadUnitTopic")
        let command = try requiredString(mqtt, "toHeadUnitTopic")
        let response = try requiredString(mqtt, "responseTopic")
        for topic in [state, command, response] { try validateConcreteTopic(topic) }
        guard Set([state, command, response]).count == 3 else { throw HeadUnitPairingError.invalid("三个 Topic 须各不相同") }
        let username = try optionalString(mqtt, "username")
        let password = try optionalString(mqtt, "password")
        // Password is MQTT's length-prefixed binary field; username uses MQTT UTF-8 rules.
        do { _ = try MQTTWire.connect(clientId: "pairing-validation", username: username, password: password) }
        catch { throw HeadUnitPairingError.invalid("username/password 的 MQTT 编码或长度") }
        return Self(vehicleId: id, displayName: name, headUnitAddress: head, phoneAddress: phone, stateTopic: state, commandTopic: command, responseTopic: response, username: username, password: password)
    }

    static func validateVehicleId(_ value: String) throws {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !value.contains("/"), !value.contains("+"), !value.contains("#"), MQTTWire.validString(value), value.utf8.count <= 65535 else { throw HeadUnitPairingError.invalid("vehicleId 须为非空单一 Topic 层级") }
    }
    static func validateConcreteTopic(_ value: String) throws {
        guard !value.isEmpty, !value.contains("+"), !value.contains("#"), MQTTWire.validString(value), value.utf8.count <= 65535 else { throw HeadUnitPairingError.invalid("Topic 须为非空具体主题，UTF-8 最多 65535 字节") }
    }
    static func validateAddress(_ value: String, allowedSchemes: Set<String>) throws {
        do { try MQTTWire.validateAddress(value, allowedSchemes: allowedSchemes) }
        catch { throw HeadUnitPairingError.invalid("Broker URL 协议、主机、端口、内嵌账号、片段或路径") }
    }
    private static func requiredString(_ object: [String: JSONValue], _ key: String) throws -> String {
        guard let value = object[key]?.string, !value.isEmpty else { throw HeadUnitPairingError.invalid(key) }
        return value
    }
    private static func optionalString(_ object: [String: JSONValue], _ key: String) throws -> String {
        guard let supplied = object[key] else { return "" }
        guard let value = supplied.string else { throw HeadUnitPairingError.invalid(key + " 须为字符串") }
        return value
    }
}

/// Non-sensitive routing metadata only. Passwords and original QR JSON are never
/// encoded into UserDefaults. A new Keychain account makes replacement transactional.
final class HeadUnitPairingStore {
    private struct Metadata: Codable {
        let vehicleId: String, displayName: String, headUnitAddress: String, phoneAddress: String
        let stateTopic: String, commandTopic: String, responseTopic: String, username: String, secretAccount: String
    }
    private let defaults: UserDefaults
    private let metadataKey = "vehiclebridge.headunit.pairing.metadata.v1"
    private let service = "com.vehiclebridge.headunit.mqtt.password.v1"
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func save(_ pairing: HeadUnitPairing) throws {
        let previous = metadata()
        let account = UUID().uuidString
        let next = Metadata(vehicleId: pairing.vehicleId, displayName: pairing.displayName, headUnitAddress: pairing.headUnitAddress, phoneAddress: pairing.phoneAddress, stateTopic: pairing.stateTopic, commandTopic: pairing.commandTopic, responseTopic: pairing.responseTopic, username: pairing.username, secretAccount: account)
        let encoded = try JSONEncoder().encode(next)
        try saveSecret(pairing.password, account: account)
        defaults.set(encoded, forKey: metadataKey)
        if let previous { deleteSecret(account: previous.secretAccount) }
    }
    func load() throws -> HeadUnitPairing? {
        guard let metadata = metadata() else { return nil }
        let secret = try loadSecret(account: metadata.secretAccount)
        let mqtt: [String: JSONValue] = ["headUnitAddress": .string(metadata.headUnitAddress), "phoneAddress": .string(metadata.phoneAddress), "fromHeadUnitTopic": .string(metadata.stateTopic), "toHeadUnitTopic": .string(metadata.commandTopic), "responseTopic": .string(metadata.responseTopic), "username": .string(metadata.username), "password": .string(secret)]
        let object: [String: JSONValue] = ["schema": .string(HeadUnitPairing.schema), "vehicleId": .string(metadata.vehicleId), "displayName": .string(metadata.displayName), "mqtt": .object(mqtt)]
        return try HeadUnitPairing.validated(object)
    }
    func remove() {
        if let previous = metadata() { deleteSecret(account: previous.secretAccount) }
        defaults.removeObject(forKey: metadataKey)
    }
    private func metadata() -> Metadata? {
        guard let data = defaults.data(forKey: metadataKey) else { return nil }
        return try? JSONDecoder().decode(Metadata.self, from: data)
    }
    private func saveSecret(_ value: String, account: String) throws {
        #if canImport(Security)
        let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account, kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly, kSecAttrSynchronizable as String: false, kSecValueData as String: Data(value.utf8)]
        let result = SecItemAdd(item as CFDictionary, nil)
        guard result == errSecSuccess else { throw HeadUnitPairingError.storage(result) }
        #else
        throw HeadUnitPairingError.storage(-4)
        #endif
    }
    private func loadSecret(account: String) throws -> String {
        #if canImport(Security)
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        let result = SecItemCopyMatching(query as CFDictionary, &item)
        guard result != errSecItemNotFound else { throw HeadUnitPairingError.missingSecret }
        guard result == errSecSuccess else { throw HeadUnitPairingError.storage(result) }
        guard let data = item as? Data, let secret = String(data: data, encoding: .utf8) else { throw HeadUnitPairingError.missingSecret }
        return secret
        #else
        throw HeadUnitPairingError.storage(-4)
        #endif
    }
    private func deleteSecret(account: String) {
        #if canImport(Security)
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        SecItemDelete(query as CFDictionary)
        #endif
    }
}

struct HeadUnitSnapshotCommand: Encodable, Equatable {
    let schema = "vehiclebridge/command/1"
    let vehicleId: String
    let requestId: String
    let action = "snapshot"
    let issuedAt: Int64
    let expiresAt: Int64

    static func make(vehicleId: String, now: Date = Date(), requestId: UUID = UUID()) throws -> Self {
        try HeadUnitPairing.validateVehicleId(vehicleId)
        let milliseconds = now.timeIntervalSince1970 * 1000
        guard milliseconds.isFinite, milliseconds >= 0, milliseconds <= 253402300769999 else { throw HeadUnitPairingError.invalid("查询时间") }
        let issued = Int64(milliseconds.rounded(.down))
        return Self(vehicleId: vehicleId, requestId: requestId.uuidString.lowercased(), issuedAt: issued, expiresAt: issued + 30000)
    }
    func payload() throws -> Data {
        guard expiresAt > issuedAt, expiresAt - issuedAt <= 30000 else { throw HeadUnitPairingError.invalid("查询期限") }
        let data = try JSONEncoder().encode(self)
        guard data.count <= 4096 else { throw HeadUnitPairingError.invalid("查询超过 4096 字节") }
        return data
    }
}

enum HeadUnitReplyStatus: String, Equatable {
    case received, succeeded, failed, unsupported, expired
    var isTerminal: Bool { self != .received }
    var text: String {
        switch self {
        case .received: return "车机已验证并接收"
        case .succeeded: return "车机报告采样成功"
        case .failed: return "车机报告采样失败"
        case .unsupported: return "车机报告不支持"
        case .expired: return "车机报告请求过期"
        }
    }
}

struct HeadUnitSnapshotReply: Equatable {
    let vehicleId: String, requestId: String
    let timestamp: Int64
    let status: HeadUnitReplyStatus
    let snapshotSequence: Int64?
    let message: String

    static func isCandidate(_ data: Data) -> Bool {
        guard let object = try? JSONDecoder().decode([String: JSONValue].self, from: data), let schema = object["schema"]?.string else { return false }
        return schema.hasPrefix("vehiclebridge/command-result")
    }
    static func parse(_ data: Data) throws -> Self {
        let object = try HeadUnitJSON.object(data, maximumBytes: MQTTWire.maximumBodyLength)
        guard object["schema"]?.string == "vehiclebridge/command-result/1", object["action"]?.string == "snapshot",
              let id = object["vehicleId"]?.string, let request = object["requestId"]?.string,
              let uuid = UUID(uuidString: request), uuid.uuidString.lowercased() == request.lowercased(), request.utf8.count == 36,
              case .integer(let timestamp)? = object["timestamp"], timestamp >= 0, timestamp <= 253402300799999,
              let rawStatus = object["status"]?.string, let status = HeadUnitReplyStatus(rawValue: rawStatus) else { throw HeadUnitPairingError.invalid("command-result schema/action/vehicleId/requestId/timestamp/status") }
        try HeadUnitPairing.validateVehicleId(id)
        var sequence: Int64?
        if status == .succeeded {
            guard case .integer(let value)? = object["snapshotSequence"], value >= 0 else { throw HeadUnitPairingError.invalid("成功回执须引用 snapshotSequence") }
            sequence = value
        } else if object["snapshotSequence"] != nil { throw HeadUnitPairingError.invalid("snapshotSequence 仅用于 snapshot 成功终态") }
        let message: String
        if let supplied = object["message"] {
            guard let value = supplied.string else { throw HeadUnitPairingError.invalid("回执 message 须为字符串") }
            message = value
        } else { message = "" }
        return Self(vehicleId: id, requestId: uuid.uuidString.lowercased(), timestamp: timestamp, status: status, snapshotSequence: sequence, message: message)
    }
}

struct HeadUnitSnapshotEvidence: Identifiable, Equatable {
    var id: String { command.requestId }
    let command: HeadUnitSnapshotCommand
    let routingIdentity: String
    let stateTopic: String
    let responseTopic: String
    var localSentAt: Date?
    var packetId: UInt16?
    var brokerAcknowledgedAt: Date?
    var brokerNote = "等待 QoS 1 PUBACK"
    var reply: HeadUnitSnapshotReply?
    var replyReceivedAt: Date?
    var terminalReceivedAt: Date?
    var terminalArrivedExpired = false
    var snapshotReceivedAt: Date?
    var snapshotSource: String?
    var uncertainty = ""
    fileprivate var observations: [Int64: Observation] = [:]
    fileprivate struct Observation: Equatable { let receivedAt: Date; let source: String }

    var isAwaitingTerminal: Bool { reply?.status.isTerminal != true }
    var summary: String {
        if let reply, reply.status.isTerminal {
            if terminalArrivedExpired { return "结果待确认：期限后收到\(reply.status.text)" }
            if reply.status == .succeeded {
                return snapshotReceivedAt == nil ? "车机报告采样成功，等待对应 sequence 状态" : (snapshotSource == "demo" ? "查询链路已关联（demo 来源，非实车采样证明）" : "查询链路已关联（来源标签未证明车辆物理结果）")
            }
            return reply.status.text
        }
        if !uncertainty.isEmpty { return "结果待确认：\(uncertainty)" }
        return reply?.status.text ?? (localSentAt == nil ? "尚未发送" : "本机已发，等待车机终态")
    }
}

/// Pure production state machine, intentionally independent of SwiftUI/Timer/network.
/// A timeout never deletes the request or retries it; late replies can still correlate.
struct HeadUnitSnapshotTracker {
    private(set) var records: [HeadUnitSnapshotEvidence] = []
    var latest: HeadUnitSnapshotEvidence? { records.last }

    mutating func begin(_ command: HeadUnitSnapshotCommand, pairing: HeadUnitPairing) {
        records.append(HeadUnitSnapshotEvidence(command: command, routingIdentity: pairing.routingIdentity, stateTopic: pairing.stateTopic, responseTopic: pairing.responseTopic))
    }
    mutating func sent(requestId: String, packetId: UInt16, at: Date) {
        update(requestId) { $0.localSentAt = at; $0.packetId = packetId }
    }
    mutating func brokerAcknowledged(requestId: String, packetId: UInt16, at: Date) {
        update(requestId) { record in
            guard record.packetId == packetId, record.localSentAt != nil else { return }
            record.brokerAcknowledgedAt = at
            record.brokerNote = "Broker 已确认接收；不等于车机执行或物理结果"
        }
    }
    mutating func brokerUncertain(requestId: String, note: String) {
        update(requestId) { if $0.brokerAcknowledgedAt == nil { $0.brokerNote = note } }
    }
    mutating func markUncertain(requestId: String, note: String) {
        update(requestId) { if $0.isAwaitingTerminal { $0.uncertainty = note } }
    }
    mutating func disconnected(routingIdentity: String) {
        for index in records.indices where records[index].routingIdentity == routingIdentity && records[index].isAwaitingTerminal {
            records[index].uncertainty = "连接已断开；保留 requestId 等待后续关联，不自动重发"
        }
    }
    mutating func checkTimeouts(now: Date) {
        for index in records.indices {
            if let sent = records[index].localSentAt, records[index].isAwaitingTerminal, now.timeIntervalSince(sent) >= 8, records[index].uncertainty.isEmpty {
                records[index].uncertainty = "8 秒未收到车机终态；保留后续关联，不自动重发"
            }
        }
    }
    /// nil means accepted; a reason means ignored and leaves every request unchanged.
    mutating func receive(_ reply: HeadUnitSnapshotReply, topic: String, routingIdentity: String, retained: Bool, at: Date) -> String? {
        guard !retained else { return "retained 回执不作为本次查询确认" }
        guard let replyID = UUID(uuidString: reply.requestId), let index = records.firstIndex(where: { UUID(uuidString: $0.id) == replyID && $0.command.vehicleId == reply.vehicleId && $0.routingIdentity == routingIdentity && $0.responseTopic == topic && $0.localSentAt != nil }) else { return "回执 Topic、vehicleId 或 requestId 与已发送查询不匹配" }
        if let previous = records[index].reply, previous.status.isTerminal {
            return previous == reply ? "重复终态回执，已有证据保留" : "终态后收到冲突或降级回执，已有证据保留"
        }
        records[index].reply = reply
        records[index].replyReceivedAt = at
        if reply.status.isTerminal {
            records[index].terminalReceivedAt = at
            records[index].terminalArrivedExpired = at.timeIntervalSince1970 * 1000 > Double(records[index].command.expiresAt) || reply.timestamp > records[index].command.expiresAt || reply.timestamp < records[index].command.issuedAt - 5000
            records[index].uncertainty = ""
            if let sequence = reply.snapshotSequence, let observation = records[index].observations[sequence] {
                records[index].snapshotReceivedAt = observation.receivedAt
                records[index].snapshotSource = observation.source
            }
        }
        return nil
    }
    mutating func receive(_ state: VehicleState, topic: String, routingIdentity: String, at: Date) {
        guard !state.legacy, let sequence = state.sequence else { return }
        for index in records.indices where records[index].routingIdentity == routingIdentity && records[index].stateTopic == topic && records[index].command.vehicleId == state.vehicleId {
            guard let sent = records[index].localSentAt, at >= sent else { continue }
            records[index].observations[sequence] = .init(receivedAt: at, source: state.source)
            if records[index].reply?.snapshotSequence == sequence {
                records[index].snapshotReceivedAt = at
                records[index].snapshotSource = state.source
            }
            // Bound unsolicited sequence storage while retaining the requested sequence.
            if records[index].observations.count > 256, let oldest = records[index].observations.filter({ $0.key != records[index].reply?.snapshotSequence }).min(by: { $0.value.receivedAt < $1.value.receivedAt })?.key {
                records[index].observations.removeValue(forKey: oldest)
            }
        }
    }
    private mutating func update(_ requestId: String, operation: (inout HeadUnitSnapshotEvidence) -> Void) {
        guard let id = UUID(uuidString: requestId), let index = records.firstIndex(where: { UUID(uuidString: $0.id) == id }) else { return }
        operation(&records[index])
    }
}
