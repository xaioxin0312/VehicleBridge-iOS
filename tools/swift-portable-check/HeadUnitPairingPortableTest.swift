import Foundation

/// Executes the production HeadUnitPairing parser and tracker, with synthetic data only.
/// Security/Keychain persistence is explicitly excluded on Linux.
@main
struct HeadUnitPairingPortableTest {
    static var checks = 0
    struct Failure: Error, CustomStringConvertible { let description: String }
    static func check(_ value: @autoclosure () -> Bool, _ name: String) throws {
        checks += 1
        guard value() else { throw Failure(description: name) }
    }
    static func rejects(_ name: String, _ operation: () throws -> Void) throws {
        do { try operation() }
        catch { checks += 1; return }
        throw Failure(description: "Expected rejection: \(name)")
    }
    static func fixture(_ mqttChanges: [String: JSONValue] = [:], rootChanges: [String: JSONValue] = [:]) throws -> Data {
        var mqtt: [String: JSONValue] = [
            "headUnitAddress": .string("mqtts://broker.example:8883"),
            "fromHeadUnitTopic": .string("vb/state"), "toHeadUnitTopic": .string("vb/command"),
            "responseTopic": .string("vb/reply"), "username": .string("broker-user"),
            "password": .string("Synthetic-密码")
        ]
        mqtt.merge(mqttChanges) { _, new in new }
        var root: [String: JSONValue] = ["schema": .string(HeadUnitPairing.schema), "vehicleId": .string("BYD-001"), "displayName": .string("宋 PLUS"), "mqtt": .object(mqtt)]
        root.merge(rootChanges) { _, new in new }
        return try JSONEncoder().encode(root)
    }
    static func reply(command: HeadUnitSnapshotCommand, status: String, sequence: Int64? = nil,
                      vehicleId: String? = nil, timestamp: Int64? = nil) throws -> HeadUnitSnapshotReply {
        var root: [String: JSONValue] = ["schema": .string("vehiclebridge/command-result/1"),
            "action": .string("snapshot"), "vehicleId": .string(vehicleId ?? command.vehicleId),
            "requestId": .string(command.requestId.uppercased()), "timestamp": .integer(timestamp ?? command.issuedAt + 1000),
            "status": .string(status)]
        if let sequence { root["snapshotSequence"] = .integer(sequence) }
        return try HeadUnitSnapshotReply.parse(JSONEncoder().encode(root))
    }
    static func state(sequence: Int64, vehicleId: String = "BYD-001", source: String = "demo", legacy: Bool = false) -> VehicleState {
        VehicleState(schema: "vehiclebridge/1", vehicleId: vehicleId, timestamp: 1800000000000,
                     sequence: sequence, source: source, metrics: [:], raw: [:], diagnostics: [], legacy: legacy)
    }
    static func main() throws {
        let valid = try fixture()
        let pairing = try HeadUnitPairing.parse(valid)
        try check(pairing.phoneAddress == pairing.headUnitAddress, "mqtts endpoint defaults")
        try check(pairing.vehicleId == "BYD-001" && pairing.displayName == "宋 PLUS", "identity and Unicode name")
        try check(pairing.password == "Synthetic-密码" && !pairing.description.contains(pairing.password), "password retained but description hides it")
        let separate = try HeadUnitPairing.parse(fixture(["headUnitAddress": .string("mqtt://head:1883"), "phoneAddress": .string("wss://phone/mqtt?route=vehicle")], rootChanges: ["displayName": .string("  ")]))
        try check(separate.phoneAddress == "wss://phone/mqtt?route=vehicle" && separate.displayName == "BYD-001", "separate phone WSS endpoint and name fallback")
        try rejects("mqtt head without explicit phone") { _ = try HeadUnitPairing.parse(fixture(["headUnitAddress": .string("mqtt://head:1883")])) }
        for head in ["https://broker", "wss://broker/mqtt", "mqtt://u:p@broker", "mqtts://broker#secret", "mqtt://broker/path", "mqtts://broker?x=1", "mqtt://broker:0", "mqtt://broker:65536", "mqtt://:1883", "mqtts://bro ker"] {
            try rejects("invalid head address") { _ = try HeadUnitPairing.parse(fixture(["headUnitAddress": .string(head)])) }
        }
        for phone in ["mqtt://broker", "ws://broker/mqtt", "wss://u:p@broker/mqtt", "wss://broker/mqtt#secret", "mqtts://broker/path", "mqtts://broker?query=1", "wss://broker:0/mqtt"] {
            try rejects("invalid phone address") { _ = try HeadUnitPairing.parse(fixture(["phoneAddress": .string(phone)])) }
        }
        for value in ["", "bad/+", "bad/#", "bad\0", "bad" + String(UnicodeScalar(0xFDD0)!)] {
            try rejects("invalid concrete topic") { _ = try HeadUnitPairing.parse(fixture(["toHeadUnitTopic": .string(value)])) }
        }
        try rejects("topic collision") { _ = try HeadUnitPairing.parse(fixture(["toHeadUnitTopic": .string("vb/state")])) }
        for value in [" ", "car/two", "car+", "car#", "car\0", "car" + String(UnicodeScalar(0xFFFF)!)] {
            try rejects("invalid vehicle ID") { _ = try HeadUnitPairing.parse(fixture(rootChanges: ["vehicleId": .string(value)])) }
        }
        try HeadUnitPairing.validateConcreteTopic(String(repeating: "x", count: 65535)); checks += 1
        try rejects("topic byte limit") { try HeadUnitPairing.validateConcreteTopic(String(repeating: "x", count: 65536)) }
        for invalid in [JSONValue.integer(7), .bool(true), .null] {
            for field in ["username", "password", "phoneAddress"] {
                try rejects("non-string \(field)") { _ = try HeadUnitPairing.parse(fixture([field: invalid])) }
            }
        }
        let binaryPassword = "  p\0" + String(UnicodeScalar(0xFFFF)!) + "  "
        let exact = try HeadUnitPairing.parse(fixture(["username": .string("  name  "), "password": .string(binaryPassword)]))
        try check(exact.username == "  name  " && exact.password == binaryPassword, "credentials never trim and password is binary")
        for username in ["name\0", "name" + String(UnicodeScalar(0xFDD0)!), "name" + String(UnicodeScalar(0xFFFF)!)] {
            try rejects("username MQTT validity") { _ = try HeadUnitPairing.parse(fixture(["username": .string(username)])) }
        }
        try rejects("unknown root field") { _ = try HeadUnitPairing.parse(fixture(rootChanges: ["other": .bool(true)])) }
        try rejects("unknown MQTT field") { _ = try HeadUnitPairing.parse(fixture(["other": .bool(true)])) }
        let text = String(decoding: valid, as: UTF8.self)
        try rejects("duplicate decoded key") { _ = try HeadUnitJSON.object(Data(#"{"a":1,"\u0061":2}"#.utf8), maximumBytes: 2900) }
        for malformed in [text + " {}", "[1,2]", #"{"a":1,}"#, #"{"a":01}"#, #"{"a":+1}"#, #"{"a":1.}"#, #"{"a":tru}"#, #"{"a":"\ud800"}"#] {
            try rejects("strict JSON syntax") { _ = try HeadUnitJSON.object(Data(malformed.utf8), maximumBytes: 2900) }
        }
        try rejects("non-UTF8") { _ = try HeadUnitPairing.parse(Data([0xc3, 0x28])) }
        let base = try fixture(rootChanges: ["displayName": .string("X")])
        let limit = try fixture(rootChanges: ["displayName": .string(String(repeating: "X", count: 2900 - base.count + 1))])
        try check(limit.count == 2900, "fixture at exact JSON budget")
        _ = try HeadUnitPairing.parse(limit); checks += 1
        try rejects("2901 bytes") { _ = try HeadUnitPairing.parse(limit + Data([32])) }
        let nested = "{\"a\":" + String(repeating: "[", count: 33) + "0" + String(repeating: "]", count: 33) + "}"
        try rejects("nesting bound") { _ = try HeadUnitJSON.object(Data(nested.utf8), maximumBytes: 2900) }

        let now = Date(timeIntervalSince1970: 1800000000)
        let uuid = UUID(uuidString: "ABCDEF00-1234-5678-9ABC-DEF012345678")!
        let command = try HeadUnitSnapshotCommand.make(vehicleId: pairing.vehicleId, now: now, requestId: uuid)
        try check(command.issuedAt == 1800000000000 && command.expiresAt == 1800000030000 && command.requestId == uuid.uuidString.lowercased(), "command milliseconds, expiry and UUID")
        let payload = try HeadUnitJSON.object(command.payload(), maximumBytes: 4096)
        try check(payload["schema"] == .string("vehiclebridge/command/1") && payload["action"] == .string("snapshot"), "production command shape")
        for interval in [-1.0, Double.infinity, Double.nan, 253402300770.0] {
            try rejects("invalid command time") { _ = try HeadUnitSnapshotCommand.make(vehicleId: pairing.vehicleId, now: Date(timeIntervalSince1970: interval)) }
        }
        let received = try reply(command: command, status: "received")
        let succeeded = try reply(command: command, status: "succeeded", sequence: 41)
        try check(succeeded.requestId == command.requestId && succeeded.snapshotSequence == 41, "receipt normalizes UUID and sequence")
        try rejects("success needs sequence") { _ = try reply(command: command, status: "succeeded") }
        for status in ["received", "failed", "unsupported", "expired"] {
            _ = try reply(command: command, status: status); checks += 1
            try rejects("non-success cannot reference snapshot") { _ = try reply(command: command, status: status, sequence: 41) }
        }
        try rejects("unknown reply status") { _ = try reply(command: command, status: "unknown") }
        try rejects("negative reply sequence") { _ = try reply(command: command, status: "succeeded", sequence: -1) }
        try rejects("negative reply timestamp") { _ = try reply(command: command, status: "received", timestamp: -1) }

        var tracker = HeadUnitSnapshotTracker()
        tracker.begin(command, pairing: pairing)
        try check(tracker.receive(received, topic: pairing.responseTopic, routingIdentity: pairing.routingIdentity, retained: false, at: now) != nil, "unsent query ignores receipt")
        tracker.sent(requestId: command.requestId, packetId: 7, at: now)
        tracker.brokerAcknowledged(requestId: command.requestId, packetId: 8, at: now)
        try check(tracker.latest?.brokerAcknowledgedAt == nil, "wrong PUBACK ignored")
        tracker.brokerAcknowledged(requestId: command.requestId, packetId: 7, at: now)
        try check(tracker.latest?.brokerAcknowledgedAt == now && tracker.latest?.reply == nil, "PUBACK is independent of business result")
        for (topic, identity, retained) in [("wrong", pairing.routingIdentity, false), (pairing.responseTopic, "wrong", false), (pairing.responseTopic, pairing.routingIdentity, true)] {
            try check(tracker.receive(received, topic: topic, routingIdentity: identity, retained: retained, at: now) != nil && tracker.latest?.reply == nil, "wrong route/retained receipt ignored")
        }
        let wrongVehicle = try reply(command: command, status: "received", vehicleId: "OTHER")
        try check(tracker.receive(wrongVehicle, topic: pairing.responseTopic, routingIdentity: pairing.routingIdentity, retained: false, at: now) != nil, "wrong vehicle receipt ignored")
        try check(tracker.receive(received, topic: pairing.responseTopic, routingIdentity: pairing.routingIdentity, retained: false, at: now.addingTimeInterval(1)) == nil, "received intermediate accepted")
        tracker.checkTimeouts(now: now.addingTimeInterval(8))
        try check(tracker.latest?.isAwaitingTerminal == true && tracker.latest?.uncertainty.isEmpty == false && tracker.records.count == 1, "eight-second timeout retains request")
        tracker.receive(state(sequence: 41), topic: pairing.stateTopic, routingIdentity: pairing.routingIdentity, at: now.addingTimeInterval(2))
        try check(tracker.latest?.snapshotReceivedAt == nil, "state alone is not terminal evidence")
        try check(tracker.receive(succeeded, topic: pairing.responseTopic, routingIdentity: pairing.routingIdentity, retained: false, at: now.addingTimeInterval(9)) == nil, "late-after-local-timeout terminal correlates")
        try check(tracker.latest?.snapshotReceivedAt == now.addingTimeInterval(2) && tracker.latest?.snapshotSource == "demo" && tracker.latest?.terminalArrivedExpired == false && tracker.latest?.uncertainty == "", "matching sequence correlates without relabeling demo")
        try check(tracker.receive(succeeded, topic: pairing.responseTopic, routingIdentity: pairing.routingIdentity, retained: false, at: now.addingTimeInterval(10)) != nil, "duplicate terminal preserved")
        try check(tracker.receive(received, topic: pairing.responseTopic, routingIdentity: pairing.routingIdentity, retained: false, at: now.addingTimeInterval(10)) != nil && tracker.latest?.reply == succeeded, "terminal cannot downgrade")

        var afterReply = HeadUnitSnapshotTracker(); afterReply.begin(command, pairing: pairing); afterReply.sent(requestId: command.requestId, packetId: 9, at: now)
        _ = afterReply.receive(succeeded, topic: pairing.responseTopic, routingIdentity: pairing.routingIdentity, retained: false, at: now.addingTimeInterval(31))
        try check(afterReply.latest?.terminalArrivedExpired == true && afterReply.latest?.snapshotReceivedAt == nil, "expiry is distinct from local timeout")
        for (value, topic, identity, at) in [(state(sequence: 41), "wrong", pairing.routingIdentity, now), (state(sequence: 41), pairing.stateTopic, "wrong", now), (state(sequence: 42), pairing.stateTopic, pairing.routingIdentity, now), (state(sequence: 41, vehicleId: "OTHER"), pairing.stateTopic, pairing.routingIdentity, now), (state(sequence: 41, legacy: true), pairing.stateTopic, pairing.routingIdentity, now), (state(sequence: 41), pairing.stateTopic, pairing.routingIdentity, now.addingTimeInterval(-1))] {
            afterReply.receive(value, topic: topic, routingIdentity: identity, at: at)
            try check(afterReply.latest?.snapshotReceivedAt == nil, "unrelated state is ignored")
        }
        afterReply.receive(state(sequence: 41, source: "byd"), topic: pairing.stateTopic, routingIdentity: pairing.routingIdentity, at: now.addingTimeInterval(32))
        try check(afterReply.latest?.snapshotSource == "byd" && afterReply.latest?.terminalArrivedExpired == true, "state after receipt associates without clearing expiry")
        print("HeadUnitPairingPortableTest: PASS (\(checks) production parser/command/tracker assertions; Keychain/network/UI excluded)")
    }
}
