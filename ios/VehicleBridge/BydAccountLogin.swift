import Foundation

/// Account-password (CN) login request builder and response parser recovered from
/// BydCloud.buildCnLoginRequest / parseCnLoginResponse and BydConfig defaults.
/// This file is pure data/crypto logic: it performs no network requests.
enum BydLoginError: Error, LocalizedError, Equatable {
    case invalidResponse
    case business(code: String)
    case missingToken
    case invalidEncoding

    var errorDescription: String? {
        switch self {
        case .invalidResponse: return "Unexpected cloud login response."
        case .business(let code): return "Cloud login rejected (code \(code))."
        case .missingToken: return "Cloud login response did not include all token fields."
        case .invalidEncoding: return "Cloud response could not be decoded."
        }
    }
}

/// Ordered JSON value used to reproduce BydJson.compact/compactAscii byte order.
enum BydJsonValue: Equatable {
    case string(String)
    case number(String)
    case bool(Bool)
    case null

    var text: String {
        switch self {
        case .string(let s): return s
        case .number(let n): return n
        case .bool(let b): return b ? "true" : "false"
        case .null: return "null"
        }
    }
}

struct BydDeviceProfile: Equatable {
    var ostype = "and"
    var imei = "BANGCLE01234"
    var mac = "00:00:00:00:00:00"
    var model = "POCO F1"
    var sdk = "35"
    var mod = "Xiaomi"
    var imeiMd5 = "00000000000000000000000000000000"
    var mobileBrand = "XIAOMI"
    var mobileModel = "POCO F1"
    var deviceType = "0"
    var networkType = "wifi"
    var osType = "15"
    var osVersion = "35"
}

struct BydLoginConfig: Equatable {
    var username: String
    var password: String
    var baseURL = "https://dilinksuperappserver-cn.byd.auto"
    var appChannel = "99"
    var appVersion = "9.10.2"
    var appInnerVersion = "502"
    var targetBrand = "1"
    var vehicleBrand = "1"
    var networkOperator = "无"
    var brandFlag = "dynasty"
    var softType = "0"
    var tboxVersion = "3"
    var isAuto = "1"
    var device = BydDeviceProfile()
}

struct BydLoginResponse: Equatable {
    let userId: String
    let signToken: String
    let encryToken: String
    let superId: String?

    var signKey: String { BydLoginCrypto.md5Hex(signToken) }
    var contentKey: String { BydLoginCrypto.md5Hex(encryToken) }
    var effectiveIdentifier: String { (superId?.isEmpty == false) ? superId! : userId }
}

enum BydAccountLogin {
    static func compact(_ fields: [(String, BydJsonValue)], ascii: Bool) -> String {
        "{" + fields.map { quote($0.0, ascii: ascii) + ":" + value($0.1, ascii: ascii) }.joined(separator: ",") + "}"
    }

