import Foundation

// macOS, from the repository root (compiles the PRODUCTION source directly):
// xcrun swiftc -O -parse-as-library ios/VehicleBridge/VerifiedDkProtocol.swift \
//   tools/VerifiedDkProtocolTest.swift -o /tmp/verified-dk-test
// /tmp/verified-dk-test protocol-lab/java/tests/vectors/golden-frames.properties \
//   protocol-lab/dk-wire/tests/wire-vectors.properties
// Public synthetic fixtures only. This executable does not access BLE or a vehicle.

private typealias DK = VerifiedDkProtocol

private struct FixtureFailure: Error, CustomStringConvertible {
    let description: String
}

@main
struct VerifiedDkProtocolTest {
    static func main() throws {
        guard CommandLine.arguments.count == 3 else {
            throw FixtureFailure(description: "Expected auth-golden and wire-vector properties paths.")
        }
        let auth = try loadProperties(CommandLine.arguments[1])
        let wire = try loadProperties(CommandLine.arguments[2])
        var checks = FixtureChecks()
        try checks.run(auth: auth, wire: wire)
        print("PASS: \(checks.count) Swift production-source offline assertions")
        print("Public synthetic bytes only; no BLE, cloud, or vehicle execution.")
    }
}

private struct FixtureChecks {
    private(set) var count = 0

    mutating func check(_ name: String, _ condition: Bool) throws {
        guard condition else { throw FixtureFailure(description: name) }
        count += 1
    }

    mutating func same(_ name: String, _ expected: [UInt8], _ actual: [UInt8]) throws {
        try check(name, expected == actual)
    }

    mutating func rejects(_ name: String, expected: DK.Failure? = nil,
                          _ action: () throws -> Void) throws {
        do {
            try action()
        } catch let failure as DK.Failure {
            if let expected = expected { try check(name, failure == expected) }
            else { count += 1 }
            return
        }
        throw FixtureFailure(description: "Expected typed failure: \(name)")
    }

    mutating func run(auth: [String: String], wire: [String: String]) throws {
        try check("auth fixture format", auth["format"] == "vehiclebridge-dk-auth-golden-v1")
        try check("wire fixture format", wire["format"] == "vehiclebridge-dk-wire-v1")
        try primitives()
        try authentication(auth)
        let dk = try bytes("dk", wire), car = try bytes("car", wire), app = try bytes("app", wire)
        try parameters(dk: dk, car: car, app: app)
        try wireFrames(wire, dk: dk, car: car, app: app)
        try statuses(wire)
        try fragments(wire)
    }

    private mutating func primitives() throws {
        try same("AES FIPS 197 C.1", hex("69C4E0D86A7B0430D8CDB78070B4C55A"),
                 DK.aes128(key: hex("000102030405060708090A0B0C0D0E0F"),
                           block: hex("00112233445566778899AABBCCDDEEFF")))
        try same("SHA256 empty", hex("E3B0C44298FC1C149AFBF4C8996FB92427AE41E4649B934CA495991B7852B855"),
                 DK.sha256([]))
        let key = try hex("2B7E151628AED2A6ABF7158809CF4F3C")
        let message = try hex("6BC1BEE22E409F96E93D7E117393172A" +
                              "AE2D8A571E03AC9C9EB76FAC45AF8E51" +
                              "30C81C46A35CE411E5FBC1191A0A52EF" +
                              "F69F2445DF4F9B17AD2B417BE66C3710")
        let vectors = [(0, "BB1D6929E95937287FA37D129B756746"),
                       (16, "070A16B46B4D4144F79BDD9DD04A287C"),
                       (40, "DFA66747DE9AE63030CA32611497C827"),
                       (64, "51F0BEBF7E3B9D92FC49741779363CFE")]
        for (length, tag) in vectors {
            try same("RFC4493 \(length)", hex(tag),
                     DK.cmac(key: key, message: Array(message.prefix(length))))
        }
    }

