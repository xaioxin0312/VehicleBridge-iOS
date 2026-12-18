import Foundation
#if canImport(CommonCrypto)
import CommonCrypto
#endif

/// Evidence-backed DK byte contract, ported from the reviewed offline Java modules.
/// AES and SHA-256 use CommonCrypto; the CMAC composition follows RFC 4493.
/// Public fixtures prove desktop algorithm agreement, not vehicle compatibility.
/// This module performs no BLE, persistence, random generation, or counter allocation.
public enum VerifiedDkProtocol {
    public enum Command: UInt8 {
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
    }

    /// Diagnostics contain field names and sizes, never key or random bytes.
    public enum Failure: Error, Equatable, LocalizedError {
        case invalidLength(field: String, expected: Int, actual: Int)
        case invalidDkHex
        case invalidCrcRange
        case invalidHeader
        case invalidTail
        case crcMismatch(expected: UInt8, actual: UInt8)
        case unexpectedResponse
        case chunkTooLarge
        case sessionCleared
        case cryptoFailure(status: Int32)

        public var errorDescription: String? {
            switch self {
            case let .invalidLength(field, expected, actual):
                return "\(field) must contain \(expected) bytes; received \(actual)."
            case .invalidDkHex:
                return "DK text must contain exactly 32 ASCII hexadecimal characters."
            case .invalidCrcRange:
                return "CRC offset and length must describe a range inside the byte array."
            case .invalidHeader:
                return "Notification header must be A5 5A or B5 5B."
            case .invalidTail:
                return "Notification tail must be F5 FA."
            case .crcMismatch:
                return "Notification CRC does not match."
            case .unexpectedResponse:
                return "Notification response prefix does not match this parser."
            case .chunkTooLarge:
                return "Notification chunk exceeds 4096 bytes."
            case .sessionCleared:
                return "DK session has been cleared."
            case let .cryptoFailure(status):
                return "CommonCrypto operation failed (status \(status))."
            }
        }
    }

    /// Strict adapter: no trimming, prefix, separator, Unicode digit, or truncation.
    public static func decodeDkHex(_ text: String) throws -> [UInt8] {
        let ascii = Array(text.utf8)
        guard ascii.count == 32 else { throw Failure.invalidDkHex }
        var result = [UInt8](repeating: 0, count: 16)
        for i in result.indices {
            guard let high = hexNibble(ascii[2 * i]),
                  let low = hexNibble(ascii[2 * i + 1]) else {
                wipe(&result)
                throw Failure.invalidDkHex
            }
            result[i] = (high << 4) | low
        }
        return result
    }

    public static func buildAuth(dk: [UInt8], carRandom: [UInt8],
                                 appRandom: [UInt8]) throws -> [UInt8] {
        let session = try Session(dk: dk, carRandom: carRandom, appRandom: appRandom)
        defer { session.clear() }
        return try session.authFrame()
    }

    /// Counter is explicit UInt16: no default, allocation, increment, or rollover.
    public static func buildControl(dk: [UInt8], carRandom: [UInt8],
                                    appRandom: [UInt8], command: Command,
                                    counter: UInt16, extra8: [UInt8]? = nil) throws -> [UInt8] {
        let session = try Session(dk: dk, carRandom: carRandom, appRandom: appRandom)
        defer { session.clear() }
        return try session.controlFrame(command: command, counter: counter, extra8: extra8)
    }

    /// Own on a single session queue. Stores only derived AES/CMAC keys and mask;
    /// the caller owns its DK input. clear() best-effort overwrites owned arrays.
    /// Swift value semantics, temporary copies, and compiler/runtime storage mean
    /// this is not a guarantee that every historical memory copy is erased.
    public final class Session {
        private var aesKey: [UInt8] = []
        private var cmacKey: [UInt8] = []
        private var mask: [UInt8] = []
        public private(set) var isValid = false

        public init(dk: [UInt8], carRandom: [UInt8], appRandom: [UInt8]) throws {
            try VerifiedDkProtocol.requireLength(dk, 16, "DK")
            try VerifiedDkProtocol.requireLength(carRandom, 8, "car random")
            try VerifiedDkProtocol.requireLength(appRandom, 8, "app random")
            var seed = dk + carRandom + appRandom
            defer { VerifiedDkProtocol.wipe(&seed) }
            var derived = try VerifiedDkProtocol.sha256(seed)
            defer { VerifiedDkProtocol.wipe(&derived) }
            aesKey = Array(derived[0..<16])
            cmacKey = Array(derived[16..<32])
            mask = carRandom + appRandom
            isValid = true
        }

