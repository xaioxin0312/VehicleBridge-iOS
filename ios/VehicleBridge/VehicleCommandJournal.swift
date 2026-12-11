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
    private let service = (Bundle.main.bundleIdentifier ?? "com.example.VehicleBridge") + ".blekey.journal"

    func select(peerIdentifier: String?) {
        peer = peerIdentifier.flatMap(UUID.init(uuidString:))
        cached = nil; ready = false; needsPhysicalReview = false
        guard let peer else { status = "尚未选择设备；计数记录未加载。"; return }
        do { cached = try read(peer); updateStatus() }
        catch { status = (error as? LocalizedError)?.errorDescription ?? "计数记录加载失败；发送保持锁定。" }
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
        guard command == 0x05 || command == 0x07, uptime.isFinite, uptime >= 0 else { throw JournalError.malformed }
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
            guard operation.command == 0x05 || operation.command == 0x07,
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
