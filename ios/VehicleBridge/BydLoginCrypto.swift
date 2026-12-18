import Foundation
#if canImport(CommonCrypto)
import CommonCrypto
#endif

/// CN account login primitives ported from BydCrypto/BydCloud. No network or persistence.
enum BydLoginCrypto {
    static func md5Hex(_ text: String, uppercase: Bool = true) -> String {
        let s = hex(BydHash.md5(Array(text.utf8)))
        return uppercase ? s.uppercased() : s
    }

    static func pwdLoginKey(_ password: String) -> String { md5Hex(md5Hex(password)) }

    static func sha1Mixed(_ text: String) -> String {
        let digest = BydHash.sha1(Array(text.utf8))
        var s = ""
        for (index, byte) in digest.enumerated() {
            let pair = String(format: "%02x", byte)
            s += index % 2 == 0 ? pair.uppercased() : pair
        }
        var out = ""
        for (index, ch) in s.enumerated() where !(ch == "0" && index % 2 == 0) { out.append(ch) }
        return out
    }

    static func sha256Hex(_ text: String) -> String { hex(BydHash.sha256(Array(text.utf8))) }

    static func hex(_ bytes: [UInt8]) -> String {
        let digits = Array("0123456789abcdef".utf8)
        return String(decoding: bytes.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 0x0F)]] }, as: UTF8.self)
    }

#if canImport(CommonCrypto)
    /// AES-256-CBC/PKCS7 with zero IV, matching BydCrypto.aesEncryptHex/aesDecryptUtf8.
    static func aes256CbcEncryptHex(_ plaintext: String, keyHex: String) throws -> String {
        let output = try aes(Data(plaintext.utf8), key: try aesKey(keyHex), operation: CCOperation(kCCEncrypt))
        return hex(Array(output))
    }

    static func aes256CbcDecryptHex(_ cipherHex: String, keyHex: String) throws -> String {
        guard let data = BydWbsk.hexData(cipherHex), data.count % 16 == 0 else { throw BydWbskError.invalidHex }
        let output = try aes(data, key: try aesKey(keyHex), operation: CCOperation(kCCDecrypt))
        guard let text = String(data: output, encoding: .utf8) else { throw BydWbskError.cryptoFailed }
        return text
    }

    private static func aes(_ input: Data, key: Data, operation: CCOperation) throws -> Data {
        let iv = Data(repeating: 0, count: 16)
        let capacity = input.count + 32
        var out = Data(count: capacity)
        var written = 0
        let keySize = key.count == 16 ? kCCKeySizeAES128 : (key.count == 24 ? kCCKeySizeAES192 : kCCKeySizeAES256)
        let status = out.withUnsafeMutableBytes { destination in
            input.withUnsafeBytes { source in
                key.withUnsafeBytes { keyBytes in
                    iv.withUnsafeBytes { ivBytes in
                        CCCrypt(operation, CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                                keyBytes.baseAddress, keySize, ivBytes.baseAddress,
                                source.baseAddress, input.count, destination.baseAddress, capacity, &written)
                    }
                }
            }
        }
        guard status == kCCSuccess else { throw BydWbskError.cryptoFailed }
        return out.prefix(written)
    }
#else
    /// Portable fallback used by the Linux offline harness (same AES CBC/PKCS7 output).
    static func aes256CbcEncryptHex(_ plaintext: String, keyHex: String) throws -> String {
        guard let key = BydWbsk.hexData(keyHex), [16, 24, 32].contains(key.count) else { throw BydWbskError.invalidHex }
        let output = BydAES.cbcEncrypt(Data(plaintext.utf8), key: key, iv: Data(repeating: 0, count: 16))
        return hex(Array(output))
    }
    static func aes256CbcDecryptHex(_ cipherHex: String, keyHex: String) throws -> String {
        guard let data = BydWbsk.hexData(cipherHex), data.count % 16 == 0,
              let key = BydWbsk.hexData(keyHex), [16, 24, 32].contains(key.count) else { throw BydWbskError.invalidHex }
        guard let output = BydAES.cbcDecrypt(data, key: key, iv: Data(repeating: 0, count: 16)),
              let text = String(data: output, encoding: .utf8) else { throw BydWbskError.cryptoFailed }
        return text
    }
#endif

    private static func aesKey(_ hexKey: String) throws -> Data {
        guard let key = BydWbsk.hexData(hexKey), [16, 24, 32].contains(key.count) else { throw BydWbskError.invalidHex }
        return key
    }
}
