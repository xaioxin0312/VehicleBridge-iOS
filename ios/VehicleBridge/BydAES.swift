import Foundation

/// Pure-Swift AES-256 CBC + PKCS#7 (zero IV) used by the CN account login chain.
/// It exists so the same encryption path is exercisable in the Linux offline harness.
enum BydAES {
    private static let sbox: [UInt8] = [
        0x63,0x7c,0x77,0x7b,0xf2,0x6b,0x6f,0xc5,0x30,0x01,0x67,0x2b,0xfe,0xd7,0xab,0x76,
        0xca,0x82,0xc9,0x7d,0xfa,0x59,0x47,0xf0,0xad,0xd4,0xa2,0xaf,0x9c,0xa4,0x72,0xc0,
        0xb7,0xfd,0x93,0x26,0x36,0x3f,0xf7,0xcc,0x34,0xa5,0xe5,0xf1,0x71,0xd8,0x31,0x15,
        0x04,0xc7,0x23,0xc3,0x18,0x96,0x05,0x9a,0x07,0x12,0x80,0xe2,0xeb,0x27,0xb2,0x75,
        0x09,0x83,0x2c,0x1a,0x1b,0x6e,0x5a,0xa0,0x52,0x3b,0xd6,0xb3,0x29,0xe3,0x2f,0x84,
        0x53,0xd1,0x00,0xed,0x20,0xfc,0xb1,0x5b,0x6a,0xcb,0xbe,0x39,0x4a,0x4c,0x58,0xcf,
        0xd0,0xef,0xaa,0xfb,0x43,0x4d,0x33,0x85,0x45,0xf9,0x02,0x7f,0x50,0x3c,0x9f,0xa8,
        0x51,0xa3,0x40,0x8f,0x92,0x9d,0x38,0xf5,0xbc,0xb6,0xda,0x21,0x10,0xff,0xf3,0xd2,
        0xcd,0x0c,0x13,0xec,0x5f,0x97,0x44,0x17,0xc4,0xa7,0x7e,0x3d,0x64,0x5d,0x19,0x73,
        0x60,0x81,0x4f,0xdc,0x22,0x2a,0x90,0x88,0x46,0xee,0xb8,0x14,0xde,0x5e,0x0b,0xdb,
        0xe0,0x32,0x3a,0x0a,0x49,0x06,0x24,0x5c,0xc2,0xd3,0xac,0x62,0x91,0x95,0xe4,0x79,
        0xe7,0xc8,0x37,0x6d,0x8d,0xd5,0x4e,0xa9,0x6c,0x56,0xf4,0xea,0x65,0x7a,0xae,0x08,
        0xba,0x78,0x25,0x2e,0x1c,0xa6,0xb4,0xc6,0xe8,0xdd,0x74,0x1f,0x4b,0xbd,0x8b,0x8a,
        0x70,0x3e,0xb5,0x66,0x48,0x03,0xf6,0x0e,0x61,0x35,0x57,0xb9,0x86,0xc1,0x1d,0x9e,
        0xe1,0xf8,0x98,0x11,0x69,0xd9,0x8e,0x94,0x9b,0x1e,0x87,0xe9,0xce,0x55,0x28,0xdf,
        0x8c,0xa1,0x89,0x0d,0xbf,0xe6,0x42,0x68,0x41,0x99,0x2d,0x0f,0xb0,0x54,0xbb,0x16
    ]
    private static let inverseSbox: [UInt8] = {
        var t = [UInt8](repeating: 0, count: 256)
        for i in 0..<256 { t[Int(sbox[i])] = UInt8(i) }
        return t
    }()
    private static let rcon: [UInt8] = [0x01,0x02,0x04,0x08,0x10,0x20,0x40,0x80,0x1b,0x36,0x6c,0xd8,0xab,0x4d]

    private static func xtime(_ a: UInt8) -> UInt8 {
        ((a << 1) ^ ((a & 0x80) != 0 ? 0x1b : 0))
    }
    private static func mul(_ a: UInt8, _ b: UInt8) -> UInt8 {
        var result: UInt8 = 0, x = a, y = b
        for _ in 0..<8 {
            if y & 1 != 0 { result ^= x }
            x = xtime(x); y >>= 1
        }
        return result
    }

