import Foundation
import Security
import CryptoKit
#if canImport(CommonCrypto)
import CommonCrypto
#endif

/// Ordered fields are required for WatchPy.value. Dictionary/JSONSerialization outbound bytes are not equivalent.
public struct OfficialCloudObject: Sendable, Equatable {
    public struct Field: Sendable, Equatable {
        public let key: String
        public var value: OfficialCloudValue
        public init(_ key: String, _ value: OfficialCloudValue) { self.key = key; self.value = value }
    }
    public private(set) var fields: [Field]
    public init(_ pairs: [(String, OfficialCloudValue)] = []) {
        self.fields = []
        for (key, value) in pairs { self[key] = value }
    }
    public init(strings: [(String, String)]) { self.init(strings.map { ($0.0, .string($0.1)) }) }
    public subscript(_ key: String) -> OfficialCloudValue? {
        get { fields.first(where: { $0.key.utf16.elementsEqual(key.utf16) })?.value }
        set {
            if let index = fields.firstIndex(where: { $0.key.utf16.elementsEqual(key.utf16) }) {
                if let value = newValue { fields[index].value = value } else { fields.remove(at: index) }
            } else if let value = newValue { fields.append(Field(key, value)) }
        }
    }
    public func string(_ key: String) -> String? { self[key]?.scalarString }
    public func nonemptyString(_ key: String) -> String? {
        guard let value = string(key), !value.isEmpty else { return nil }; return value
    }
    public func firstString(_ keys: [String]) -> String? {
        for key in keys { if case .string(let value)? = self[key], !value.isEmpty { return value } }
        return nil
    }
}

public indirect enum OfficialCloudValue: Sendable, Equatable {
    case string(String), number(String), bool(Bool), null, object(OfficialCloudObject), array([OfficialCloudValue])
    public var scalarString: String? {
        switch self {
        case .string(let value), .number(let value): return value
        case .bool(let value): return value ? "true" : "false"
        case .null: return nil
        case .object(let value): return OfficialCloudWireAdapter.compactJSON(.object(value))
        case .array(let value): return OfficialCloudWireAdapter.compactJSON(.array(value))
        }
    }
}

