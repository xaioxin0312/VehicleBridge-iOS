import Foundation

// Instantiated by the model and called only on the transport's main session queue.
// This adapter owns derived session material, not a persistent DK copy.
@objc final class VehicleVerifiedCodec: NSObject, SKLegacyCodec {
    private var session: VerifiedDkProtocol.Session?
    private let stream = VerifiedDkProtocol.NotificationStream()
    private let legacy = VehicleLegacyCodec()
    fileprivate var legacyMode = false

    var sessionValid: Bool { legacyMode ? legacy.sessionValid : session?.isValid == true }
    func wakeFrame() -> Data { Data(VerifiedDkProtocol.wakeFrame()) }

    func randomFrame(random: Data, keyNumber: UInt8) -> Data? {
        guard let frame = try? VerifiedDkProtocol.appRandomFrame(appRandom: Array(random), keyNumber: keyNumber) else { return nil }
        return Data(frame)
    }

    func beginSession(dkey: Data, carRandom: Data, appRandom: Data) -> Bool {
        clearSession()
        legacyMode = false
        var ownedKey = Array(dkey)
        defer { for i in ownedKey.indices { ownedKey[i] = 0 } }
        do {
            session = try VerifiedDkProtocol.Session(dk: ownedKey, carRandom: Array(carRandom), appRandom: Array(appRandom))
            return sessionValid
        } catch { return false }
    }

    func beginLegacySession(uid: Data, password14: Data, nowMs: UInt64) -> Bool {
        clearSession()
        let ok = legacy.beginLegacySession(uid: uid, password14: password14, nowMs: nowMs)
        legacyMode = ok
        return ok
    }

    func pollLegacyFrame(nowMs: UInt64) -> [String: Any]? {
        legacyMode ? legacy.pollLegacyFrame(nowMs: nowMs) : nil
    }

    func legacyWriteCompleted(sequence: UInt32, success: Bool, nowMs: UInt64) -> Bool {
        legacy.legacyWriteCompleted(sequence: sequence, success: success, nowMs: nowMs)
    }

    func legacyTick(nowMs: UInt64) -> Bool { legacy.legacyTick(nowMs: nowMs) }

    func queueLegacyControl(command: UInt8, serial: UInt16, operationID: UInt64,
                            timeoutMs: UInt32, nowMs: UInt64) -> Bool {
        legacy.queueLegacyControl(command: command, serial: serial, operationID: operationID,
                                  timeoutMs: timeoutMs, nowMs: nowMs)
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
        if legacyMode { return legacy.consumeNotification(data) }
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
            if notification.raw[0] == 0xA5, notification.raw[1] == 0x5A,
               let status = try? VerifiedDkProtocol.parseVehicleStatus(notification) {
                return ["kind": "status",
                        "closuresClosed": status.allClosuresClosed,
                        "locksLocked": status.allDoorLocksLocked,
                        "locksUnlocked": status.allDoorLocksUnlocked,
                        "powerGearRaw": status.powerGearRaw,
                        "frontLeftDoor": status.frontLeftDoor, "frontRightDoor": status.frontRightDoor,
                        "rearLeftDoor": status.rearLeftDoor, "rearRightDoor": status.rearRightDoor,
                        "tailgate": status.tailgate, "hood": status.hood,
                        "frontLeftLock": status.frontLeftLock, "frontRightLock": status.frontRightLock,
                        "rearLeftLock": status.rearLeftLock, "rearRightLock": status.rearRightLock,
                        "tailgateLock": status.tailgateLock]
            }
            return nil
        }
    }

    func resetNotificationStream() {
        if legacyMode { legacy.resetNotificationStream() } else { stream.reset() }
    }
    func clearSession() {
        session?.clear(); session = nil; stream.reset(); legacy.clearSession(); legacyMode = false
    }
    deinit { clearSession() }
}
