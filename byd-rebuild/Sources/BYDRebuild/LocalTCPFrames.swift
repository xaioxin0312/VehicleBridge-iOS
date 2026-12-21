import Foundation

/// Pure Foundation legacy wire codec. All integers are UInt32 big endian; CRC covers payload only.
public enum LocalTCPFrames {
    public static let headerBytes = 18
    public static let maximumChunkBytes = 65_000
    public static let maximumMessageBytes = 1_048_576
    public static let maximumChunks = 4_096
    public static let acknowledgementDelay: TimeInterval = 0.010
    public static let acknowledgementTimeout: TimeInterval = 0.500
    public static let maximumWrites = 3

    /// Same single-topic-level identity contract as HeadUnitPairing, without a Models/MQTT dependency.
    /// Validation never trims, normalizes or rewrites the supplied identifier.
    public static func validVehicleId(_ value: String) -> Bool {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              value.utf8.count <= 65535 else { return false }
        return !value.unicodeScalars.contains { scalar in
            let n = scalar.value
            return n == 0 || n == 0x2f || n == 0x2b || n == 0x23 ||
                (0xFDD0...0xFDEF).contains(n) || n & 0xFFFF == 0xFFFE || n & 0xFFFF == 0xFFFF
        }
    }

    public enum Kind: UInt32, Sendable { case data = 0, nack = 1, ack = 2, end = 3 }
    public enum Failure: String, Error, LocalizedError, Sendable {
        case badMagic = "TCP_BAD_MAGIC", badType = "TCP_BAD_TYPE", badLength = "TCP_BAD_LENGTH"
        case badControl = "TCP_BAD_CONTROL", badEnd = "TCP_BAD_END", sequenceGap = "TCP_SEQUENCE_GAP"
        case conflictingDuplicate = "TCP_CONFLICTING_DUPLICATE", messageLimit = "TCP_MESSAGE_LIMIT"
        case frameTimeout = "TCP_FRAME_TIMEOUT", messageTimeout = "TCP_MESSAGE_TIMEOUT"
        case invalidUTF8 = "LOCAL_INVALID_UTF8"
        public var errorDescription: String? { rawValue }
    }
    public struct Frame: Sendable, Equatable {
        public let sequence: UInt32
        public let kind: Kind
        public let payload: Data
        public let checksum: UInt32
        public init(sequence: UInt32, kind: Kind, payload: Data, checksum: UInt32? = nil) {
            self.sequence = sequence; self.kind = kind; self.payload = payload
            self.checksum = checksum ?? UInt32(LocalTCPFrames.crc16(payload))
        }
        public var validCRC: Bool { checksum == UInt32(LocalTCPFrames.crc16(payload)) }
        public var validControl: Bool { payload == Data([0]) && validCRC }
    }
    public static func crc16(_ payload: Data) -> UInt16 {
        var crc: UInt16 = 0xffff
        for value in payload {
            crc ^= UInt16(value)
            for _ in 0..<8 { crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xa001 : crc >> 1 }
        }
        return crc
    }
    public static func encode(_ frame: Frame) throws -> Data {
        guard !frame.payload.isEmpty, frame.payload.count <= (frame.kind == .data ? maximumChunkBytes : 1) else {
            throw Failure.badLength
        }
        var wire = Data([0xaa, 0x55])
        appendUInt32(frame.sequence, to: &wire); appendUInt32(frame.kind.rawValue, to: &wire)
        appendUInt32(UInt32(frame.payload.count), to: &wire); appendUInt32(frame.checksum, to: &wire)
        wire.append(frame.payload); return wire
    }
    public static func control(sequence: UInt32, kind: Kind) throws -> Data {
        guard kind != .data else { throw Failure.badControl }
        return try encode(Frame(sequence: sequence, kind: kind, payload: Data([0])))
    }
    private static func appendUInt32(_ value: UInt32, to data: inout Data) {
        data.append(UInt8((value >> 24) & 255)); data.append(UInt8((value >> 16) & 255))
        data.append(UInt8((value >> 8) & 255)); data.append(UInt8(value & 255))
    }
    private static func uint32(_ data: Data, _ offset: Int) -> UInt32 {
        (offset..<(offset + 4)).reduce(0) { ($0 << 8) | UInt32(data[data.startIndex + $1]) }
    }

