import Foundation

/// Exact phone-APK constants, not inferred from vehicle name or advertising.
/// phone-focus-disassembly:28353, 31043, 31083, 29444, 29839.
enum OriginalBydKeyProfile {
    static let serviceUUID = "42594420-4155-544F-E0A9-E50E24DCCA9E"
    static let writeUUID = "42590002-4155-544F-E0A9-E50E24DCCA9E"
    static let notifyUUID = "42590003-4155-544F-E0A9-E50E24DCCA9E"
    static let observedInitialCounter: UInt16 = 1

    enum ProfileError: Error { case invalidPeripheral, invalidCounter }

    /// A complete, unambiguous read-only inventory is required. The APK's
    /// cross-service/prefix fallback is deliberately not used to select a peer.
    static func matches(services: [NSDictionary], complete: Bool) -> Bool {
        guard complete else { return false }
        let matching = services.filter { uuid($0["uuid"]) == serviceUUID }
        guard matching.count == 1,
              let characteristics = matching[0]["characteristics"] as? [NSDictionary] else { return false }
        let writes = characteristics.filter { uuid($0["uuid"]) == writeUUID }
        let notifications = characteristics.filter { uuid($0["uuid"]) == notifyUUID }
        guard writes.count == 1, notifications.count == 1,
              let writeProperties = writes[0]["properties"] as? NSNumber,
              let notifyProperties = notifications[0]["properties"] as? NSNumber else { return false }
        return writeProperties.uint64Value & 0x08 != 0 && notifyProperties.uint64Value & 0x10 != 0
    }

    static func explicitCounter(_ text: String) throws -> UInt16 {
        guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }),
              let value = UInt16(text) else { throw ProfileError.invalidCounter }
        return value
    }

    static func targetJSON(peripheralIdentifier: String, nextCounter: UInt16) throws -> Data {
        guard let peripheral = UUID(uuidString: peripheralIdentifier) else { throw ProfileError.invalidPeripheral }
        let object: [String: Any] = [
            "peripheralIdentifier": peripheral.uuidString,
            "serviceUUID": serviceUUID, "writeUUID": writeUUID, "notifyUUID": notifyUUID,
            "nextCounter": Int(nextCounter), "protocolFamily": "dkey",
            "crcRule": "crc8-poly07-init00-noreflect-xor00-range0to16",
            "derivationRule": "sha256-dk16-car8-app8-split16-16",
            "txFraming": "tx-5bb5-aes128ecb-cmac4-xor-car-app-f5fa",
            "rxFraming": "rx-a55a-or-b55b-20-crc17-f5fa"
        ]
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    static func legacyTargetJSON(peripheralIdentifier: String) throws -> Data {
        guard let peripheral = UUID(uuidString: peripheralIdentifier) else { throw ProfileError.invalidPeripheral }
        let object: [String: Any] = [
            "peripheralIdentifier": peripheral.uuidString,
            "serviceUUID": serviceUUID, "writeUUID": writeUUID, "notifyUUID": notifyUUID,
            "protocolFamily": "legacy",
            "crcRule": "crc8-poly07-init00-noreflect-xor00-range0to16",
            "derivationRule": "legacy-tea4-ka-modpow-crc32",
            "txFraming": "tx-5bb5-tea128-20-crc17-f5fa",
            "rxFraming": "rx-a55a-or-b55b-20-crc17-f5fa"
        ]
        return try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    private static func uuid(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        return UUID(uuidString: text)?.uuidString
    }
}