public enum OfficialCloudCrypto {
    public static func randomBytes(count: Int) throws -> Data {
        guard count > 0 && count <= 4096 else { throw OfficialCloudError.invalidField("randomCount") }
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        guard status == errSecSuccess else { throw OfficialCloudError.crypto(status) }
        return Data(bytes)
    }
    /// Android DEFAULT accepts ASCII whitespace. Every other non-alphabet byte is rejected.
    public static func decodeBase64(_ text: String) throws -> Data {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let whitespace: Set<UInt8> = [9, 10, 13, 32]
        let bytes = Array(trimmed.utf8).filter { !whitespace.contains($0) }
        guard bytes.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) ||
            (48...57).contains($0) || $0 == 43 || $0 == 47 || $0 == 61 }) else {
            throw OfficialCloudError.invalidBase64
        }
        var normalized = String(decoding: bytes, as: UTF8.self)
        let padding = (4 - bytes.count % 4) % 4
        normalized += String(repeating: "=", count: padding)
        guard let data = Data(base64Encoded: normalized), data.base64EncodedString() == normalized else {
            throw OfficialCloudError.invalidBase64
        }
        return data
    }
    public static func key32(_ text: String) throws -> Data {
        var bytes = Array(try decodeBase64(text).prefix(32))
        if bytes.count < 32 { bytes += [UInt8](repeating: 0, count: 32 - bytes.count) }
        return Data(bytes)
    }
    public static func hex(_ bytes: Data, uppercase: Bool = true) -> String {
        let digits = Array((uppercase ? "0123456789ABCDEF" : "0123456789abcdef").utf8)
        return String(decoding: bytes.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 15)]] }, as: UTF8.self)
    }
    public static func unhex(_ text: String) throws -> Data {
        let bytes = Array(text.utf8)
        guard !bytes.isEmpty, bytes.count % 2 == 0 else { throw OfficialCloudError.invalidHex }
        func digit(_ c: UInt8) -> UInt8? {
            switch c { case 48...57: return c - 48; case 65...70: return c - 55
            case 97...102: return c - 87; default: return nil }
        }
        var result = Data(capacity: bytes.count / 2)
        for index in stride(from: 0, to: bytes.count, by: 2) {
            guard let a = digit(bytes[index]), let b = digit(bytes[index + 1]) else { throw OfficialCloudError.invalidHex }
            result.append((a << 4) | b)
        }
        return result
    }
    public static func encrypt(_ plaintext: String, base64Key: String) throws -> String {
        hex(try aes(Data(plaintext.utf8), key: key32(base64Key), operation: CCOperation(kCCEncrypt)))
    }
    public static func decrypt(_ ciphertext: String, base64Key: String) throws -> String {
        let input = try unhex(ciphertext)
        guard input.count % kCCBlockSizeAES128 == 0 else { throw OfficialCloudError.invalidHex }
        let output = try aes(input, key: key32(base64Key), operation: CCOperation(kCCDecrypt))
        guard let value = String(data: output, encoding: .utf8) else { throw OfficialCloudError.invalidUTF8 }
        return value
    }
    private static func aes(_ input: Data, key: Data, operation: CCOperation) throws -> Data {
        let iv = Data(repeating: 0, count: kCCBlockSizeAES128)
        let capacity = input.count + kCCBlockSizeAES128
        var output = Data(count: capacity)
        var written = 0
        let status = output.withUnsafeMutableBytes { out in
            input.withUnsafeBytes { source in
                key.withUnsafeBytes { keyBytes in
                    iv.withUnsafeBytes { ivBytes in
                        CCCrypt(operation, CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                                keyBytes.baseAddress, kCCKeySizeAES256, ivBytes.baseAddress,
                                source.baseAddress, input.count, out.baseAddress, capacity, &written)
                    }
                }
            }
        }
        guard status == kCCSuccess else { throw OfficialCloudError.crypto(status) }
        output.count = written
        return output
    }
    public static func hmac(_ text: String, key: String) -> String {
        let result = HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: SymmetricKey(data: Data(key.utf8)))
        return hex(Data(result))
    }
    public static func obfuscatedMD5(_ bytes: Data) -> String {
        let digest = Array(Insecure.MD5.hash(data: bytes))
        return hex(Data(Array(digest[12..<16]) + Array(digest[4..<8]) + Array(digest[8..<12]) + Array(digest[0..<4])), uppercase: false)
    }
    /// Java String.compareTo compares UTF-16 code units; Swift String.< uses different Unicode semantics.
    public static func javaStringLess(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf16.lexicographicallyPrecedes(rhs.utf16)
    }
    public static func signPreimage(_ params: OfficialCloudObject, signKey: String) throws -> String {
        var text = ""
        for field in params.fields.sorted(by: { javaStringLess($0.key, $1.key) }) where field.key != "sign" {
            guard case .string(let value) = field.value else { throw OfficialCloudError.invalidField("signStringValue") }
            text += field.key + "=" + value + "&"
        }
        return text + "password=" + signKey
    }
    public static func sign(_ params: OfficialCloudObject, signKey: String) throws -> String {
        hmac(try signPreimage(params, signKey: signKey), key: signKey)
    }
    /// APK WatchCipher.selftest constants, not locally generated expectations.
    public static func selfTest() throws {
        func check(_ label: String, _ actual: String, _ expected: String) throws {
            guard actual == expected else { throw OfficialCloudError.invalidField("selfTest:" + label) }
        }
        try check("md5abc", obfuscatedMD5(Data("abc".utf8)), "28e17f723cd24fb0d6963f7d90015098")
        try check("md5hello", obfuscatedMD5(Data("hello".utf8)), "1017c592bc4b2a76b9719d915d41402a")
        try check("hmac", hmac("hello", key: "key"), "9307B3B915EFB5171FF14D8CB55FBCC798C6C0EF1456D66DED1A6AA723A58B7B")
        let key = Data((0..<32).map(UInt8.init)).base64EncodedString()
        let cipher = "EE4CA93AFD4C8B1E460DFB559D69889A27053AAF1B5C487D3611E5FC45843380"
        try check("aes", encrypt("HELLO-WORLD-1234", base64Key: key), cipher)
        try check("aesInverse", decrypt(cipher, base64Key: key), "HELLO-WORLD-1234")
        try check("sign", sign(OfficialCloudObject(strings: [("watchImei", "AAA"), ("reqTimestamp", "123"), ("watchModel", "WATCH")]), signKey: "AAA"),
                  "AFAFD978485984C510133463F9C8B3470DB017A0FF273BCB22CCBC9B116DEC91")
        let wrapped = try OfficialCloudWireAdapter.wrapDevice(body: "{\"a\":1}", deviceFields: [:], serviceTime: "1758800000000")
        try check("wrapDevice", String(decoding: wrapped, as: UTF8.self), "{\"a\":1,\"ostype\":\"and\",\"imei\":\"BANGCLE01234\",\"mac\":\"00:00:00:00:00:00\",\"model\":\"WATCH\",\"sdk\":\"35\",\"serviceTime\":\"1758800000000\",\"mod\":\"Xiaomi\",\"checkcode\":\"9991925181762596d46bc8da347d2fff\"}")
    }
}

