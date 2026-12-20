import Foundation

enum MQTTCertificateError: LocalizedError {
    case empty
    case tooLarge
    case malformedPEM
    case invalidBase64
    case invalidCertificate

    var errorDescription: String? {
        switch self {
        case .empty: return "证书内容为空"
        case .tooLarge: return "证书内容超过 64 KiB 上限"
        case .malformedPEM: return "证书需为完整 PEM 块（BEGIN/END CERTIFICATE）"
        case .invalidBase64: return "证书 Base64 内容无效"
        case .invalidCertificate: return "证书 DER 内容无效"
        }
    }
}

/// Certificate helpers used by the optional MQTT broker trust anchor setting.
/// PEM parsing is pure Foundation so it can be contract-tested off-device.
enum MQTLCertificate {
    static let maximumPEMBytes = 64 * 1024
    private static let beginMarker = "-----BEGIN CERTIFICATE-----"
    private static let endMarker = "-----END CERTIFICATE-----"

    static func derCertificates(fromPEM text: String) throws -> [Data] {
        let data = Data(text.utf8)
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MQTTCertificateError.empty
        }
        guard data.count <= maximumPEMBytes else { throw MQTTCertificateError.tooLarge }
        var results: [Data] = []
        var cursor = text.startIndex
        while let begin = text.range(of: beginMarker, range: cursor..<text.endIndex) {
            guard let end = text.range(of: endMarker, range: begin.upperBound..<text.endIndex) else {
                throw MQTTCertificateError.malformedPEM
            }
            let body = text[begin.upperBound..<end.lowerBound]
            let compact = body.components(separatedBy: .whitespacesAndNewlines).joined()
            guard !compact.isEmpty, let der = Data(base64Encoded: compact), !der.isEmpty else {
                throw MQTTCertificateError.invalidBase64
            }
            // DER certificates are ASN.1 SEQUENCE values (tag 0x30).
            guard der.first == 0x30 else { throw MQTTCertificateError.invalidCertificate }
            results.append(der)
            cursor = end.upperBound
        }
        guard !results.isEmpty else { throw MQTTCertificateError.malformedPEM }
        return results
    }
}

#if canImport(Security)
import Security

extension MQTLCertificate {
    static func secCertificates(fromDER data: [Data]) -> [SecCertificate] {
        data.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
    }

    /// Evaluates `trust` using only the supplied DER certificates as anchors.
    /// Returns false when no usable anchor survives parsing.
    static func evaluate(trust: SecTrust, anchorsDER: [Data]) -> Bool {
        let anchors = secCertificates(fromDER: anchorsDER)
        guard !anchors.isEmpty else { return false }
        let status = SecTrustSetAnchorCertificates(trust, anchors as CFArray)
        guard status == errSecSuccess else { return false }
        let onlyStatus = SecTrustSetAnchorCertificatesOnly(trust, true)
        guard onlyStatus == errSecSuccess else { return false }
        return SecTrustEvaluateWithError(trust, nil)
    }
}
#endif