        deinit { clear() }

        public func clear() {
            isValid = false
            VerifiedDkProtocol.wipe(&aesKey)
            VerifiedDkProtocol.wipe(&cmacKey)
            VerifiedDkProtocol.wipe(&mask)
            aesKey.removeAll(keepingCapacity: false)
            cmacKey.removeAll(keepingCapacity: false)
            mask.removeAll(keepingCapacity: false)
        }

        public func authFrame() throws -> [UInt8] {
            try seal(data12: [0xD8] + [UInt8](repeating: 0xFF, count: 11))
        }

        public func controlFrame(command: Command, counter: UInt16,
                                 extra8: [UInt8]? = nil) throws -> [UInt8] {
            guard isValid else { throw Failure.sessionCleared }
            let extra = extra8 ?? [UInt8](repeating: 0xFF, count: 8)
            try VerifiedDkProtocol.requireLength(extra, 8, "control extra")
            let data12: [UInt8] = [0xE5, command.rawValue,
                                   UInt8(counter >> 8), UInt8(counter & 0xFF)] + extra
            return try seal(data12: data12)
        }

        private func seal(data12: [UInt8]) throws -> [UInt8] {
            guard isValid else { throw Failure.sessionCleared }
            try VerifiedDkProtocol.requireLength(data12, 12, "DATA12")
            var mac = try VerifiedDkProtocol.cmac(key: cmacKey, message: data12)
            defer { VerifiedDkProtocol.wipe(&mac) }
            var mixed = data12 + Array(mac.prefix(4))
            defer { VerifiedDkProtocol.wipe(&mixed) }
            for i in 0..<16 { mixed[i] ^= mask[i] }
            var encrypted = try VerifiedDkProtocol.aes128(key: aesKey, block: mixed)
            defer { VerifiedDkProtocol.wipe(&encrypted) }
            return [0x5B, 0xB5] + encrypted + [0xF5, 0xFA]
        }
    }

    public static func wakeFrame() -> [UInt8] {
        [0x5A, 0xA5, 0xD5, 0x00, 0x00, 0xF5, 0xFA]
    }

    /// Random entropy is supplied by the caller; keyNumber is an unsigned byte.
    public static func appRandomFrame(appRandom: [UInt8], keyNumber: UInt8) throws -> [UInt8] {
        try requireLength(appRandom, 8, "app random")
        var frame = [UInt8](repeating: 0xFF, count: 20)
        frame[0] = 0x5A; frame[1] = 0xA5; frame[2] = 0xD6
        frame.replaceSubrange(3..<11, with: appRandom)
        frame[11] = keyNumber
        frame[17] = try crc8(frame, offset: 0, length: 17)
        frame[18] = 0xF5; frame[19] = 0xFA
        return frame
    }

    /// CRC-8/poly07, init 0, non-reflected, xorout 0. Third argument is LENGTH.
    public static func crc8(_ bytes: [UInt8], offset: Int, length: Int) throws -> UInt8 {
        guard offset >= 0, length >= 0, offset <= bytes.count,
              length <= bytes.count - offset else { throw Failure.invalidCrcRange }
        var crc: UInt8 = 0
        for i in offset..<(offset + length) {
            crc ^= bytes[i]
            for _ in 0..<8 {
                crc = (crc & 0x80) != 0 ? (crc &<< 1) ^ 0x07 : crc &<< 1
            }
        }
        return crc
    }

    /// Only parseNotification can construct this value; all arrays have value semantics.
    public struct Notification: Equatable {
        public let raw: [UInt8]
        public var dataInfo: [UInt8] { Array(raw[2..<18]) } // includes outer CRC
        public var payload: [UInt8] { Array(raw[2..<17]) }  // excludes outer CRC
        public var responseType: UInt8 { raw[2] }
        fileprivate init(validatedRaw: [UInt8]) { raw = validatedRaw }
    }

    public static func parseNotification(_ raw: [UInt8]) throws -> Notification {
        try requireLength(raw, 20, "notification")
        guard (raw[0] == 0xA5 && raw[1] == 0x5A) ||
              (raw[0] == 0xB5 && raw[1] == 0x5B) else { throw Failure.invalidHeader }
        guard raw[18] == 0xF5, raw[19] == 0xFA else { throw Failure.invalidTail }
        let expected = try crc8(raw, offset: 0, length: 17)
        guard raw[17] == expected else {
            throw Failure.crcMismatch(expected: expected, actual: raw[17])
        }
        return Notification(validatedRaw: raw)
    }

