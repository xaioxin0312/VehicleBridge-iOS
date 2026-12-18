import Foundation
import Security

// The journal stores counters and transaction metadata, never dkey or BLE frames.
// Reserving consumes the explicit counter durably BEFORE a transport may write.
// A protocol ACK remains separate from a local physical review.
@MainActor
final class VehicleCommandJournal {
    enum JournalError: LocalizedError {
        case unavailable, malformed, missing, needsReview, exhausted, sessionUsed, mismatch
        var errorDescription: String? {
            switch self {
            case .unavailable: return "本机计数记录读写失败；发送保持锁定。"
            case .malformed: return "本机计数记录异常；发送保持锁定，保留原记录。"
            case .missing: return "尚无明确起始 counter；发送保持锁定。"
            case .needsReview: return "上次结果需现场核对；重连或重新导入钥匙不解除此记录。"
            case .exhausted: return "counter 已耗尽；保留记录并保持锁定。"
            case .sessionUsed: return "本认证会话已保留过一次手动指令；请结束会话并核对现场。"
            case .mismatch: return "事务、会话或确认时限不匹配；保留未知结果。"
            }
        }
    }

    struct Reservation: Equatable {
        let operationID: UUID
        let sessionID: UUID
        let command: UInt8
        let counter: UInt16
        let startedUptime: TimeInterval
        var deadline: TimeInterval { startedUptime + 8 }
    }
    // Legacy/KA commands use the same durable counter discipline as DK: a
    // consumed sequence is persisted with unknown-result recovery before write.
    // The record is keyed by the locally observed peer, not by a cloud MAC.
    private var legacyPeer: String?
    private(set) var legacyStatus = "尚未选择设备；Legacy 序号未加载。"
    private(set) var legacyNeedsReview = false
    private(set) var legacyReady = false
    private var legacyCached: UInt32?
    private struct Operation: Codable {
        var id: UUID
        var sessionID: UUID
        var command: UInt8
        var counter: UInt16
        var protocolAcknowledged: Bool
    }
    private struct Record: Codable {
        var version: Int = 1
        var peerIdentifier: UUID
        var nextCounter: UInt32
        var recoveryRequired: Bool = false
        var lastSessionID: UUID?
        var operation: Operation?
        var locallyReviewedAt: Date?
    }

    private(set) var status = "尚未选择设备；计数记录未加载。"
    private(set) var needsPhysicalReview = false
    private(set) var ready = false
    private var peer: UUID?
    private var cached: Record?
    private static let allowedCommands: Set<UInt8> = [0x05, 0x07, 0x06, 0x1A, 0x18, 0x0C, 0x03, 0x08, 0x02, 0x09, 0x16, 0x0A]
    private let service = (Bundle.main.bundleIdentifier ?? "com.example.VehicleBridge") + ".blekey.journal"

    func select(peerIdentifier: String?) {
        let parsed = peerIdentifier.flatMap(UUID.init(uuidString:))
        peer = parsed
        cached = nil; ready = false; needsPhysicalReview = false
        legacyPeer = parsed?.uuidString
        legacyCached = nil; legacyReady = false; legacyNeedsReview = false
        legacyStatus = "尚未选择设备；Legacy 序号未加载。"
        guard let peer else { status = "尚未选择设备；计数记录未加载。"; return }
        do { cached = try read(peer); updateStatus() }
        catch { status = (error as? LocalizedError)?.errorDescription ?? "计数记录加载失败；发送保持锁定。" }
        do {
            if let stored = try readLegacy(peer.uuidString) {
                legacyCached = stored.value
                legacyNeedsReview = stored.recovery
                legacyReady = !stored.recovery
            }
            updateLegacyStatus()
        }
        catch { legacyStatus = "Legacy 序号记录读取失败；发送保持锁定。" }
    }

    // Only creates a previously absent record. An existing counter is never reset
    // by re-importing a target profile or key, including a different proposed value.
    func initializeIfAbsent(explicitNextCounter: UInt16) throws {
        guard let peer else { throw JournalError.missing }
        if let existing = try read(peer) { cached = existing; updateStatus(); return }
        let record = Record(peerIdentifier: peer, nextCounter: UInt32(explicitNextCounter))
        try persist(record, insertOnly: true)
        cached = record; updateStatus()
    }