    private mutating func authentication(_ properties: [String: String]) throws {
        let names = try required("cases", properties).split(separator: ",").map(String.init)
        try check("four auth goldens", names.count == 4)
        for name in names {
            let dk = try DK.decodeDkHex(required(name + ".dk", properties))
            let car = try bytes(name + ".car", properties), app = try bytes(name + ".app", properties)
            let expected = try bytes(name + ".frame", properties)
            let actual = try DK.buildAuth(dk: dk, carRandom: car, appRandom: app)
            try same("auth golden \(name)", expected, actual)
            try same("auth sha256 \(name)", bytes(name + ".frameSha256", properties), DK.sha256(actual))
            try check("auth framing \(name)", actual.count == 20 && Array(actual.prefix(2)) == [0x5B, 0xB5]
                      && Array(actual.suffix(2)) == [0xF5, 0xFA])
            let session = try DK.Session(dk: dk, carRandom: car, appRandom: app)
            try check("session initialized \(name)", session.isValid)
            try same("session auth \(name)", expected, session.authFrame())
            var changed = actual
            changed[2] ^= 1
            try same("output value isolation \(name)", expected, session.authFrame())
            try check("changed output independent \(name)", changed != expected)
            session.clear()
            try check("cleared state \(name)", !session.isValid)
            try rejects("cleared auth \(name)", expected: .sessionCleared) { _ = try session.authFrame() }
            try rejects("cleared control \(name)", expected: .sessionCleared) {
                _ = try session.controlFrame(command: .lock, counter: 0)
            }
            session.clear()
            try check("idempotent clear \(name)", !session.isValid)
        }
    }

    private mutating func parameters(dk: [UInt8], car: [UInt8], app: [UInt8]) throws {
        for length in [0, 1, 8, 15, 17, 24, 32, 64] {
            try rejects("DK length \(length)", expected: .invalidLength(field: "DK", expected: 16, actual: length)) {
                _ = try DK.buildAuth(dk: [UInt8](repeating: 0, count: length), carRandom: car, appRandom: app)
            }
        }
        for length in [0, 1, 7, 9, 16] {
            let bad = [UInt8](repeating: 0, count: length)
            try rejects("car random length \(length)") { _ = try DK.buildAuth(dk: dk, carRandom: bad, appRandom: app) }
            try rejects("app random length \(length)") { _ = try DK.buildAuth(dk: dk, carRandom: car, appRandom: bad) }
            try rejects("app frame random length \(length)") { _ = try DK.appRandomFrame(appRandom: bad, keyNumber: 0) }
        }
        let valid = "0123456789ABCDEF0123456789ABCDEF"
        let malformed = ["", " ", String(valid.dropFirst()), valid + "0", valid + valid,
                         " " + valid, valid + " ", "0x" + valid,
                         "G" + String(valid.dropFirst()), String(valid.dropLast()) + "g",
                         "0123456789ABCDE:0123456789ABCDEF",
                         "0123456789ABCDE 0123456789ABCDEF",
                         "０" + String(valid.dropFirst()), "٠" + String(valid.dropFirst()),
                         "0123456789ABCDE\n0123456789ABCDEF"]
        for text in malformed {
            try rejects("strict ASCII DK text", expected: .invalidDkHex) { _ = try DK.decodeDkHex(text) }
        }
        try same("mixed-case DK", dk, DK.decodeDkHex("0123456789aBcDeF0123456789AbCdEf"))
        for length in [0, 7, 9] {
            try rejects("control extra length \(length)") {
                _ = try DK.buildControl(dk: dk, carRandom: car, appRandom: app, command: .lock,
                                        counter: 0, extra8: [UInt8](repeating: 0, count: length))
            }
        }
        for (offset, length) in [(-1, 1), (0, -1), (3, 0), (1, 2), (1, Int.max)] {
            try rejects("CRC range", expected: .invalidCrcRange) {
                _ = try DK.crc8([0, 0], offset: offset, length: length)
            }
        }
        try check("UInt16 input lower boundary", UInt16(exactly: -1) == nil)
        try check("UInt16 input upper boundary", UInt16(exactly: 65536) == nil)
        try rejects("AES short key") { _ = try DK.aes128(key: [0], block: [UInt8](repeating: 0, count: 16)) }
        try rejects("AES short block") { _ = try DK.aes128(key: dk, block: [0]) }
        try rejects("CMAC short key") { _ = try DK.cmac(key: [0], message: []) }
    }

