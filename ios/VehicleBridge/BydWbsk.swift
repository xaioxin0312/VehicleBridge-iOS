import Foundation

/// Account-password (CN) cloud crypto recovered from the decompiled sample:
/// BydCrypto.pwdLoginKey/sha1Mixed/aesEncryptHex and Wbsk white-box envelope.
/// This is a source-level port with no network or Keychain side effects.
enum BydWbskError: Error, LocalizedError, Equatable {
    case invalidHex, invalidKeyBlob, unknownMode, invalidBase64, invalidPadding, cryptoFailed

    var errorDescription: String? {
        switch self {
        case .invalidHex: return "Invalid hexadecimal input."
        case .invalidKeyBlob: return "Invalid white-box key blob."
        case .unknownMode: return "Unknown white-box key mode."
        case .invalidBase64: return "Invalid canonical Base64."
        case .invalidPadding: return "Invalid PKCS#7 padding."
        case .cryptoFailed: return "Cryptographic operation failed."
        }
    }
}

/// A white-box key parsed exactly like Wbsk.parseWbcKey: mode = byte0 XOR byte3,
/// data[i-4] = blob[i] XOR blob[i % 3], key size from the recovered mode switch.
struct BydParsedWbcKey {
    let data: Data
    let keySizeBits: Int
    let numRounds: Int
    let isDecrypt: Bool
    let blockSize: Int
    let mode: Int
}

/// Table-driven white-box block/CBC and envelope codec, ported from Wbsk.
enum BydWbsk {
    private static let nibbleEncode: [UInt8] = [0, 8, 4, 12, 1, 9, 5, 13, 2, 10, 6, 14, 3, 11, 7, 15]
    private static let nibbleDecode: [UInt8] = [0, 4, 8, 12, 2, 6, 10, 14, 1, 5, 9, 13, 3, 7, 11, 15]
    private static let mysteryEncode: [UInt8] = [4, 6, 5, 7, 12, 14, 13, 15, 0, 2, 1, 3, 8, 10, 9, 11]

    private static let encRoundPicks: [[Int]] = [[0, 4, 8, 12], [5, 9, 13, 1], [10, 14, 2, 6], [15, 3, 7, 11]]
    private static let decRoundPicks: [[Int]] = [[0, 4, 8, 12], [13, 1, 5, 9], [10, 14, 2, 6], [7, 11, 15, 3]]
    private static let encFinalPicks: [Int] = [0, 5, 10, 15, 4, 9, 14, 3, 8, 13, 2, 7, 12, 1, 6, 11]
    private static let decFinalPicks: [Int] = [0, 13, 10, 7, 4, 1, 14, 11, 8, 5, 2, 15, 12, 9, 6, 3]

    static func parseKey(_ hex: String) throws -> BydParsedWbcKey {
        guard let blob = hexData(hex), blob.count >= 5 else { throw BydWbskError.invalidKeyBlob }
        let mode = Int(blob[0] ^ blob[3])
        let bits: Int
        switch mode {
        case 0, 1, 4, 5, 10, 11, 12, 13, 22, 23: bits = 128
        case 2, 3, 8, 9, 14, 15, 20, 21: bits = 192
        case 6, 7, 18, 19: bits = 64
        case 16, 17: bits = 256
        default: throw BydWbskError.unknownMode
        }
        var data = Data()
        for i in 4..<blob.count { data.append(blob[i] ^ blob[i % 3]) }
        return BydParsedWbcKey(data: data, keySizeBits: bits, numRounds: (bits >> 5) + 6,
                               isDecrypt: (mode & 1) != 0, blockSize: (6...7).contains(mode) || (18...19).contains(mode) ? 8 : 16, mode: mode)
    }

    private static func protXor(_ table: Data, _ a: UInt8, _ b: UInt8) -> UInt8 {
        let hi = table[Int((a & 0xF0) | (b >> 4))] & 0xF0
        let lo = table[Int(((a & 0x0F) << 4) | (b & 0x0F))] >> 4
        return hi | lo
    }

    private static func tableBytes(_ name: String) -> Data { Data(base64Encoded: name)! }
    private static func tableWords(_ name: String) -> [UInt32] {
        let d = Array(tableBytes(name))
        return (0..<256).map { i in
            let p = i * 4
            return UInt32(d[p]) | UInt32(d[p + 1]) << 8 | UInt32(d[p + 2]) << 16 | UInt32(d[p + 3]) << 24
        }
    }