    func reserve(sessionID: UUID, command: UInt8, uptime: TimeInterval) throws -> Reservation {
        guard let peer, var record = try read(peer) else { throw JournalError.missing }
        guard Self.allowedCommands.contains(command), uptime.isFinite, uptime >= 0 else { throw JournalError.malformed }
        guard !record.recoveryRequired else { throw JournalError.needsReview }
        guard record.nextCounter <= UInt16.max else { throw JournalError.exhausted }
        guard record.lastSessionID != sessionID else { throw JournalError.sessionUsed }
        let reservation = Reservation(operationID: UUID(), sessionID: sessionID, command: command,
                                      counter: UInt16(record.nextCounter), startedUptime: uptime)
        record.nextCounter += 1
        record.recoveryRequired = true
        record.lastSessionID = sessionID
        record.operation = Operation(id: reservation.operationID, sessionID: sessionID, command: command,
                                     counter: reservation.counter, protocolAcknowledged: false)
        record.locallyReviewedAt = nil
        try persist(record)
        cached = record; updateStatus()
        return reservation
    }

    // No physical-success transition occurs here. Any loss, timeout or app death
    // leaves recoveryRequired=true from the pre-write reservation.
    func recordProtocolACK(_ reservation: Reservation, receivedUptime: TimeInterval) throws {
        guard let peer, var record = try read(peer), var operation = record.operation,
              record.recoveryRequired,
              operation.id == reservation.operationID, operation.sessionID == reservation.sessionID,
              operation.command == reservation.command, operation.counter == reservation.counter,
              !operation.protocolAcknowledged,
              receivedUptime.isFinite, receivedUptime >= reservation.startedUptime,
              receivedUptime < reservation.deadline else { throw JournalError.mismatch }
        operation.protocolAcknowledged = true
        record.operation = operation
        try persist(record)
        cached = record; updateStatus()
    }

    // This action records the user's explicit local review, not sensed vehicle
    // state. Counter and lastSessionID remain unchanged; no retry is performed.
    func recordLocalPhysicalReview() throws {
        guard let peer, var record = try read(peer), record.recoveryRequired else { throw JournalError.mismatch }
        record.recoveryRequired = false
        record.locallyReviewedAt = Date()
        try persist(record)
        cached = record; updateStatus()
    }

    // Legacy/KA uses the native global counter rule (0, 1, 2, ...): the next
    // serial is persisted before a queued frame may write. There is no implied
    // vehicle-verified starting value; the first explicit value is 1 unless the
    // call supplies another value.
    func reserveLegacy(operationID: UUID) throws -> UInt16 {
        guard legacyPeer != nil else { throw JournalError.missing }
        guard !legacyNeedsReview, legacyReady else { throw JournalError.needsReview }
        let current = legacyCached ?? 0
        let next = current >= 65536 ? UInt32(1) : current + 1
        guard next <= 65535 else { throw JournalError.exhausted }
        legacyCached = next
        legacyNeedsReview = true
        legacyReady = false
        try persistLegacy(value: next, recovery: true, operationID: operationID)
        updateLegacyStatus()
        return UInt16(next)
    }

    func recordLegacyProtocolACK(_ operationID: UUID) throws {
        guard legacyPeer != nil, legacyNeedsReview, let value = legacyCached else { throw JournalError.mismatch }
        try persistLegacy(value: value, recovery: true, operationID: operationID, acknowledged: true)
        legacyNeedsReview = true
        legacyReady = false
        updateLegacyStatus()
    }

    func recordLegacyPhysicalReview() throws {
        guard legacyPeer != nil, legacyNeedsReview else { throw JournalError.mismatch }
        legacyNeedsReview = false
        legacyReady = true
        try persistLegacy(value: legacyCached ?? 0, recovery: false, operationID: nil)
        updateLegacyStatus()
    }

    private func updateLegacyStatus() {
        if legacyPeer == nil {
            legacyStatus = "尚未选择设备；Legacy 序号未加载。"
            legacyReady = false; legacyNeedsReview = false
        } else if legacyNeedsReview {
            legacyStatus = "Legacy 上次指令等待现场核对；序号已消费，核对前保持锁定。"
        } else {
            legacyReady = true; legacyNeedsReview = false
            if let value = legacyCached {
                legacyStatus = "Legacy 本地序号已保存（\(value)）；下次发送前将持久消耗下一序号。"
            } else {
                legacyStatus = "Legacy 尚无发送记录；首次发送前将持久写入下一序号。"
            }
        }
    }

