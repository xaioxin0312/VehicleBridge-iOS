import Foundation

/// Validates staged cloud material before it enters the existing, journalled DK transport.
/// It never guesses a missing slot or converts a cloud MAC to a peripheral UUID.
enum OfficialKeyBindingPreparation {
    enum BindingError: LocalizedError {
        case wrongFamily, missingKey, invalidKey, invalidSlot, slotMismatch, invalidPeripheral
        var errorDescription: String? {
            switch self {
            case .wrongFamily: return "本份授权材料为 Legacy；请使用对应的 Legacy 流程。"
            case .missingKey: return "这份授权尚未返回 DK 材料。"
            case .invalidKey: return "DK 材料须为严格的 16 字节十六进制。"
            case .invalidSlot: return "请明确填写 0 至 255 的钥匙编号。"
            case .slotMismatch: return "钥匙编号与本次官方材料中的编号不同。"
            case .invalidPeripheral: return "请先在本机扫描列表中明确选择蓝牙设备。"
            }
        }
    }

    struct Prepared {
        var keyJSON: Data
        let binding: OfficialCloudPeripheralBinding
    }

    static func prepare(material: BleCredentialSet, peripheralIdentifier: String,
                        explicitKeyNumber: String, boundAtMilliseconds: Int64) throws -> Prepared {
        guard material.family == .dk else { throw BindingError.wrongFamily }
        guard let key = material.dk, !key.isEmpty else { throw BindingError.missingKey }
        guard key.utf8.count == 32, key.utf8.allSatisfy({
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }) else { throw BindingError.invalidKey }
        guard !explicitKeyNumber.isEmpty,
              explicitKeyNumber.utf8.allSatisfy({ (48...57).contains($0) }),
              let slot = UInt8(explicitKeyNumber) else { throw BindingError.invalidSlot }
        if let supplied = material.keyNumber {
            guard let cloudSlot = UInt8(exactly: supplied) else { throw BindingError.invalidSlot }
            guard slot == cloudSlot else { throw BindingError.slotMismatch }
        }
        guard let peripheral = UUID(uuidString: peripheralIdentifier) else { throw BindingError.invalidPeripheral }
        let data = try JSONSerialization.data(withJSONObject: ["dkey": key, "keyNumber": Int(slot)], options: [.sortedKeys])
        return Prepared(keyJSON: data, binding: OfficialCloudPeripheralBinding(
            material: material, peripheralIdentifier: peripheral, boundAtMilliseconds: boundAtMilliseconds))
    }
}
