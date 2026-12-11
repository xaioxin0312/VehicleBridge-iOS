import Foundation

// Instantiated by the model and called only on the transport's main session queue.
// This adapter owns derived session material, not a persistent DK copy.
@objc final class VehicleVerifiedCodec: NSObject, SKVerifiedCodec {
    private var session: VerifiedDkProtocol.Session?
    private let stream = VerifiedDkProtocol.NotificationStream()

    var sessionValid: Bool { session?.isValid == true }
    func wakeFrame() -> Data { Data(VerifiedDkProtocol.wakeFrame()) }

    func randomFrame(random: Data, keyNumber: UInt8) -> Data? {
        guard let frame = try? VerifiedDkProtocol.appRandomFrame(appRandom: Array(random), keyNumber: keyNumber) else { return nil }
        return Data(frame)
    }

    func beginSession(dkey: Data, carRandom: Data, appRandom: Data) -> Bool {
        clearSession()
        var ownedKey = Array(dkey)
        defer { for i in ownedKey.indices { ownedKey[i] = 0 } }
        do {
            session = try VerifiedDkProtocol.Session(dk: ownedKey, carRandom: Array(carRandom), appRandom: Array(appRandom))
            return sessionValid
        } catch { return false }
    }

    func authenticationFrame() -> Data? {
        guard let session, let frame = try? session.authFrame() else { return nil }
        return Data(frame)
    }

    func controlFrame(command: UInt8, counter: UInt16) -> Data? {
        guard let session, let parsed = VerifiedDkProtocol.Command(rawValue: command),
              let frame = try? session.controlFrame(command: parsed, counter: counter) else { return nil }
        return Data(frame)
    }

    func consumeNotification(_ data: Data) -> [[AnyHashable: Any]]? {
        guard let notifications = try? stream.feed(Array(data)) else { return nil }
        return notifications.compactMap { notification -> [AnyHashable: Any]? in
            if let random = try? VerifiedDkProtocol.parseVehicleRandom(notification) {
                return ["kind": "random", "accepted": random.permitsAuthAttempt,
                        "carRandom": Data(random.random)]
            }
            if let result = try? VerifiedDkProtocol.parseAuthResult(notification) {
                return ["kind": "auth", "result": result]
            }
            if let reply = try? VerifiedDkProtocol.parseControlReply(notification) {
                return ["kind": "control", "command": reply.echoedCommand, "result": reply.result]
            }
            if let status = try? VerifiedDkProtocol.parseVehicleStatus(notification) {
                return ["kind": "status", "closuresClosed": status.allClosuresClosed,
                        "locksLocked": status.allDoorLocksLocked,
                        "locksUnlocked": status.allDoorLocksUnlocked,
                        "powerGearRaw": status.powerGearRaw]
            }
            return nil
        }
    }

    func resetNotificationStream() { stream.reset() }
    func clearSession() { session?.clear(); session = nil; stream.reset() }
    deinit { clearSession() }
}