    private mutating func wireFrames(_ properties: [String: String], dk: [UInt8],
                                     car: [UInt8], app: [UInt8]) throws {
        try same("wake", bytes("wake", properties), DK.wakeFrame())
        try check("CRC standard check value", try DK.crc8(Array("123456789".utf8), offset: 0, length: 9) == 0xF4)
        try check("CRC empty", try DK.crc8([], offset: 0, length: 0) == 0)
        for key in [UInt8(0), 1, 255] {
            let frame = try DK.appRandomFrame(appRandom: app, keyNumber: key)
            try same("app random \(key)", bytes("app\(key)", properties), frame)
            for length in [16, 17] {
                let decimal = try required("app\(key).crc\(length)", properties)
                try check("CRC length \(length)/key \(key)",
                          String(try DK.crc8(frame, offset: 0, length: length)) == decimal)
            }
            try check("CRC off-by-one differs", try DK.crc8(frame, offset: 0, length: 16) != frame[17])
        }
        let controls: [(String, DK.Command, UInt16, [UInt8]?)] = [
            ("unlock0", .unlock, 0, nil), ("lock1", .lock, 1, nil),
            ("unlock65535", .unlock, 65535, nil), ("lockextra", .lock, 0x1234, Array(UInt8(0)...UInt8(7)))]
        let session = try DK.Session(dk: dk, carRandom: car, appRandom: app)
        defer { session.clear() }
        for (name, command, counter, extra) in controls {
            let expected = try bytes(name + ".frame", properties)
            try same("control golden \(name)", expected,
                     DK.buildControl(dk: dk, carRandom: car, appRandom: app,
                                     command: command, counter: counter, extra8: extra))
            try same("session control \(name)", expected,
                     session.controlFrame(command: command, counter: counter, extra8: extra))
            try same("no implicit increment \(name)", expected,
                     session.controlFrame(command: command, counter: counter, extra8: extra))
        }
        var source = try bytes("random", properties)
        let notification = try DK.parseNotification(source)
        source[2] = 0
        try check("notification value isolation", notification.responseType == 0x2A)
        try check("notification array lengths", notification.raw.count == 20 && notification.dataInfo.count == 16
                  && notification.payload.count == 15 && notification.dataInfo[15] == notification.raw[17])
        let random = try DK.parseVehicleRandom(notification)
        try same("vehicle random", car, random.random)
        try check("random flags", random.keyState == 1 && random.reportedCrcFlag == 1 && random.permitsAuthAttempt)
        for index in [4, 13] {
            for value in [UInt8(0), 2, 255] {
                let modified = try replacing(notification.raw, index: index, value: value)
                let parsed = try DK.parseVehicleRandom(DK.parseNotification(modified))
                try check("random gate requires both flags one", !parsed.permitsAuthAttempt)
            }
        }
        for code in [1, 96, 97, 255] {
            try check("unsigned auth result \(code)",
                      Int(try DK.parseAuthResult(DK.parseNotification(bytes("auth\(code)", properties)))) == code)
        }
        let lock = try DK.parseControlReply(DK.parseNotification(bytes("lockack", properties)))
        let unlock = try DK.parseControlReply(DK.parseNotification(bytes("unlockack", properties)))
        let bad = try DK.parseControlReply(DK.parseNotification(bytes("badack", properties)))
        try check("lock echo match", lock.reportsSuccess(for: .lock) && !lock.reportsSuccess(for: .unlock))
        try check("unlock echo match", unlock.reportsSuccess(for: .unlock) && !unlock.reportsSuccess(for: .lock))
        try check("negative ACK result", !bad.reportsSuccess(for: .lock))
        try rejects("control prefix", expected: .unexpectedResponse) {
            _ = try DK.parseControlReply(DK.parseNotification(bytes("wrongsecond", properties)))
        }
        try rejects("auth prefix", expected: .unexpectedResponse) { _ = try DK.parseAuthResult(notification) }
        try rejects("random prefix", expected: .unexpectedResponse) {
            _ = try DK.parseVehicleRandom(DK.parseNotification(bytes("auth1", properties)))
        }
        try rejects("status prefix", expected: .unexpectedResponse) { _ = try DK.parseVehicleStatus(notification) }
        for length in [0, 19, 21] {
            try rejects("notification length \(length)") { _ = try DK.parseNotification([UInt8](repeating: 0, count: length)) }
        }
        let valid = notification.raw
        for i in 0..<20 {
            var damaged = valid
            damaged[i] ^= 1
            try rejects("corruption at \(i)") { _ = try DK.parseNotification(damaged) }
        }
    }