    private static let decFinalXor = tableBytes(BydWbskTables.decFinalXorBase64)
    private static let decInitXor = tableBytes(BydWbskTables.decInitXorBase64)
    private static let decInvSbox = tableBytes(BydWbskTables.decInvSboxBase64)
    private static let decRoundXor = tableBytes(BydWbskTables.decRoundXorBase64)
    private static let decTd0 = tableWords(BydWbskTables.decTd0Base64)
    private static let decTd1 = tableWords(BydWbskTables.decTd1Base64)
    private static let decTd2 = tableWords(BydWbskTables.decTd2Base64)
    private static let decTd3 = tableWords(BydWbskTables.decTd3Base64)
    private static let encFinalXor = tableBytes(BydWbskTables.encFinalXorBase64)
    private static let encInitXor = tableBytes(BydWbskTables.encInitXorBase64)
    private static let encRoundXor = tableBytes(BydWbskTables.encRoundXorBase64)
    private static let encSbox = tableBytes(BydWbskTables.encSboxBase64)
    private static let encTe0 = tableWords(BydWbskTables.encTe0Base64)
    private static let encTe1 = tableWords(BydWbskTables.encTe1Base64)
    private static let encTe2 = tableWords(BydWbskTables.encTe2Base64)
    private static let encTe3 = tableWords(BydWbskTables.encTe3Base64)

    /// Returns a 16-byte block. Encryption uses getEnc* tables / picks; decryption uses getDec*.
    static func block(_ input: [UInt8], key: BydParsedWbcKey, decrypt: Bool) throws -> [UInt8] {
        guard input.count == 16 else { throw BydWbskError.cryptoFailed }
        guard key.data.count >= (key.numRounds + 1) * 16 else { throw BydWbskError.invalidKeyBlob }
        let initXor = decrypt ? decInitXor : encInitXor
        let roundXor = decrypt ? decRoundXor : encRoundXor
        let finalXor = decrypt ? decFinalXor : encFinalXor
        let sbox = decrypt ? decInvSbox : encSbox
        let words = decrypt ? [decTd0, decTd1, decTd2, decTd3] : [encTe0, encTe1, encTe2, encTe3]
        let picks = decrypt ? decRoundPicks : encRoundPicks
        let keyBytes = Array(key.data)
        var state = [UInt8](repeating: 0, count: 16)
        for i in 0..<16 { state[i] = protXor(initXor, input[i], keyBytes[i]) }
        for round in 1..<key.numRounds {
            var value = [UInt8](repeating: 0, count: 16)
            for n in 0..<4 {
                var part = [UInt8](repeating: 0, count: 16)
                let indexes = picks[n]
                for (slot, idx) in indexes.enumerated() {
                    let word = words[n][Int(state[idx])]
                    let p = slot * 4
                    part[p] = UInt8((word >> 24) & 0xFF)
                    part[p + 1] = UInt8((word >> 16) & 0xFF)
                    part[p + 2] = UInt8((word >> 8) & 0xFF)
                    part[p + 3] = UInt8(word & 0xFF)
                }
                if n == 0 { value = part }
                else { for i in 0..<16 { value[i] = protXor(roundXor, value[i], part[i]) } }
            }
            let base = round * 16
            for i in 0..<16 { state[i] = protXor(roundXor, value[i], keyBytes[base + i]) }
        }
        let finalIndexes = decrypt ? decFinalPicks : encFinalPicks
        var subbed = [UInt8](repeating: 0, count: 16)
        for i in 0..<16 { subbed[i] = sbox[Int(state[finalIndexes[i]])] }
        let finalBase = key.numRounds * 16
        for i in 0..<16 { subbed[i] = protXor(finalXor, subbed[i], keyBytes[finalBase + i]) }
        return subbed
    }

    static func cbc(_ input: Data, key: BydParsedWbcKey, iv: Data, decrypt: Bool) throws -> Data {
        guard input.count % 16 == 0, iv.count == 16 else { throw BydWbskError.cryptoFailed }
        let bytes = Array(input)
        var output = [UInt8](repeating: 0, count: bytes.count)
        var previous = Array(iv)
        for blockIndex in stride(from: 0, to: bytes.count, by: 16) {
            let block = Array(bytes[blockIndex..<(blockIndex + 16)])
            if decrypt {
                let plain = try self.block(block, key: key, decrypt: true)
                for i in 0..<16 { output[blockIndex + i] = plain[i] ^ previous[i] }
                previous = block
            } else {
                var mixed = [UInt8](repeating: 0, count: 16)
                for i in 0..<16 { mixed[i] = block[i] ^ previous[i] }
                previous = try self.block(mixed, key: key, decrypt: false)
                for i in 0..<16 { output[blockIndex + i] = previous[i] }
            }
        }
        return Data(output)
    }

    static func nibbleMap(_ input: Data, _ table: [UInt8]) -> Data {
        Data(input.map { (table[Int($0 >> 4)] << 4) | table[Int($0 & 0x0F)] })
    }
    static func inputEncode(_ input: Data) -> Data {
        Data(input.map { (mysteryEncode[Int($0 >> 4)] << 4) | mysteryEncode[Int($0 & 0x0F)] })
    }
    /// wbcOutputDecode applies nibbleEncode twice to every nibble.
    static func outputDecode(_ input: Data) -> Data {
        Data(input.map {
            let hi = nibbleEncode[Int(nibbleEncode[Int($0 >> 4)])]
            let lo = nibbleEncode[Int(nibbleEncode[Int($0 & 0x0F)])]
            return (hi << 4) | lo
        })
    }
    static func outputEncode(_ input: Data) -> Data {
        Data(input.map {
            let hi = nibbleDecode[Int(nibbleDecode[Int($0 >> 4)])]
            let lo = nibbleDecode[Int(nibbleDecode[Int($0 & 0x0F)])]
            return (hi << 4) | lo
        })
    }
    static func addPad(_ input: Data) -> Data {
        let pad = 16 - input.count % 16
        let encoded = (mysteryEncode[pad >> 4] << 4) | mysteryEncode[pad & 0x0F]
        var out = input
        out.append(contentsOf: [UInt8](repeating: encoded, count: pad))
        return out
    }
    static func stripPad(_ input: Data) -> Data {
        guard let last = input.last, (1...16).contains(last), input.count >= Int(last) else {
            return input
        }
        let suffix = input.suffix(Int(last))
        return suffix.allSatisfy { $0 == last } ? input.dropLast(Int(last)) : input
    }