    private static func expandKey(_ key: [UInt8]) -> [UInt32] {
        let nk = key.count / 4
        let rounds = nk == 4 ? 10 : (nk == 6 ? 12 : 14)
        var w = [UInt32](repeating: 0, count: 4 * (rounds + 1))
        for i in 0..<nk {
            w[i] = UInt32(key[4 * i]) << 24 | UInt32(key[4 * i + 1]) << 16
                | UInt32(key[4 * i + 2]) << 8 | UInt32(key[4 * i + 3])
        }
        for i in nk..<w.count {
            var temp = w[i - 1]
            if i % nk == 0 {
                temp = (temp << 8) | (temp >> 24)
                temp = UInt32(sbox[Int((temp >> 24) & 0xFF)]) << 24
                    | UInt32(sbox[Int((temp >> 16) & 0xFF)]) << 16
                    | UInt32(sbox[Int((temp >> 8) & 0xFF)]) << 8
                    | UInt32(sbox[Int(temp & 0xFF)])
                temp ^= UInt32(rcon[i / nk - 1]) << 24
            } else if nk > 6 && i % nk == 4 {
                temp = UInt32(sbox[Int((temp >> 24) & 0xFF)]) << 24
                    | UInt32(sbox[Int((temp >> 16) & 0xFF)]) << 16
                    | UInt32(sbox[Int((temp >> 8) & 0xFF)]) << 8
                    | UInt32(sbox[Int(temp & 0xFF)])
            }
            w[i] = w[i - nk] ^ temp
        }
        return w
    }

    private static func addRoundKey(_ state: inout [UInt8], _ w: [UInt32], _ round: Int) {
        for i in 0..<16 {
            let word = w[round * 4 + i / 4]
            state[i] ^= UInt8((word >> UInt32(24 - 8 * (i % 4))) & 0xFF)
        }
    }

    private static func subBytes(_ s: inout [UInt8], _ box: [UInt8]) {
        for i in 0..<16 { s[i] = box[Int(s[i])] }
    }

    /// State is column-major: index = row + 4*column.
    private static func shiftRows(_ s: inout [UInt8]) {
        var t = [UInt8](repeating: 0, count: 16)
        for row in 0..<4 {
            for col in 0..<4 {
                t[row + 4 * col] = s[row + 4 * ((col + row) % 4)]
            }
        }
        s = t
    }

    private static func inverseShiftRows(_ s: inout [UInt8]) {
        var t = [UInt8](repeating: 0, count: 16)
        for row in 0..<4 {
            for col in 0..<4 {
                t[row + 4 * ((col + row) % 4)] = s[row + 4 * col]
            }
        }
        s = t
    }

    private static func mixColumns(_ s: inout [UInt8]) {
        for c in 0..<4 {
            let a0 = s[4 * c], a1 = s[4 * c + 1], a2 = s[4 * c + 2], a3 = s[4 * c + 3]
            s[4 * c] = xtime(a0) ^ xtime(a1) ^ a1 ^ a2 ^ a3
            s[4 * c + 1] = a0 ^ xtime(a1) ^ xtime(a2) ^ a2 ^ a3
            s[4 * c + 2] = a0 ^ a1 ^ xtime(a2) ^ xtime(a3) ^ a3
            s[4 * c + 3] = xtime(a0) ^ a0 ^ a1 ^ a2 ^ xtime(a3)
        }
    }

    private static func inverseMixColumns(_ s: inout [UInt8]) {
        for c in 0..<4 {
            let a0 = s[4 * c], a1 = s[4 * c + 1], a2 = s[4 * c + 2], a3 = s[4 * c + 3]
            s[4 * c] = mul(a0, 14) ^ mul(a1, 11) ^ mul(a2, 13) ^ mul(a3, 9)
            s[4 * c + 1] = mul(a0, 9) ^ mul(a1, 14) ^ mul(a2, 11) ^ mul(a3, 13)
            s[4 * c + 2] = mul(a0, 13) ^ mul(a1, 9) ^ mul(a2, 14) ^ mul(a3, 11)
            s[4 * c + 3] = mul(a0, 11) ^ mul(a1, 13) ^ mul(a2, 9) ^ mul(a3, 14)
        }
    }