    private mutating func statuses(_ properties: [String: String]) throws {
        let lockedRaw = try bytes("statuslocked", properties), unlockedRaw = try bytes("statusunlocked", properties)
        let locked = try status(lockedRaw), unlocked = try status(unlockedRaw)
        let mixed = try status(bytes("statusmixed", properties)), unknown = try status(bytes("statusunknown", properties))
        try check("status offset and opaque power", locked.powerGearRaw == 0xFA && locked.tailgateLock == 2)
        try check("locked composite", locked.allClosuresClosed && locked.allDoorLocksLocked
                  && !locked.allDoorLocksUnlocked && locked.reportsLockedWithClosedClosures)
        try check("unlocked composite", unlocked.allClosuresClosed && !unlocked.allDoorLocksLocked
                  && unlocked.allDoorLocksUnlocked && !unlocked.reportsLockedWithClosedClosures)
        try same("asymmetric field order", [1, 2, 3, 0, 1, 2, 2, 3, 2, 1, 3],
                 [mixed.frontLeftDoor, mixed.frontRightDoor, mixed.rearLeftDoor, mixed.rearRightDoor,
                  mixed.tailgate, mixed.hood, mixed.frontLeftLock, mixed.frontRightLock,
                  mixed.rearLeftLock, mixed.rearRightLock, mixed.tailgateLock])
        for s in [mixed, unknown] {
            try check("unknown/mixed not normalized", !s.allClosuresClosed && !s.allDoorLocksLocked
                      && !s.allDoorLocksUnlocked && !s.reportsLockedWithClosedClosures)
        }
        for (index, shift) in [(6, 0), (6, 2), (6, 4), (6, 6), (7, 0), (7, 2)] {
            for code in UInt8(0)...UInt8(3) {
                let s = try status(settingField(lockedRaw, index: index, shift: shift, code: code))
                try check("closure exact wire code", s.allClosuresClosed == (code == 1))
                try check("closure in locked predicate", s.reportsLockedWithClosedClosures == (code == 1))
                try check("closure independent of locks", s.allDoorLocksLocked)
            }
        }
        for (index, shift) in [(7, 4), (7, 6), (8, 0), (8, 2)] {
            for code in UInt8(0)...UInt8(3) {
                let s = try status(settingField(lockedRaw, index: index, shift: shift, code: code))
                try check("lock exact wire code", s.allDoorLocksLocked == (code == 2))
                try check("lock in composite", s.reportsLockedWithClosedClosures == (code == 2))
                try check("lock independent of closures", s.allClosuresClosed)
                let u = try status(settingField(unlockedRaw, index: index, shift: shift, code: code))
                try check("unlock exact wire code", u.allDoorLocksUnlocked == (code == 1))
            }
        }
        for code in UInt8(0)...UInt8(3) {
            let s = try status(settingField(lockedRaw, index: 8, shift: 4, code: code))
            try check("tailgate lock preserved", s.tailgateLock == code)
            try check("tailgate lock excluded from native composite", s.reportsLockedWithClosedClosures)
        }
        for index in [3, 4, 5, 9, 10, 11, 12, 13, 14, 15, 16] {
            let s = try status(replacing(lockedRaw, index: index, value: lockedRaw[index] ^ 0xFF))
            try check("reserved and opaque fields", s.reportsLockedWithClosedClosures)
        }
    }