public enum OfficialCloudWireAdapter {
    public static let watchAppVersion = "470"
    public static let watchOSLiteral = "ANDROID" // Observed Android wire literal; iOS server acceptance is unverified.
    // WatchApiClient's default constructor substitutes these three values whenever the
    // caller passes null (WatchQrService.flow and WatchCloud.client both do). They are
    // wire identity fields, not the local iPhone device model.
    public static let watchDeviceModel = "WATCH"
    public static let watchDeviceBrand = "byd"
    public static let watchDeviceName = "WATCH"
    public static func quote(_ text: String) -> String {
        var result = "\""
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 34: result += "\\\""; case 92: result += "\\\\"; case 10: result += "\\n"
            case 13: result += "\\r"; case 9: result += "\\t"; case 8: result += "\\b"; case 12: result += "\\f"
            case 0..<32: result += String(format: "\\u%04x", scalar.value)
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result + "\""
    }
    public static func watchPyValue(_ value: OfficialCloudValue) -> String {
        switch value {
        case .string(let text): return quote(text)
        case .number(let text): return text
        case .bool(let value): return value ? "true" : "false"
        case .null: return "null"
        case .object(let object): return "{" + object.fields.map { quote($0.key) + ": " + watchPyValue($0.value) }.joined(separator: ", ") + "}"
        case .array(let values): return "[" + values.map(watchPyValue).joined(separator: ", ") + "]"
        }
    }
    /// JSONObject.toString is compact for controlParamsMap, unlike WatchPy.value.
    public static func compactJSON(_ value: OfficialCloudValue) -> String {
        switch value {
        case .object(let object): return "{" + object.fields.map { quote($0.key) + ":" + compactJSON($0.value) }.joined(separator: ",") + "}"
        case .array(let values): return "[" + values.map(compactJSON).joined(separator: ",") + "]"
        default: return watchPyValue(value)
        }
    }
    public static func bodyWatchInfo(session: OfficialAuthorizationSession, timestamp: String,
                                     extra: OfficialCloudObject = OfficialCloudObject()) throws -> String {
        var body = OfficialCloudObject(strings: [("watchImei", session.watchImei), ("watchModel", watchDeviceModel),
            ("watchBrand", watchDeviceBrand), ("watchName", watchDeviceName), ("reqTimestamp", timestamp),
            ("watchAppVersion", watchAppVersion), ("watchOs", watchOSLiteral)])
        for field in extra.fields { body[field.key] = field.value }
        body["sign"] = .string(try OfficialCloudCrypto.sign(body, signKey: session.watchImei))
        return watchPyValue(.object(body))
    }
    public static func bodyParams(_ params: OfficialCloudObject, session: OfficialAuthorizationSession,
                                  encryptionKey: String, signKey: String, timestamp: String,
                                  includeSession: Bool, includeChannel: Bool) throws -> String {
        var envelope = OfficialCloudObject(strings: [
            ("encryData", try OfficialCloudCrypto.encrypt(watchPyValue(.object(params)), base64Key: encryptionKey)),
            ("reqTimestamp", timestamp), ("watchImei", session.watchImei)])
        var signParams = params
        signParams["watchImei"] = .string(session.watchImei); signParams["reqTimestamp"] = .string(timestamp)
        if includeSession {
            for (key, value) in [("identifierType", session.identifierType), ("objective", session.objective),
                ("identifier", session.identifier), ("appChannel", session.appChannel), ("vehicleBrand", session.vehicleBrand)] {
                signParams[key] = .string(value ?? "")
            }
        } else if includeChannel { signParams["appChannel"] = .string(session.appChannel ?? "") }
        envelope["sign"] = .string(try OfficialCloudCrypto.sign(signParams, signKey: signKey))
        if includeSession {
            for (key, value) in [("identifier", session.identifier), ("identifierType", session.identifierType),
                ("objective", session.objective), ("vehicleBrand", session.vehicleBrand), ("appChannel", session.appChannel)] {
                if let value = value { envelope[key] = .string(value) }
            }
        } else if includeChannel, let channel = session.appChannel { envelope["appChannel"] = .string(channel) }
        return watchPyValue(.object(envelope))
    }
    public static func bodyLoginParams(session: OfficialAuthorizationSession, timestamp: String) throws -> String {
        var params = OfficialCloudObject(strings: [("appVersion", session.appVersion), ("softType", session.softType)])
        if let terminal = session.terminalType, !terminal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            params["terminalType"] = .string(terminal)
        }
        return try loginBody(params, session: session, timestamp: timestamp)
    }
    public static func loginBody(_ params: OfficialCloudObject, session: OfficialAuthorizationSession, timestamp: String) throws -> String {
        try bodyParams(params, session: session, encryptionKey: session.encryToken ?? "", signKey: session.signToken ?? session.watchImei,
                       timestamp: timestamp, includeSession: true, includeChannel: true)
    }
    public static func deviceFields(session: OfficialAuthorizationSession) -> [String: String] {
        // The recovered Android WatchCloud client constructs WatchApiClient with a null
        // device map. WatchChan.wrapDevice therefore uses its baked-in defaults. Keep the
        // outer identity separate from the randomized watchImei used by the inner sign.
        _ = session
        return [:]
    }
    /// Exact appendField behavior: no serialization, escaping or space normalization after WatchPy.value.
    public static func appendField(body: String, key: String, value: String) throws -> String {
        guard !value.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 34 || $0.value == 92 }),
              !key.isEmpty, key.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) }) else {
            throw OfficialCloudError.invalidField("deviceAppendLiteral")
        }
        if body.hasSuffix("]") { return String(body.dropLast(2)) + ",\"" + key + "\":\"" + value + "\"}]" }
        if body.hasSuffix("}") { return String(body.dropLast()) + ",\"" + key + "\":\"" + value + "\"}" }
        return body
    }
    public static func wrapDevice(body: String, deviceFields: [String: String], serviceTime: String) throws -> Data {
        var device = ["ostype": "and", "imei": "BANGCLE01234", "mac": "00:00:00:00:00:00",
                      "model": "WATCH", "sdk": "35", "mod": "Xiaomi"]
        for (key, value) in deviceFields { device[key] = value }
        var wrapped = body
        for key in ["ostype", "imei", "mac", "model", "sdk"] {
            wrapped = try appendField(body: wrapped, key: key, value: device[key] ?? "")
        }
        wrapped = try appendField(body: wrapped, key: "serviceTime", value: serviceTime)
        wrapped = try appendField(body: wrapped, key: "mod", value: device["mod"] ?? "")
        let checkcode = OfficialCloudCrypto.obfuscatedMD5(Data(wrapped.utf8))
        return Data(try appendField(body: wrapped, key: "checkcode", value: checkcode).utf8)
    }
    public static let controlKeys = ["acSwitch", "airControl", "airDefrost", "airFastTempDown", "airFastTempUp", "airVentilate", "circleMode",
        "copilotSettingTemp", "copilotVentilation", "defrost", "mainSettingTemp", "mainVentilation", "remoteMode", "timeSpan", "ventilate", "windLevel", "windMode"]
    public static func controlParams(action: OfficialCloudAction, temperature: Int?, airType: String) -> String {
        var params = OfficialCloudObject(controlKeys.map { ($0, .number("0")) })
        if action.commandType == "OPENAIR" {
            let temp = min(33, max(17, temperature ?? 22)) - 16
            let type = airType.trimmingCharacters(in: .whitespacesAndNewlines)
            params["copilotSettingTemp"] = .number(String(temp)); params["mainSettingTemp"] = .number(String(temp))
            params["remoteMode"] = .number(type == "3" ? "4" : (type == "4" ? "5" : "0"))
            params["timeSpan"] = .number("1")
        }
        return compactJSON(.object(params))
    }
    /// Observed source uses exact substring matching, not invented res/codeStatus enumerations.
    public static func receiptState(plaintext: String) -> OfficialCloudReceiptState? {
        if plaintext.contains("\"res\":2") { return .confirmedByProtocol }
        if plaintext.contains("\"res\":3") { return .failedByProtocol }
        return nil
    }
    public static func parseObject(_ data: Data, maximumBytes: Int = 2_097_152) throws -> OfficialCloudObject {
        guard data.count <= maximumBytes else { throw OfficialCloudError.oversizedResponse }
        var parser = OfficialCloudJSONParser(bytes: Array(data))
        let result = try parser.parse()
        guard case .object(let object) = result else { throw OfficialCloudError.invalidJSON }
        return object
    }
}

