import Foundation

/// Native Swift/C interoperability checks. Compile with the production C object
/// and -import-objc-header ios/VehicleBridge/WatchCloudCodec.h.
/// No network or manufacturer session is used.
@main
struct WatchCloudNativeTest {
    private static var checks = 0

    static func require(_ value: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        if !value() { throw TestFailure(message: message) }
    }

    struct TestFailure: Error { let message: String }

    static func main() throws {
        let hello = Data("hello".utf8)
        let fixed = "FsFbBBn9/qw4cYEF9S1Jk6w=="
        let sealedHello = try WatchCloudNative.sealF(hello)
        let openedHello = try WatchCloudNative.openF(fixed)
        try require(sealedHello == fixed, "APK embedded hello encryption")
        try require(openedHello == hello, "APK embedded hello independent decryption")

        for size in [1, 15, 16, 17, 31, 32, 33, 255, 256, 257] {
            let plaintext = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 73 &+ 19) })
            let encoded = try WatchCloudNative.sealF(plaintext)
            let decoded = try WatchCloudNative.openF(encoded)
            try require(decoded == plaintext, "F block boundary \(size)")
        }
        for malformed in ["", "S" + String(fixed.dropFirst()), "F====", fixed + "\n", "Fé", "FYWJj"] {
            do {
                _ = try WatchCloudNative.openF(malformed)
                throw TestFailure(message: "Malformed envelope was accepted")
            } catch is WatchCloudNative.CodecError { checks += 1 }
        }
        do {
            _ = try WatchCloudNative.sealF(Data(repeating: 0, count: WatchCloudNative.maximumWrappedBytes + 1))
            throw TestFailure(message: "Over-limit plaintext was accepted")
        } catch WatchCloudNative.CodecError.inputLimit { checks += 1 }
        do {
            _ = try WatchCloudNative.openF(String(repeating: "F", count: WatchCloudNative.maximumEnvelopeBytes + 1))
            throw TestFailure(message: "Over-limit envelope was accepted")
        } catch WatchCloudNative.CodecError.inputLimit { checks += 1 }
        print("WatchCloudNativeTest: PASS (\(checks) native Swift/C checks; no network, account, or vehicle)")
    }
}