    private mutating func fragments(_ properties: [String: String]) throws {
        let random = try bytes("random", properties), ack = try bytes("lockack", properties)
        for split in 0...20 {
            let stream = DK.NotificationStream()
            let a = try stream.feed(Array(random.prefix(split)))
            let b = try stream.feed(Array(random.dropFirst(split)))
            let frames = a + b
            try check("fragment split \(split)", frames.count == 1 && stream.bufferedBytes == 0)
            try same("fragment bytes \(split)", random, frames[0].raw)
        }
        let stream = DK.NotificationStream()
        let noise = [UInt8](repeating: 0x42, count: 7) + random + ack + [UInt8](repeating: 0x42, count: 20)
        let output = try stream.feed(noise)
        try check("noise/coalesced frame count", output.count == 2 && stream.bufferedBytes == 19)
        try same("coalesced random", random, output[0].raw)
        try same("coalesced ack", ack, output[1].raw)
        stream.reset()
        try check("reset", stream.bufferedBytes == 0)
        var broken = random
        broken[17] ^= 1
        let recovered = try stream.feed(broken + ack)
        try check("recover from CRC", recovered.count == 1 && recovered[0].raw == ack)
        stream.reset()
        try check("maximum junk chunk", try stream.feed([UInt8](repeating: 0, count: 4096)).isEmpty)
        try check("bounded retained junk", stream.bufferedBytes == 19)
        stream.reset()
        _ = try stream.feed(Array(random.prefix(9)))
        try rejects("oversize before mutation", expected: .chunkTooLarge) {
            _ = try stream.feed([UInt8](repeating: 0, count: 4097))
        }
        try check("oversize preserves partial frame", stream.bufferedBytes == 9)
        try check("empty preserves partial frame", try stream.feed([]).isEmpty && stream.bufferedBytes == 9)
        let resumed = try stream.feed(Array(random.dropFirst(9)))
        try check("partial survives oversize", resumed.count == 1 && resumed[0].raw == random && stream.bufferedBytes == 0)
        stream.reset()
        var byteFrames: [DK.Notification] = []
        for byte in ack { byteFrames += try stream.feed([byte]) }
        try check("single-byte notifications", byteFrames.count == 1 && byteFrames[0].raw == ack)
    }
}

private func loadProperties(_ path: String) throws -> [String: String] {
    let text = try String(contentsOfFile: path, encoding: .utf8)
    var result: [String: String] = [:]
    for raw in text.split(separator: "\n") {
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.isEmpty || line.hasPrefix("#") { continue }
        guard let separator = line.firstIndex(of: "=") else { throw FixtureFailure(description: "Malformed fixture line") }
        let key = String(line[..<separator]), value = String(line[line.index(after: separator)...])
        guard result.updateValue(value, forKey: key) == nil else { throw FixtureFailure(description: "Duplicate fixture key") }
    }
    return result
}

private func required(_ name: String, _ properties: [String: String]) throws -> String {
    guard let text = properties[name] else { throw FixtureFailure(description: "Missing fixture: \(name)") }
    return text
}

private func bytes(_ name: String, _ properties: [String: String]) throws -> [UInt8] {
    try hex(required(name, properties))
}

private func hex(_ text: String) throws -> [UInt8] {
    let ascii = Array(text.utf8)
    guard ascii.count % 2 == 0 else { throw FixtureFailure(description: "Odd fixture hex length") }
    func nibble(_ ch: UInt8) throws -> UInt8 {
        switch ch {
        case 48...57: return ch - 48
        case 65...70: return ch - 55
        case 97...102: return ch - 87
        default: throw FixtureFailure(description: "Non-hex fixture byte")
        }
    }
    return try stride(from: 0, to: ascii.count, by: 2).map { index in
        let high = try nibble(ascii[index])
        let low = try nibble(ascii[index + 1])
        return (high << 4) | low
    }
}

private func replacing(_ raw: [UInt8], index: Int, value: UInt8) throws -> [UInt8] {
    var result = raw
    result[index] = value
    result[17] = try DK.crc8(result, offset: 0, length: 17)
    return result
}

private func settingField(_ raw: [UInt8], index: Int, shift: Int, code: UInt8) throws -> [UInt8] {
    try replacing(raw, index: index, value: (raw[index] & ~(UInt8(3) << shift)) | (code << shift))
}

private func status(_ raw: [UInt8]) throws -> DK.VehicleStatus {
    try DK.parseVehicleStatus(DK.parseNotification(raw))
}