/// Bounded strict JSON reader preserves object traversal order. JSONSerialization is used only to unquote one string.
private struct OfficialCloudJSONParser {
    var bytes: [UInt8]
    var index = 0
    mutating func space() { while index < bytes.count && [9, 10, 13, 32].contains(bytes[index]) { index += 1 } }
    mutating func consume(_ byte: UInt8) -> Bool {
        space(); guard index < bytes.count && bytes[index] == byte else { return false }; index += 1; return true
    }
    mutating func parse() throws -> OfficialCloudValue {
        let result = try value(depth: 0); space()
        guard index == bytes.count else { throw OfficialCloudError.invalidJSON }; return result
    }
    mutating func string() throws -> String {
        space(); let start = index
        guard index < bytes.count, bytes[index] == 34 else { throw OfficialCloudError.invalidJSON }
        index += 1
        while index < bytes.count {
            let byte = bytes[index]; index += 1
            if byte == 34 {
                let token = Data(bytes[start..<index])
                guard let text = try JSONSerialization.jsonObject(with: token, options: .fragmentsAllowed) as? String else {
                    throw OfficialCloudError.invalidJSON
                }
                return text
            }
            if byte == 92 { guard index < bytes.count else { throw OfficialCloudError.invalidJSON }; index += 1 }
            else if byte < 32 { throw OfficialCloudError.invalidJSON }
        }
        throw OfficialCloudError.invalidJSON
    }
    mutating func value(depth: Int) throws -> OfficialCloudValue {
        guard depth <= 64 else { throw OfficialCloudError.invalidJSON }; space()
        guard index < bytes.count else { throw OfficialCloudError.invalidJSON }
        if bytes[index] == 34 { return .string(try string()) }
        if consume(123) {
            var object = OfficialCloudObject()
            if consume(125) { return .object(object) }
            repeat {
                let key = try string()
                guard object[key] == nil, consume(58) else { throw OfficialCloudError.invalidJSON }
                object[key] = try value(depth: depth + 1)
                if consume(125) { return .object(object) }
            } while consume(44)
            throw OfficialCloudError.invalidJSON
        }
        if consume(91) {
            var values: [OfficialCloudValue] = []
            if consume(93) { return .array(values) }
            repeat {
                values.append(try value(depth: depth + 1))
                if consume(93) { return .array(values) }
            } while consume(44)
            throw OfficialCloudError.invalidJSON
        }
        for (word, value) in [("true", OfficialCloudValue.bool(true)), ("false", .bool(false)), ("null", .null)] {
            let token = Array(word.utf8)
            if bytes[index...].starts(with: token) { index += token.count; return value }
        }
        let start = index
        while index < bytes.count && [45, 43, 46, 69, 101].contains(bytes[index]) ||
                (index < bytes.count && (48...57).contains(bytes[index])) { index += 1 }
        guard index > start else { throw OfficialCloudError.invalidJSON }
        let number = String(decoding: bytes[start..<index], as: UTF8.self)
        guard number.range(of: "^-?(0|[1-9][0-9]*)(\\.[0-9]+)?([eE][+-]?[0-9]+)?$", options: .regularExpression) != nil else {
            throw OfficialCloudError.invalidJSON
        }
        return .number(number)
    }
}