    private static func quote(_ text: String, ascii: Bool) -> String {
        var s = "\""
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 34: s += "\\\""
            case 92: s += "\\\\"
            case 10: s += "\\n"; case 13: s += "\\r"; case 9: s += "\\t"
            case 8: s += "\\b"; case 12: s += "\\f"
            default:
                if scalar.value < 32 || (ascii && scalar.value > 126) {
                    s += String(format: "\\u%04x", scalar.value)
                } else {
                    s.unicodeScalars.append(scalar)
                }
            }
        }
        return s + "\""
    }

    private static func value(_ v: BydJsonValue, ascii: Bool) -> String {
        switch v {
        case .string(let s): return quote(s, ascii: ascii)
        case .number(let n): return n
        case .bool(let b): return b ? "true" : "false"
        case .null: return "null"
        }
    }

    static func signString(_ fields: [(String, BydJsonValue)], passwordMd5: String) -> String {
        let sorted = fields.map { ($0.0, $0.1.text) }.sorted { $0.0 < $1.0 }
        return sorted.map { "\($0.0)=\($0.1)&" }.joined() + "password=" + passwordMd5
    }

    /// Builds the inner base plus login fields and returns the compact inner JSON (ASCII-escaped)
    /// and the outer request JSON, exactly in Android's insertion order.
    static func buildRequest(config: BydLoginConfig, timestampMilliseconds: Int64,
                             randomHex: String, serviceTimeMilliseconds: Int64?) throws -> (inner: String, outer: String) {
        let d = config.device
        let ts = String(timestampMilliseconds)
        let inner: [(String, BydJsonValue)] = [
            ("appInnerVersion", .string(config.appInnerVersion)),
            ("appVersion", .string(config.appVersion)),
            ("bluetoothMac", .string("")),
            ("city", .string("")),
            ("configVersion", .string("10000")),
            ("deviceType", .string(d.deviceType)),
            ("devicename", .string(d.mobileBrand + d.mobileModel)),
            ("imeiMD5", .string(d.imeiMd5)),
            ("isAuto", .string("0")),
            ("latitude", .string("")),
            ("longitude", .string("")),
            ("mobileBrand", .string(d.mobileBrand)),
            ("mobileModel", .string(d.mobileModel)),
            ("networkOperator", .string(config.networkOperator)),
            ("networkType", .string(d.networkType)),
            ("osType", .string("Android")),
            ("osVersion", .string(d.osType)),
            ("random", .string(randomHex)),
            ("softType", .string(config.softType)),
            ("timeStamp", .string(ts))
        ]
        let innerJSON = compact(inner, ascii: true)
        let passwordMD5 = BydLoginCrypto.md5Hex(config.password)
        let encryData = try BydLoginCrypto.aes256CbcEncryptHex(innerJSON, keyHex: BydLoginCrypto.pwdLoginKey(config.password))

        var signed = inner
        signed += [
            ("appChannel", .string(config.appChannel)),
            ("identifier", .string(config.username)),
            ("loginType", .number("0")),
            ("reqTimestamp", .string(ts)),
            ("targetBrand", .string(config.targetBrand))
        ]
        let sign = BydLoginCrypto.sha1Mixed(signString(signed, passwordMd5: passwordMD5))
        var outer: [(String, BydJsonValue)] = [
            ("appChannel", .string(config.appChannel)),
            ("encryData", .string(encryData)),
            ("identifier", .string(config.username)),
            ("imeiMD5", .string(d.imeiMd5)),
            ("isAuto", .string("0")),
            ("loginType", .number("0")),
            ("reqTimestamp", .string(ts)),
            ("sign", .string(sign)),
            ("targetBrand", .string(config.targetBrand)),
            ("ostype", .string(d.ostype)),
            ("imei", .string(d.imei)),
            ("mac", .string(d.mac)),
            ("model", .string(d.model)),
            ("sdk", .string(d.sdk)),
            ("mod", .string(d.mod)),
            ("serviceTime", .string(String(serviceTimeMilliseconds ?? timestampMilliseconds)))
        ]
        let outerBody = compact(outer, ascii: false)
        outer.append(("checkcode", .string(BydLoginCrypto.sha256Hex(outerBody))))
        return (innerJSON, compact(outer, ascii: false))
    }

    /// Full postSecure body: {"request": Wbsk.encode(compact(outerRequest))}.
    static func buildSecureBody(config: BydLoginConfig, outerRequest: String) throws -> String {
        let encoded = try BydWbsk.encryptEnvelope(outerRequest,
            innerKeyHex: BydWbskConstants.keyInnerEncrypt,
            innerIvHex: BydWbskConstants.ivInnerEncrypt,
            outerKeyHex: BydWbskConstants.keyOuterEncrypt,
            outerIvHex: BydWbskConstants.ivOuterEncrypt)
        return "{\"request\":\"\(encoded)\"}"
    }

    /// Decodes a postSecure response body {"response":"..."} and decrypts respondData.
    static func parseSecureResponse(_ body: String, password: String) throws -> [String: Any] {
        guard let rootData = body.data(using: .utf8),
              let root = try JSONSerialization.jsonObject(with: rootData) as? [String: Any],
              let response = root["response"] as? String else { throw BydLoginError.invalidResponse }
        let decoded = try BydWbsk.decryptEnvelope(response,
            outerKeyHex: BydWbskConstants.keyOuterDecrypt,
            innerKeyHex: BydWbskConstants.keyInnerDecrypt,
            outerIvHex: BydWbskConstants.ivOuterDecrypt)
        let cut = decoded.hasPrefix("F{") || decoded.hasPrefix("F[") ? String(decoded.dropFirst()) : decoded
        guard let data = cut.data(using: .utf8),
              var map = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw BydLoginError.invalidResponse }
        guard let rawCode = map["code"] else { throw BydLoginError.invalidResponse }
        let code = "\(rawCode)"
        guard code == "0" else { throw BydLoginError.business(code: code) }
        if let respond = map["respondData"] as? String, !respond.isEmpty {
            map["_inner"] = try JSONSerialization.jsonObject(with: Data(BydLoginCrypto.aes256CbcDecryptHex(respond, keyHex: BydLoginCrypto.pwdLoginKey(password)).utf8))
        }
        return map
    }

    /// Decrypts a signed (post-token) response: same Wbsk envelope, then AES/CBC with
    /// md5(encryToken) for respondData when present.
    static func parseSecureTokenResponse(_ body: String, contentKey: String) throws -> [String: Any] {
        guard let rootData = body.data(using: .utf8),
              let root = try JSONSerialization.jsonObject(with: rootData) as? [String: Any],
              let response = root["response"] as? String else { throw BydLoginError.invalidResponse }
        let decoded = try BydWbsk.decryptEnvelope(response,
            outerKeyHex: BydWbskConstants.keyOuterDecrypt,
            innerKeyHex: BydWbskConstants.keyInnerDecrypt,
            outerIvHex: BydWbskConstants.ivOuterDecrypt)
        let cut = decoded.hasPrefix("F{") || decoded.hasPrefix("F[") ? String(decoded.dropFirst()) : decoded
        guard let data = cut.data(using: .utf8),
              var map = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw BydLoginError.invalidResponse }
        if let respond = map["respondData"] as? String, !respond.isEmpty {
            let json = try BydLoginCrypto.aes256CbcDecryptHex(respond, keyHex: contentKey)
            map["_inner"] = try JSONSerialization.jsonObject(with: Data(json.utf8))
        }
        return map
    }

    /// Builds BydCloud.buildCnTokenOuterEnvelope byte order (including explicit null fields).
    static func buildTokenOuterEnvelope(session: BydLoginResponse, config: BydLoginConfig,
                                        inner: [(String, BydJsonValue)], timestampMilliseconds: Int64,
                                        identifierType explicitType: Int? = nil,
                                        serviceTimeMilliseconds: Int64? = nil) throws -> (outer: String, contentKey: String) {
        let ts = String(timestampMilliseconds)
        let contentKey = session.contentKey
        let encryData = try BydLoginCrypto.aes256CbcEncryptHex(compact(inner, ascii: true), keyHex: contentKey)
        let vin = inner.first(where: { $0.0 == "vin" })?.1.text ?? ""
        let hasVIN = !vin.isEmpty
        let type = explicitType ?? (hasVIN ? 0 : 2)
        let effective = session.effectiveIdentifier
        var signed = inner
        signed += [
            ("appChannel", .string(config.appChannel)),
            ("identifier", .string(effective)),
            ("identifierType", .number(String(type))),
            ("imeiMD5", .string(config.device.imeiMd5)),
            ("reqTimestamp", .string(ts)),
            ("targetBrand", .string(config.targetBrand)),
            ("vehicleBrand", .string(config.vehicleBrand))
        ]
        if hasVIN { signed.append(("objective", .string(vin))) }
        let sign = BydLoginCrypto.sha1Mixed(signString(signed, passwordMd5: session.signKey))
        var outer: [(String, BydJsonValue)] = [
            ("appChannel", .string(config.appChannel)),
            ("encryData", .string(encryData)),
            ("identifier", .string(effective)),
            ("identifierType", .number(String(type))),
            ("imeiMD5", .string(config.device.imeiMd5)),
            ("objective", hasVIN ? .string(vin) : .null),
            ("outModelTypes", .null),
            ("reqTimestamp", .string(ts)),
            ("sign", .string(sign)),
            ("softType", .null),
            ("targetBrand", .string(config.targetBrand)),
            ("vehicleBrand", .string(config.vehicleBrand)),
            ("version", .null),
            ("ostype", .string(config.device.ostype)),
            ("imei", .string(config.device.imei)),
            ("mac", .string(config.device.mac)),
            ("model", .string(config.device.model)),
            ("sdk", .string(config.device.sdk)),
            ("mod", .string(config.device.mod)),
            ("serviceTime", .string(String(serviceTimeMilliseconds ?? timestampMilliseconds)))
        ]
        let outerBody = compact(outer, ascii: false)
        outer.append(("checkcode", .string(BydLoginCrypto.sha256Hex(outerBody))))
        return (compact(outer, ascii: false), contentKey)
    }

    /// parseCnLoginResponse: decrypt respondData, extract token fields, apply user-id fallback.
    static func parseLogin(map: [String: Any], password: String) throws -> BydLoginResponse {
        let decrypted: [String: Any]
        if let inner = map["_inner"] as? [String: Any] {
            decrypted = inner
        } else if let respond = map["respondData"] as? String, !respond.isEmpty {
            let json = try BydLoginCrypto.aes256CbcDecryptHex(respond, keyHex: BydLoginCrypto.pwdLoginKey(password))
            guard let obj = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { throw BydLoginError.invalidEncoding }
            decrypted = obj
        } else { throw BydLoginError.invalidResponse }
        guard let token = decrypted["token"] as? [String: Any] else { throw BydLoginError.missingToken }
        func string(_ key: String, _ map: [String: Any]) -> String? {
            if let s = map[key] as? String { return s }
            if let n = map[key] as? NSNumber { return n.stringValue }
            return nil
        }
        let signToken = string("signToken", token) ?? ""
        var encryToken = string("encryToken", token) ?? ""
        if encryToken.isEmpty { encryToken = string("encryptToken", token) ?? "" }
        let superId = string("superId", token)
        var userId = ""
        if let relations = token["superBindRelationDtoMap"] as? [String: Any] {
            // BrandOverride.pickBrandValue prefers the first relation value with a
            // non-empty userId, then falls back to key "1", then any key.
            var firstWithUser: String?
            for (_, value) in relations {
                if let item = value as? [String: Any], let uid = string("userId", item), !uid.isEmpty {
                    firstWithUser = uid; break
                }
            }
            userId = firstWithUser ?? ""
            if userId.isEmpty, let one = relations["1"] as? [String: Any], let uid = string("userId", one) {
                userId = uid
            }
        }
        if userId.isEmpty { userId = superId ?? "" }
        guard !userId.isEmpty, !signToken.isEmpty, !encryToken.isEmpty else { throw BydLoginError.missingToken }
        return BydLoginResponse(userId: userId, signToken: signToken, encryToken: encryToken, superId: superId?.isEmpty == false ? superId : nil)
    }
}