    /// Confine to one serial queue. It keeps only one bounded header/body between append calls.
    public struct Decoder {
        private var header = Data(), body = Data()
        private var expectedLength = 0
        private var startedAt: TimeInterval?
        public init() { }
        public var hasPartialFrame: Bool { startedAt != nil }
        public mutating func append(_ data: Data, now: TimeInterval = ProcessInfo.processInfo.systemUptime) throws -> [Frame] {
            var offset = data.startIndex
            var frames: [Frame] = []
            while offset < data.endIndex {
                if startedAt == nil { startedAt = now }
                if header.count < headerBytes {
                    let count = min(headerBytes - header.count, data.endIndex - offset)
                    header.append(data[offset..<(offset + count)]); offset += count
                    guard header.first == 0xaa, header.count < 2 || header[header.startIndex + 1] == 0x55 else { throw Failure.badMagic }
                    if header.count < headerBytes { continue }
                    guard let kind = Kind(rawValue: uint32(header, 6)) else { throw Failure.badType }
                    let length = uint32(header, 10)
                    guard length > 0, length <= UInt32(kind == .data ? maximumChunkBytes : 1) else { throw Failure.badLength }
                    expectedLength = Int(length)
                }
                let count = min(expectedLength - body.count, data.endIndex - offset)
                body.append(data[offset..<(offset + count)]); offset += count
                if body.count == expectedLength {
                    guard let kind = Kind(rawValue: uint32(header, 6)) else { throw Failure.badType }
                    frames.append(Frame(sequence: uint32(header, 2), kind: kind, payload: body, checksum: uint32(header, 14)))
                    reset()
                }
            }
            return frames
        }
        public func checkDeadline(now: TimeInterval = ProcessInfo.processInfo.systemUptime, timeout: TimeInterval = 3) throws {
            if let startedAt, now - startedAt >= timeout { throw Failure.frameTimeout }
        }
        public mutating func reset() { header = Data(); body = Data(); expectedLength = 0; startedAt = nil }
    }
    public struct ReceiveResult: Sendable {
        public let reply: Frame?
        public let payload: Data?
        /// A NACK can be sent first; then the caller must close the stream on abort.
        public let abort: Failure?
    }
    /// Sequence zero begins only an empty assembly. Matching duplicates, including seq zero, do not erase it.
    public struct Receiver {
        private var chunks: [Data] = []
        private var total = 0
        private var startedAt: TimeInterval?
        public init() { }
        public mutating func accept(_ frame: Frame, now: TimeInterval = ProcessInfo.processInfo.systemUptime) throws -> ReceiveResult {
            guard frame.kind == .data || frame.kind == .end else { throw Failure.badControl }
            if frame.kind == .end {
                guard frame.sequence == 1, frame.validControl, !chunks.isEmpty else { return fail(frame, .badEnd) }
                var joined = Data(); joined.reserveCapacity(total)
                for chunk in chunks { joined.append(chunk) }
                reset(); return ReceiveResult(reply: nil, payload: joined, abort: nil)
            }
            guard !frame.payload.isEmpty, frame.payload.count <= maximumChunkBytes else { return fail(frame, .badLength) }
            guard frame.validCRC else { return ReceiveResult(reply: reply(frame, .nack), payload: nil, abort: nil) }
            if UInt64(frame.sequence) < UInt64(chunks.count) {
                if chunks[Int(frame.sequence)] == frame.payload { return ReceiveResult(reply: reply(frame, .ack), payload: nil, abort: nil) }
                return fail(frame, .conflictingDuplicate)
            }
            guard UInt64(frame.sequence) == UInt64(chunks.count) else { return fail(frame, .sequenceGap) }
            guard chunks.count < maximumChunks, total <= maximumMessageBytes - frame.payload.count else { return fail(frame, .messageLimit) }
            if chunks.isEmpty { startedAt = now }
            chunks.append(frame.payload); total += frame.payload.count
            return ReceiveResult(reply: reply(frame, .ack), payload: nil, abort: nil)
        }
        public mutating func checkDeadline(now: TimeInterval = ProcessInfo.processInfo.systemUptime, timeout: TimeInterval = 30) throws {
            if let startedAt, now - startedAt >= timeout { reset(); throw Failure.messageTimeout }
        }
        public mutating func reset() { chunks.removeAll(keepingCapacity: false); total = 0; startedAt = nil }
        private func reply(_ frame: Frame, _ kind: Kind) -> Frame { Frame(sequence: frame.sequence, kind: kind, payload: Data([0])) }
        private mutating func fail(_ frame: Frame, _ error: Failure) -> ReceiveResult {
            reset(); return ReceiveResult(reply: reply(frame, .nack), payload: nil, abort: error)
        }
    }
    public static func requireUTF8(_ payload: Data) throws {
        guard !payload.isEmpty, String(data: payload, encoding: .utf8) != nil else { throw Failure.invalidUTF8 }
    }
}