    private func queryLegacy(_ identifier: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: "legacy." + identifier,
         kSecAttrSynchronizable as String: false,
         kSecUseDataProtectionKeychain as String: true]
    }

    private func readLegacy(_ identifier: String) throws -> (value: UInt32, recovery: Bool, operation: UUID?)? {
        var request = queryLegacy(identifier)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let code = SecItemCopyMatching(request as CFDictionary, &result)
        if code == errSecItemNotFound { return nil }
        guard code == errSecSuccess, let data = result as? Data,
              let text = String(data: data, encoding: .utf8) else { throw JournalError.unavailable }
        let parts = text.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 4, let value = UInt32(parts[0]), value <= 65536,
              parts[1] == "0" || parts[1] == "1" else { throw JournalError.malformed }
        let operation = parts[3].isEmpty ? nil : UUID(uuidString: parts[3])
        if parts[1] == "1" && operation == nil { throw JournalError.malformed }
        return (value, parts[1] == "1", operation)
    }

    private func persistLegacy(value: UInt32, recovery: Bool, operationID: UUID?, acknowledged: Bool = false) throws {
        guard let peer = legacyPeer else { throw JournalError.missing }
        let data = Data("\(value)|\(recovery ? 1 : 0)|\(acknowledged ? 1 : 0)|\(operationID?.uuidString ?? "")".utf8)
        let attributes: [String: Any] = [kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var request = queryLegacy(peer)
        let code = SecItemUpdate(request as CFDictionary, attributes as CFDictionary)
        if code == errSecItemNotFound {
            request.merge(attributes) { _, value in value }
            guard SecItemAdd(request as CFDictionary, nil) == errSecSuccess else { throw JournalError.unavailable }
        } else if code != errSecSuccess { throw JournalError.unavailable }
    }

    private func updateStatus() {
        guard let record = cached else {
            ready = false; needsPhysicalReview = false
            status = "未建立计数记录；完整目标配置需显式给出 nextCounter。"; return
        }
        needsPhysicalReview = record.recoveryRequired
        ready = !record.recoveryRequired && record.nextCounter <= UInt16.max
        if record.recoveryRequired {
            status = record.operation?.protocolAcknowledged == true
                ? "上次指令仅有协议 ACK；仍待本地现场核对，counter 已消费。"
                : "上次结果未知或尚待确认；counter 已消费，现场核对前保持锁定。"
        } else if record.nextCounter > UInt16.max {
            status = "counter 已耗尽；保持锁定，记录未重置。"
        } else {
            status = "本机明确 counter 已记录；每条指令先持久消费，重导入不重置计数。"
        }
    }

    private func query(_ identifier: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: identifier.uuidString,
         kSecAttrSynchronizable as String: false,
         kSecUseDataProtectionKeychain as String: true]
    }
    private func read(_ identifier: UUID) throws -> Record? {
        var request = query(identifier)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let code = SecItemCopyMatching(request as CFDictionary, &result)
        if code == errSecItemNotFound { return nil }
        guard code == errSecSuccess, let data = result as? Data else { throw JournalError.unavailable }
        guard data.count <= 4096, let record = try? JSONDecoder().decode(Record.self, from: data),
              record.version == 1, record.peerIdentifier == identifier,
              record.nextCounter <= 65536,
              !record.recoveryRequired || record.operation != nil else { throw JournalError.malformed }
        if let operation = record.operation {
            guard Self.allowedCommands.contains(operation.command),
                  UInt32(operation.counter) + 1 == record.nextCounter,
                  operation.sessionID == record.lastSessionID else { throw JournalError.malformed }
        }
        return record
    }
    private func persist(_ record: Record, insertOnly: Bool = false) throws {
        let data = try JSONEncoder().encode(record)
        guard data.count <= 4096 else { throw JournalError.malformed }
        let attributes: [String: Any] = [kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var request = query(record.peerIdentifier)
        let code: OSStatus
        if insertOnly {
            request.merge(attributes) { _, value in value }
            code = SecItemAdd(request as CFDictionary, nil)
        } else {
            code = SecItemUpdate(request as CFDictionary, attributes as CFDictionary)
        }
        guard code == errSecSuccess else { throw JournalError.unavailable }
    }
}