    public struct VehicleRandom: Equatable {
        public let keyState: UInt8
        public let random: [UInt8]
        public let reportedCrcFlag: UInt8
        public var permitsAuthAttempt: Bool { keyState == 1 && reportedCrcFlag == 1 }
    }

    public static func parseVehicleRandom(_ notification: Notification) throws -> VehicleRandom {
        try requirePrefix(notification, 0x2A, 0xD6)
        let raw = notification.raw
        return VehicleRandom(keyState: raw[4], random: Array(raw[5..<13]),
                             reportedCrcFlag: raw[13])
    }

    public static func parseAuthResult(_ notification: Notification) throws -> UInt8 {
        try requirePrefix(notification, 0x2B, 0xD8)
        return notification.raw[4]
    }

    public struct ControlReply: Equatable {
        public let echoedCommand: UInt8
        public let result: UInt8
        public func reportsSuccess(for command: Command) -> Bool {
            result == 1 && echoedCommand == command.rawValue
        }
    }

    public static func parseControlReply(_ notification: Notification) throws -> ControlReply {
        try requirePrefix(notification, 0x24, 0xE5)
        return ControlReply(echoedCommand: notification.raw[4], result: notification.raw[5])
    }

    /// Preserve every two-bit wire code, including unknown values 0 and 3.
    /// powerGearRaw is opaque: no parking/stationary interpretation is established.
    public struct VehicleStatus: Equatable {
        public let powerGearRaw: UInt8
        public let frontLeftDoor: UInt8
        public let frontRightDoor: UInt8
        public let rearLeftDoor: UInt8
        public let rearRightDoor: UInt8
        public let tailgate: UInt8
        public let hood: UInt8
        public let frontLeftLock: UInt8
        public let frontRightLock: UInt8
        public let rearLeftLock: UInt8
        public let rearRightLock: UInt8
        public let tailgateLock: UInt8

        public var allClosuresClosed: Bool {
            frontLeftDoor == 1 && frontRightDoor == 1 && rearLeftDoor == 1 &&
            rearRightDoor == 1 && tailgate == 1 && hood == 1
        }
        public var allDoorLocksLocked: Bool {
            frontLeftLock == 2 && frontRightLock == 2 && rearLeftLock == 2 && rearRightLock == 2
        }
        public var allDoorLocksUnlocked: Bool {
            frontLeftLock == 1 && frontRightLock == 1 && rearLeftLock == 1 && rearRightLock == 1
        }
        /// Matches the native composite predicate; power and tailgate lock are excluded.
        public var reportsLockedWithClosedClosures: Bool { allClosuresClosed && allDoorLocksLocked }
    }

    public static func parseVehicleStatus(_ notification: Notification) throws -> VehicleStatus {
        guard notification.responseType == 0x3D else { throw Failure.unexpectedResponse }
        // Native offsets refer to dataInfo (raw + 2); raw[3]/raw[4] are not constrained.
        let raw = notification.raw
        let doors = raw[6], front = raw[7], rear = raw[8]
        return VehicleStatus(powerGearRaw: raw[5],
                             frontLeftDoor: doors & 3, frontRightDoor: (doors >> 2) & 3,
                             rearLeftDoor: (doors >> 4) & 3, rearRightDoor: (doors >> 6) & 3,
                             tailgate: front & 3, hood: (front >> 2) & 3,
                             frontLeftLock: (front >> 4) & 3, frontRightLock: (front >> 6) & 3,
                             rearLeftLock: rear & 3, rearRightLock: (rear >> 2) & 3,
                             tailgateLock: (rear >> 4) & 3)
    }

    /// Per-session fixed 20-byte sliding window; own on the session's serial queue.
    /// Malformed windows slide one byte. Valid windows emit and clear the window.
    /// Oversize chunks throw BEFORE mutation. At most 19 bytes remain between feeds.
    public final class NotificationStream {
        public static let maximumChunkSize = 4096
        private var window = [UInt8](repeating: 0, count: 20)
        private var used = 0
        public var bufferedBytes: Int { used }
        public init() {}

        public func reset() {
            VerifiedDkProtocol.wipe(&window)
            used = 0
        }

