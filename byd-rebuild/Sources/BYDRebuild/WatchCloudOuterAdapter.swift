import Foundation

/// Binds the independently tested byte codec to the shared official-cloud client.
/// Formatting and device fields are completed before this adapter is called.
struct WatchCloudOuterAdapter: OfficialCloudOuterCodec {
    func seal(_ wrappedUTF8: Data, mode: OfficialCloudOuterMode) throws -> String {
        switch mode {
        case .f: return try WatchCloudNative.sealF(wrappedUTF8)
        case .s: throw OfficialCloudError.outerModeUnsupported
        }
    }

    func open(_ encoded: String) throws -> Data {
        guard encoded.first == "F" else { throw OfficialCloudError.outerModeUnsupported }
        return try WatchCloudNative.openF(encoded)
    }
}