    static func hexData(_ text: String) -> Data? {
        let trimmed = text.hasPrefix("0x") || text.hasPrefix("0X") ? String(text.dropFirst(2)) : text
        guard trimmed.count % 2 == 0 else { return nil }
        let bytes = Array(trimmed.utf8)
        func digit(_ c: UInt8) -> UInt8? {
            switch c { case 48...57: return c - 48; case 65...70: return c - 55; case 97...102: return c - 87; default: return nil }
        }
        var out = Data(capacity: bytes.count / 2)
        for i in stride(from: 0, to: bytes.count, by: 2) {
            guard let hi = digit(bytes[i]), let lo = digit(bytes[i + 1]) else { return nil }
            out.append((hi << 4) | lo)
        }
        return out
    }

    /// Wbsk.encode: inner envelope (mystery->pad->CBC->base64+encoded IV) wrapped again.
    static func encryptEnvelope(_ plaintext: String, innerKeyHex: String, innerIvHex: String,
                                outerKeyHex: String, outerIvHex: String) throws -> String {
        let innerKey = try parseKey(innerKeyHex)
        guard let innerIv = hexData(innerIvHex), innerIv.count == 16 else { throw BydWbskError.invalidHex }
        let innerInput = addPad(inputEncode(Data(plaintext.utf8)))
        let innerCbc = try cbc(innerInput, key: innerKey, iv: innerIv, decrypt: false)
        let innerB64 = Data(outputDecode(innerCbc).base64EncodedString().utf8)
        let encodedIv = outputDecode(innerIv)
        let outerKey = try parseKey(outerKeyHex)
        guard let outerIv = hexData(outerIvHex), outerIv.count == 16 else { throw BydWbskError.invalidHex }
        let envelope = addPad(inputEncode(innerB64 + encodedIv))
        let outerCbc = try cbc(envelope, key: outerKey, iv: outerIv, decrypt: false)
        return outputDecode(outerCbc).base64EncodedString()
    }

    /// Wbsk.decode: base64 -> nibble encode once -> append 256 zero bytes ->
    /// CBC decrypt -> nibble decode once -> strip outer pad -> split base64 payload /
    /// 16-byte IV -> inner CBC -> nibble decode once -> strip inner pad.
    static func decryptEnvelope(_ text: String, outerKeyHex: String, innerKeyHex: String,
                                outerIvHex: String) throws -> String {
        guard let raw = Data(base64Encoded: text) else { throw BydWbskError.invalidBase64 }
        let encoded = nibbleMap(raw, nibbleEncode)
        let outerKey = try parseKey(outerKeyHex)
        guard let outerIv = hexData(outerIvHex), outerIv.count == 16 else { throw BydWbskError.invalidHex }
        var padded = encoded
        padded.append(contentsOf: [UInt8](repeating: 0, count: 256))
        let outerPlain = try cbc(padded, key: outerKey, iv: outerIv, decrypt: true)
        guard outerPlain.count >= raw.count else { throw BydWbskError.invalidPadding }
        let decodedSlice = nibbleMap(Data(outerPlain.prefix(raw.count)), nibbleDecode)
        let outerStripped = stripPad(decodedSlice)
        guard outerStripped.count >= 16 else { throw BydWbskError.invalidPadding }
        let ivOffset = outerStripped.count - 16
        let innerB64 = String(decoding: outerStripped.prefix(ivOffset), as: UTF8.self)
        guard let innerRaw = Data(base64Encoded: innerB64) else { throw BydWbskError.invalidBase64 }
        // Wbsk.decryptEnvelope takes bArrL from the *outer CBC output before
        // nibbleDecode, at [outerStripped.count-16 ..< outerStripped.count].
        let innerIv = Data(outerPlain[ivOffset..<outerStripped.count])
        let innerKey = try parseKey(innerKeyHex)
        let innerEncoded = nibbleMap(innerRaw, nibbleEncode)
        let innerPlain = try cbc(innerEncoded, key: innerKey, iv: innerIv, decrypt: true)
        let stripped = stripPad(nibbleMap(Data(innerPlain.prefix(innerRaw.count)), nibbleDecode))
        guard let result = String(data: stripped, encoding: .utf8) else { throw BydWbskError.invalidPadding }
        return result
    }
}