    static func encryptBlock(_ input: [UInt8], key: [UInt8]) -> [UInt8] {
        let w = expandKey(key)
        let rounds = key.count == 16 ? 10 : (key.count == 24 ? 12 : 14)
        var s = input
        addRoundKey(&s, w, 0)
        for round in 1...rounds {
            subBytes(&s, sbox)
            shiftRows(&s)
            if round != rounds { mixColumns(&s) }
            addRoundKey(&s, w, round)
        }
        return s
    }

    static func decryptBlock(_ input: [UInt8], key: [UInt8]) -> [UInt8] {
        let w = expandKey(key)
        let rounds = key.count == 16 ? 10 : (key.count == 24 ? 12 : 14)
        var s = input
        addRoundKey(&s, w, rounds)
        for round in stride(from: rounds - 1, through: 1, by: -1) {
            inverseShiftRows(&s)
            subBytes(&s, inverseSbox)
            addRoundKey(&s, w, round)
            inverseMixColumns(&s)
        }
        inverseShiftRows(&s)
        subBytes(&s, inverseSbox)
        addRoundKey(&s, w, 0)
        return s
    }

    /// AES-ECB + PKCS#7, matching Android Cipher.getInstance("AES/ECB/PKCS5Padding").
    static func ecbEncrypt(data: Data, key: [UInt8]) -> Data {
        let padded = pkcs7(data)
        var out = [UInt8](repeating: 0, count: padded.count)
        for offset in stride(from: 0, to: padded.count, by: 16) {
            let block = Array(padded[offset..<(offset + 16)])
            let encrypted = encryptBlock(block, key: key)
            for i in 0..<16 { out[offset + i] = encrypted[i] }
        }
        return Data(out)
    }

    static func ecbDecrypt(data: Data, key: [UInt8]) -> Data? {
        guard data.count % 16 == 0 else { return nil }
        let bytes = Array(data)
        var out = [UInt8](repeating: 0, count: bytes.count)
        for offset in stride(from: 0, to: bytes.count, by: 16) {
            let block = Array(bytes[offset..<(offset + 16)])
            let decrypted = decryptBlock(block, key: key)
            for i in 0..<16 { out[offset + i] = decrypted[i] }
        }
        guard let pad = out.last, (1...16).contains(pad), out.count >= Int(pad),
              out.suffix(Int(pad)).allSatisfy({ $0 == pad }) else { return nil }
        return Data(out.dropLast(Int(pad)))
    }

    static func cbcEncrypt(_ data: Data, key: Data, iv: Data) -> Data {
        let padded = pkcs7(data)
        var out = [UInt8](repeating: 0, count: padded.count)
        var previous = [UInt8](iv)
        for offset in stride(from: 0, to: padded.count, by: 16) {
            var block = Array(padded[offset..<(offset + 16)])
            for i in 0..<16 { block[i] ^= previous[i] }
            previous = encryptBlock(block, key: Array(key))
            for i in 0..<16 { out[offset + i] = previous[i] }
        }
        return Data(out)
    }

    static func cbcDecrypt(_ data: Data, key: Data, iv: Data) -> Data? {
        guard data.count % 16 == 0 else { return nil }
        let bytes = Array(data)
        var out = [UInt8](repeating: 0, count: bytes.count)
        var previous = [UInt8](iv)
        for offset in stride(from: 0, to: bytes.count, by: 16) {
            let block = Array(bytes[offset..<(offset + 16)])
            let plain = decryptBlock(block, key: Array(key))
            for i in 0..<16 { out[offset + i] = plain[i] ^ previous[i] }
            previous = block
        }
        guard let pad = out.last, (1...16).contains(pad), out.count >= Int(pad) else { return nil }
        guard out.suffix(Int(pad)).allSatisfy({ $0 == pad }) else { return nil }
        return Data(out.dropLast(Int(pad)))
    }

    private static func pkcs7(_ data: Data) -> Data {
        let pad = 16 - data.count % 16
        var out = data
        out.append(contentsOf: [UInt8](repeating: UInt8(pad), count: pad))
        return out
    }
}
