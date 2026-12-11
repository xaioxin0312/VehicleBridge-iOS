import Foundation

/// Foundation facade over the C99 offline core. No CoreBluetooth/UI/network.
/// LegacyKeyProtocol.h is imported by the bridging header, so its C symbols
/// (LKSession, LKStatus, lk_session_* …) are visible without a module map.
/// Call every method from one serialized executor; this type is not Sendable.
public final class LegacyKeyCore {
    public struct Failure: Error, CustomStringConvertible {
        public let code: Int32
        public let description: String
        fileprivate init(_ status: LKStatus) {
            code = Int32(status.rawValue)
            description = String(cString: lk_status_name(status))
        }
    }
    public struct Configuration {
        public var uid11: Data
        public var password14: Data
        public var versionNonce13: Data
        public var kaNoise6: Data
        public var p1: UInt16
        public var p2: UInt16
        public var exponent: UInt16
        public var requireVerifyMatch = false
        public var versionTimeoutMs: UInt32 = 900
        public var kaTimeoutMs: UInt32 = 900
        public var authTimeoutMs: UInt32 = 1600
        public var writeTimeoutMs: UInt32 = 1000
        public init(uid11: Data, password14: Data, versionNonce13: Data,
                    kaNoise6: Data, p1: UInt16, p2: UInt16, exponent: UInt16) {
            self.uid11 = uid11; self.password14 = password14
            self.versionNonce13 = versionNonce13; self.kaNoise6 = kaNoise6
            self.p1 = p1; self.p2 = p2; self.exponent = exponent
        }
    }
    public struct Write: Equatable {
        public let data: Data
        public let epoch: UInt64
        public let sequence: UInt32
        fileprivate var token: LKWriteToken {
            var token = LKWriteToken()
            token.epoch = epoch; token.sequence = sequence
            return token
        }
    }
    public enum Event: Equatable {
        case version(UInt8)
        case ka(g2: UInt16, verify: UInt32, verifyMatches: Bool)
        case authenticated(verifyMatches: Bool)
        case authenticationRejected(UInt8)
        /// Native receipt only. No wire serial/operation ID and no proven lock state.
        case controlReceipt(operationID: UInt64, commandEcho: UInt8, result: UInt8)
    }
    public enum Stage: Int {
        case idle = 0, wake1Ready, wake1Write, wake2Ready, wake2Write
        case versionReady, versionWrite, versionWait, kaReady, kaWrite, kaWait
        case userReady, userWrite, passwordReady, passwordWrite, authWait
        case authenticated, controlReady, controlWrite, controlWait, failed
    }

    private var raw = LKSession()
    public var stage: Stage { Stage(rawValue: Int(raw.stage.rawValue)) ?? .failed }
    public var isAuthenticated: Bool { raw.stage == LK_STAGE_AUTHENTICATED }
    public init(configuration c: Configuration, epoch: UInt64, nowMs: UInt64) throws {
        guard c.uid11.count == 11, c.password14.count == 14,
              c.versionNonce13.count == 13, c.kaNoise6.count == 6 else {
            throw Failure(LK_ERR_LENGTH)
        }
        var cfg = LKConfig()
        lk_config_defaults(&cfg)
        _ = withUnsafeMutableBytes(of: &cfg.uid) { c.uid11.copyBytes(to: $0) }
        _ = withUnsafeMutableBytes(of: &cfg.pwd) { c.password14.copyBytes(to: $0) }
        _ = withUnsafeMutableBytes(of: &cfg.version_nonce) { c.versionNonce13.copyBytes(to: $0) }
        _ = withUnsafeMutableBytes(of: &cfg.ka_noise) { c.kaNoise6.copyBytes(to: $0) }
        cfg.p1 = c.p1; cfg.p2 = c.p2; cfg.exponent = c.exponent
        cfg.require_verify_match = c.requireVerifyMatch ? 1 : 0
        cfg.version_timeout_ms = c.versionTimeoutMs; cfg.ka_timeout_ms = c.kaTimeoutMs
        cfg.auth_timeout_ms = c.authTimeoutMs; cfg.write_timeout_ms = c.writeTimeoutMs
        defer { withUnsafeMutableBytes(of: &cfg) { lk_secure_zero($0.baseAddress, $0.count) } }
        try Self.requireOK(lk_session_start(&raw, &cfg, epoch, nowMs))
    }
    deinit { lk_session_clear(&raw) }
    public func clear() { lk_session_clear(&raw) }

    /// Returns one pending frame once; caller reports full write completion below.
    public func poll(nowMs: UInt64) throws -> Write? {
        var bytes = [UInt8](repeating: 0, count: 20)
        var length = 0
        var token = LKWriteToken()
        let status = bytes.withUnsafeMutableBufferPointer {
            lk_session_poll(&raw, nowMs, $0.baseAddress, $0.count, &length, &token)
        }
        if status == LK_NOT_READY { return nil }
        try Self.requireOK(status)
        return Write(data: Data(bytes.prefix(length)), epoch: token.epoch, sequence: token.sequence)
    }
    /// true means this token completed; false means a stale token was ignored.
    @discardableResult public func writeCompleted(_ write: Write, success: Bool,
                                                  nowMs: UInt64) throws -> Bool {
        let status = lk_session_write_result(&raw, write.token, success ? 1 : 0, nowMs)
        if status == LK_IGNORED { return false }
        try Self.requireOK(status)
        return true
    }
    public func tick(nowMs: UInt64) throws { try Self.requireOK(lk_session_tick(&raw, nowMs)) }
    public func queueControl(command: UInt8, serial: UInt16, operationID: UInt64,
                             timeoutMs: UInt32, nowMs: UInt64) throws {
        try Self.requireOK(lk_session_queue_control(&raw, command, serial, operationID, timeoutMs, nowMs))
    }
    /// Invalid/partial frames throw. Irrelevant/replayed/stale-epoch frames return nil.
    public func receive(_ frame: Data, epoch: UInt64, nowMs: UInt64) throws -> Event? {
        var event = LKEvent()
        let status: LKStatus = frame.withUnsafeBytes {
            lk_session_receive(&raw, epoch, $0.bindMemory(to: UInt8.self).baseAddress,
                               $0.count, nowMs, &event)
        }
        if status == LK_IGNORED { return nil }
        try Self.requireOK(status)
        switch event.kind {
        case LK_EVENT_VERSION: return .version(event.version)
        case LK_EVENT_KA: return .ka(g2: event.g2, verify: event.verify, verifyMatches: event.verify_matches == 1)
        case LK_EVENT_AUTHENTICATED: return .authenticated(verifyMatches: event.verify_matches == 1)
        case LK_EVENT_AUTH_REJECTED: return .authenticationRejected(event.result)
        case LK_EVENT_CONTROL_RECEIPT:
            return .controlReceipt(operationID: event.operation_id, commandEcho: event.echo, result: event.result)
        default: return nil
        }
    }
    public static func password14(hex: String) throws -> Data {
        let input = Array(hex.utf8)
        var output = [UInt8](repeating: 0, count: 14)
        let status = input.withUnsafeBytes { source in
            output.withUnsafeMutableBufferPointer { destination in
                lk_pwd14_from_hex(source.bindMemory(to: CChar.self).baseAddress,
                                  source.count, destination.baseAddress, destination.count)
            }
        }
        try requireOK(status)
        return Data(output)
    }
    private static func requireOK(_ status: LKStatus) throws {
        if status != LK_OK { throw Failure(status) }
    }
}
