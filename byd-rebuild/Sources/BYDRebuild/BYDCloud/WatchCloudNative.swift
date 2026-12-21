import Foundation

/// Thin, bounded C interop. Business JSON, WatchPy ordering, device fields,
/// checkcode and the inner AES/HMAC envelope belong to OfficialCloudCrypto.
/// Only the independently recovered F envelope is exposed here.
enum WatchCloudNative {
    static let maximumWrappedBytes = 1_048_576
    static let maximumEnvelopeBytes = 1_398_125

    enum CodecError: LocalizedError, Equatable {
        case inputLimit
        case rejected(Int)
        case invalidOutput

        var errorDescription: String? {
            switch self {
            case .inputLimit: return "官方云加密报文超过本机长度上限。"
            case .rejected(let code): return "官方云加密报文校验失败（代码 \(code)）。"
            case .invalidOutput: return "官方云加密模块返回了异常长度或编码。"
            }
        }
    }

    static func sealF(_ alreadyWrappedUTF8: Data) throws -> String {
        guard alreadyWrappedUTF8.count <= maximumWrappedBytes else { throw CodecError.inputLimit }
        var capacity = 0
        let capacityStatus = watch_cloud_encoded_capacity(alreadyWrappedUTF8.count, &capacity)
        guard capacityStatus == WATCH_CLOUD_OK else { throw rejected(capacityStatus) }
        guard capacity > 1, capacity <= maximumEnvelopeBytes + 1 else { throw CodecError.invalidOutput }
        var output = [CChar](repeating: 0, count: capacity)
        defer { output.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) } }
        var length = 0
        let status = alreadyWrappedUTF8.withUnsafeBytes { input in
            output.withUnsafeMutableBufferPointer { buffer in
                watch_cloud_encode_f(input.bindMemory(to: UInt8.self).baseAddress,
                                     alreadyWrappedUTF8.count, buffer.baseAddress,
                                     buffer.count, &length)
            }
        }
        guard status == WATCH_CLOUD_OK else { throw rejected(status) }
        guard length > 1, length < capacity, output[length] == 0 else { throw CodecError.invalidOutput }
        let bytes = output.prefix(length).map { UInt8(bitPattern: $0) }
        guard bytes.first == UInt8(ascii: "F"), let envelope = String(bytes: bytes, encoding: .ascii) else {
            throw CodecError.invalidOutput
        }
        return envelope
    }

    static func openF(_ envelope: String) throws -> Data {
        let bytes = Array(envelope.utf8)
        guard bytes.count <= maximumEnvelopeBytes else { throw CodecError.inputLimit }
        // The decoded ciphertext is no longer than its ASCII envelope. Supplying
        // this bound avoids decrypting twice merely to query the plaintext size.
        var output = [UInt8](repeating: 0, count: max(1, bytes.count))
        defer { output.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) } }
        let input = bytes.map { CChar(bitPattern: $0) }
        var length = 0
        let status = input.withUnsafeBufferPointer { encoded in
            output.withUnsafeMutableBufferPointer { decoded in
                watch_cloud_decode_f(encoded.baseAddress, encoded.count,
                                     decoded.baseAddress, decoded.count, &length)
            }
        }
        guard status == WATCH_CLOUD_OK else { throw rejected(status) }
        guard length <= maximumWrappedBytes, length <= output.count else { throw CodecError.invalidOutput }
        return Data(output.prefix(length))
    }

    private static func rejected(_ status: WatchCloudStatus) -> CodecError {
        .rejected(Int(status.rawValue))
    }
}