        public func feed(_ chunk: [UInt8]) throws -> [Notification] {
            guard chunk.count <= Self.maximumChunkSize else { throw Failure.chunkTooLarge }
            var output: [Notification] = []
            for byte in chunk {
                window[used] = byte
                used += 1
                if used == 20 {
                    if let frame = try? VerifiedDkProtocol.parseNotification(window) {
                        output.append(frame)
                        used = 0
                    } else {
                        for i in 0..<19 { window[i] = window[i + 1] }
                        used = 19
                    }
                }
            }
            return output
        }
    }

    private static func requirePrefix(_ notification: Notification, _ first: UInt8,
                                      _ second: UInt8) throws {
        guard notification.raw[2] == first, notification.raw[3] == second else {
            throw Failure.unexpectedResponse
        }
    }

    private static func requireLength(_ bytes: [UInt8], _ count: Int, _ field: String) throws {
        guard bytes.count == count else {
            throw Failure.invalidLength(field: field, expected: count, actual: bytes.count)
        }
    }

    private static func hexNibble(_ ascii: UInt8) -> UInt8? {
        switch ascii {
        case 48...57: return ascii - 48
        case 65...70: return ascii - 55
        case 97...102: return ascii - 87
        default: return nil
        }
    }

    private static func wipe(_ bytes: inout [UInt8]) {
        bytes.withUnsafeMutableBufferPointer { buffer in
            for i in buffer.indices { buffer[i] = 0 }
        }
    }

    // Internal primitives are visible to the offline fixture in the same module.
    static func sha256(_ bytes: [UInt8]) throws -> [UInt8] {
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        let success = bytes.withUnsafeBytes { input in
            digest.withUnsafeMutableBufferPointer { output in
                CC_SHA256(input.baseAddress, CC_LONG(bytes.count), output.baseAddress) != nil
            }
        }
        guard success else { wipe(&digest); throw Failure.cryptoFailure(status: -1) }
        return digest
    }

    static func aes128(key: [UInt8], block: [UInt8]) throws -> [UInt8] {
        try requireLength(key, 16, "AES key")
        try requireLength(block, 16, "AES block")
        let capacity = 16
        var output = [UInt8](repeating: 0, count: capacity)
        var written = 0
        let status = key.withUnsafeBytes { keyBytes in
            block.withUnsafeBytes { input in
                output.withUnsafeMutableBytes { destination in
                    CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionECBMode), keyBytes.baseAddress, kCCKeySizeAES128,
                            nil, input.baseAddress, 16, destination.baseAddress, capacity, &written)
                }
            }
        }
        guard status == kCCSuccess, written == 16 else {
            wipe(&output)
            throw Failure.cryptoFailure(status: status)
        }
        return output
    }

    /// RFC 4493 full tag, including zero-length, complete, and padded final blocks.
    static func cmac(key: [UInt8], message: [UInt8]) throws -> [UInt8] {
        try requireLength(key, 16, "CMAC key")
        var l = try aes128(key: key, block: [UInt8](repeating: 0, count: 16))
        defer { wipe(&l) }
        var k1 = doubleBlock(l)
        defer { wipe(&k1) }
        var k2 = doubleBlock(k1)
        defer { wipe(&k2) }
        var chain = [UInt8](repeating: 0, count: 16)
        defer { wipe(&chain) }
        var work = [UInt8](repeating: 0, count: 16)
        defer { wipe(&work) }
        let complete = !message.isEmpty && message.count % 16 == 0
        let blockCount = message.count / 16 + (complete ? 0 : 1)
        for blockIndex in 0..<(blockCount - 1) {
            for i in 0..<16 { work[i] = chain[i] ^ message[blockIndex * 16 + i] }
            let next = try aes128(key: key, block: work)
            wipe(&chain)
            chain = next
        }
        let finalOffset = (blockCount - 1) * 16
        let remaining = message.count - finalOffset
        for i in 0..<16 { work[i] = 0 }
        for i in 0..<remaining { work[i] = message[finalOffset + i] }
        if !complete { work[remaining] = 0x80 }
        for i in 0..<16 { work[i] ^= (complete ? k1[i] : k2[i]) ^ chain[i] }
        return try aes128(key: key, block: work)
    }

    private static func doubleBlock(_ block: [UInt8]) -> [UInt8] {
        var output = [UInt8](repeating: 0, count: 16)
        var carry: UInt8 = 0
        for i in stride(from: 15, through: 0, by: -1) {
            output[i] = (block[i] &<< 1) | carry
            carry = block[i] >> 7
        }
        if carry != 0 { output[15] ^= 0x87 }
        return output
    }
}
