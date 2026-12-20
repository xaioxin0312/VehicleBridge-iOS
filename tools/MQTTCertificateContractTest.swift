import Foundation

@main
struct MQTTCertificateContractTest {
    static func main() {
        var checks = 0
        func check(_ condition: Bool, _ label: String) {
            checks += 1
            if !condition { fatalError("\(label): check failed") }
        }
        func rejects(_ text: String, _ label: String) {
            do {
                _ = try MQTLCertificate.derCertificates(fromPEM: text)
                fatalError("\(label): expected rejection")
            } catch { checks += 1 }
        }

        // DER bytes 30 03 02 01 01 (ASN.1 SEQUENCE) encoded as base64.
        let body = "MAMCAQE="
        let block = "-----BEGIN CERTIFICATE-----\n\(body)\n-----END CERTIFICATE-----"
        let parsed = try! MQTLCertificate.derCertificates(fromPEM: block)
        check(parsed == [Data([0x30, 0x03, 0x02, 0x01, 0x01])], "single PEM block decodes to DER")

        let two = try! MQTLCertificate.derCertificates(fromPEM: "custom comment\n" + block + "\n\n" + block)
        check(two.count == 2 && two[0] == two[1], "multiple blocks and preamble text are accepted")

        let wrapped = "-----BEGIN CERTIFICATE-----\nMA MC AQE=\n-----END CERTIFICATE-----"
        check((try? MQTLCertificate.derCertificates(fromPEM: wrapped))?.first == parsed[0],
              "whitespace inside base64 body is ignored")

        rejects("", "empty text")
        rejects("   \n\t", "whitespace only")
        rejects("random text", "no PEM block")
        rejects("-----BEGIN CERTIFICATE-----\n\(body)\n", "missing END marker")
        rejects("-----BEGIN CERTIFICATE-----\n!!!!\n-----END CERTIFICATE-----", "invalid base64")
        rejects("-----BEGIN CERTIFICATE-----\n\n-----END CERTIFICATE-----", "empty base64 body")
        rejects("-----BEGIN CERTIFICATE-----\nBAEA\n-----END CERTIFICATE-----", "non-SEQUENCE DER")
        rejects(String(repeating: "A", count: MQTLCertificate.maximumPEMBytes + 1), "oversized input")

        print("PASS MQTT certificate contract checks=\(checks)")
    }
}
