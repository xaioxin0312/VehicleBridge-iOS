import Foundation
import Security

/// Runtime adapter for the recovered Legacy/KA BLE state machine.
/// All methods run on the transport's main serial queue. It owns only the
/// derived session state; credentials stay in the manager's Keychain record.
@objc final class VehicleLegacyCodec: NSObject, SKLegacyCodec {
    // KA parameters are generated per session as in the Android native code:
    // two distinct 16-bit primes and an exponent in [2, 65535]. The old offline
    // test constants (101/307/19) are not used for live handshakes.
    private static func isPrime16(_ value: UInt16) -> Bool {
        guard value >= 2 else { return false }
        if value % 2 == 0 { return value == 2 }
        var d: UInt32 = 3
        while d * d <= UInt32(value) {
            if UInt32(value) % d == 0 { return false }
            d += 2
        }
        return true
    }
    private static func randomPrime16() -> UInt16? {
        for _ in 0..<512 {
            var bytes = [UInt8](repeating: 0, count: 2)
            guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
            let candidate = (UInt16(bytes[0]) << 8 | UInt16(bytes[1])) | 1
            if candidate >= 11 && candidate <= 65521 && isPrime16(candidate) { return candidate }
        }
        return nil
    }
    private static func randomExponent16() -> UInt16? {
        var bytes = [UInt8](repeating: 0, count: 2)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { return nil }
        let value = UInt16(bytes[0]) << 8 | UInt16(bytes[1])
        return UInt16(2 + Int(value) % 65534)
    }

    private var core: LegacyKeyCore?
    private var epoch: UInt64 = 0
    private var nextEpoch: UInt64 = 0
    private var lastWrite: LegacyKeyCore.Write?
    private var stream = Data()

    var sessionValid: Bool { core?.isAuthenticated == true }

    private static func randomData(_ count: Int) -> Data? {
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else { return nil }
        return Data(bytes)
    }

    private static func monotonicMs() -> UInt64 {
        UInt64(max(0, ProcessInfo.processInfo.systemUptime) * 1000)
    }

    /// The manager calls this only after the Keychain record and target both
    /// declare the legacy family.
    func beginLegacySession(uid: Data, password14: Data, nowMs: UInt64) -> Bool {
        clearSession()
        guard uid.count == 11, password14.count == 14,
              let nonce = Self.randomData(13), let noise = Self.randomData(6),
              let p1 = Self.randomPrime16(), let p2 = Self.randomPrime16(), p1 != p2,
              let exponent = Self.randomExponent16() else { return false }
        let config = LegacyKeyCore.Configuration(
            uid11: uid, password14: password14,
            versionNonce13: nonce, kaNoise6: noise,
            p1: p1, p2: p2, exponent: exponent)
        nextEpoch &+= 1
        let candidateEpoch = nextEpoch == 0 ? 1 : nextEpoch
        do {
            core = try LegacyKeyCore(configuration: config, epoch: candidateEpoch, nowMs: nowMs)
            epoch = candidateEpoch
            stream.removeAll(keepingCapacity: false)
            lastWrite = nil
            return true
        } catch {
            core = nil
            epoch = 0
            return false
        }
    }

    /// Returns one validated outbound frame. The manager reports transport
    /// completion with legacyWriteCompleted(sequence:success:nowMs:).
    func pollLegacyFrame(nowMs: UInt64) -> [String: Any]? {
        guard let core else { return nil }
        do {
            guard let write = try core.poll(nowMs: nowMs) else { return nil }
            lastWrite = write
            return ["data": write.data, "sequence": NSNumber(value: write.sequence)]
        } catch {
            return nil
        }
    }

    func legacyWriteCompleted(sequence: UInt32, success: Bool, nowMs: UInt64) -> Bool {
        guard let core, let write = lastWrite, write.sequence == sequence else { return false }
        lastWrite = nil
        do {
            return try core.writeCompleted(write, success: success, nowMs: nowMs)
        } catch {
            return false
        }
    }

    func legacyTick(nowMs: UInt64) -> Bool {
        guard let core else { return false }
        do {
            try core.tick(nowMs: nowMs)
            return true
        } catch {
            return false
        }
    }

    func queueLegacyControl(command: UInt8, serial: UInt16,
                           operationID: UInt64, timeoutMs: UInt32, nowMs: UInt64) -> Bool {
        guard let core else { return false }
        do {
            try core.queueControl(command: command, serial: serial,
                                  operationID: operationID, timeoutMs: timeoutMs, nowMs: nowMs)
            return true
        } catch {
            return false
        }
    }

    /// Legacy notifications can be split across GATT callbacks. Only exact
    /// 20-byte frames with the recovered headers and tail reach the C core;
    /// CRC-invalid candidates are ignored, matching the APK assembler.
    func consumeNotification(_ data: Data) -> [[AnyHashable: Any]]? {
        guard let core else { return nil }
        stream.append(data)
        if stream.count > 4096 {
            stream = stream.suffix(64)
        }
        let bytes = [UInt8](stream)
        var index = 0
        var consumed = 0
        var records: [[AnyHashable: Any]] = []
        while index + 20 <= bytes.count {
            let header = (UInt16(bytes[index]) << 8) | UInt16(bytes[index + 1])
            guard header == 0xA55A || header == 0xB55B,
                  bytes[index + 18] == 0xF5, bytes[index + 19] == 0xFA else {
                index += 1
                continue
            }
            let frame = Data(bytes[index..<(index + 20)])
            do {
                if let event = try core.receive(frame, epoch: epoch, nowMs: Self.monotonicMs()) {
                    if let record = Self.record(for: event) { records.append(record) }
                }
                consumed = index + 20
                index += 20
            } catch {
                // Invalid CRC/duplicate/irrelevant frame: leave it out of the core.
                index += 1
            }
        }
        if consumed > 0 {
            stream = stream.dropFirst(consumed)
        } else if stream.count > 64 {
            stream = stream.suffix(64)
        }
        return records
    }

    private static func record(for event: LegacyKeyCore.Event) -> [AnyHashable: Any]? {
        switch event {
        case .version(let value):
            return ["kind": "legacyVersion", "version": NSNumber(value: value)]
        case .ka(let g2, _, let matches):
            return ["kind": "legacyKA", "g2": NSNumber(value: g2), "verifyMatches": NSNumber(value: matches)]
        case .authenticated:
            return ["kind": "legacyAuth", "result": NSNumber(value: UInt8(1))]
        case .authenticationRejected(let result):
            return ["kind": "legacyAuth", "result": NSNumber(value: result)]
        case .controlReceipt(_, let echo, let result):
            return ["kind": "control", "command": NSNumber(value: echo), "result": NSNumber(value: result)]
        }
    }

    func wakeFrame() -> Data { Data([0x5A, 0xA5, 0xD5, 0x00, 0x00, 0xF5, 0xFA]) }
    func randomFrame(random: Data, keyNumber: UInt8) -> Data? { nil }
    func beginSession(dkey: Data, carRandom: Data, appRandom: Data) -> Bool { false }
    func authenticationFrame() -> Data? { nil }
    func controlFrame(command: UInt8, counter: UInt16) -> Data? { nil }

    func resetNotificationStream() {
        stream.removeAll(keepingCapacity: false)
    }

    func clearSession() {
        core?.clear()
        core = nil
        epoch = 0
        lastWrite = nil
        stream.removeAll(keepingCapacity: false)
    }

    deinit { clearSession() }
}
