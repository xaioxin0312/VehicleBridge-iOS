import Foundation

/// Compile on macOS with the production Models.swift and MQTTClient.swift.
/// No broker, phone, vehicle or credentials are used by these offline tests.
@main
struct MqttIOSContractTest {
    private static var checks = 0

    private static func check(_ condition: @autoclosure () -> Bool, _ message: String) {
        checks += 1
        precondition(condition(), message)
    }

    private static func rejects(_ message: String, _ operation: () throws -> Void) {
        do {
            try operation()
            preconditionFailure("Expected rejection: \(message)")
        } catch { checks += 1 }
    }

    private static func parse(_ text: String) throws -> VehicleState {
        try LegacyParser.parse(Data(text.utf8), fallbackVehicleId: "FALLBACK")
    }

    private static func encoded(_ value: [String: JSONValue]) throws -> String {
        String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }

    /// Synthetic values use the exact header and JSON key shapes of original
    /// 1111 Li4/b a/b/c/d builders (mqtt-full-methods.txt 7467-8050).
    private static let originalFrames: [(LegacyVehicleCategory, String)] = [
        (.energy, "★★★能量更新★★★CAR-A\n" + #"{"carType":1,"bP":80.5,"bR":300,"bE":40.25,"fP":50,"fR":400,"fE":24,"tM":1234.5,"hevM":99}"#),
        (.vehicle, "★★★车辆状态★★★CAR-A\n" + #"{"windowLf":0,"windowRf":1,"windowLr":0,"windowRr":0,"windowMoon":0,"windowSun":0,"lfTyreP":240,"rfTyreP":241,"lbTyreP":242,"rbTyreP":243,"lfTyreT":20,"rfTyreT":21,"lbTyreT":22,"rbTyreT":23,"doorLock":1,"mainBelt":1,"tempInBt":21.5,"inHumidity":40,"tempIn":21,"tempOut":-5}"#),
        (.speed, "★★★车速相关★★★CAR-A\n" + #"{"carType":1,"speed":36,"motoSpeed":1200,"enginSpeed":0,"wheelAngle":-12,"breakDeep":0,"accelerate":8}"#),
        (.ac, "★★★空调状态★★★CAR-A\n" + #"{"power":1,"compress":2,"temp":24,"wind":3,"ventilation":0,"cycleMode":1,"airClean":0,"rearDefrost":0,"frontDefrost":0,"isAcAuto":1,"isFenKong":0,"tempOut":-6,"tempInBt":22.5,"inHumidity":41,"tempIn":22}"#)
    ]

    private static func originalFrameContracts() throws {
        let arrival = Date(timeIntervalSince1970: 1800000000)
        var aggregate = VehicleStateAggregator()
        var merged: VehicleState?
        for (index, fixture) in originalFrames.enumerated() {
            let (category, text) = fixture
            let frame = try parse(text)
            check(frame.legacy && frame.legacyCategory == category, "exact original category \(category.rawValue)")
            check(frame.vehicleId == "CAR-A" && frame.legacyVehicleName == "CAR-A", "same-line mqttName is isolated from title")
            check(frame.timestamp == nil && frame.sequence == nil && frame.messageGeneratedAt == nil, "named original frames carry no timestamps/sequence")
            check(Set(frame.raw.keys) == Set(category.fields), "fixture keys cover complete original \(category.rawValue) shape")
            check(frame.metrics.count == category.fields.count, "every original \(category.rawValue) field is retained or aliased")
            let result = try aggregate.ingest(Data(text.utf8), fallbackVehicleId: "FALLBACK", topic: "configured/topic", receivedAt: arrival.addingTimeInterval(Double(index)))
            check(result.legacyCategories.count == index + 1, "later category does not erase previous categories")
            check(result.legacyCategories.last?.receivedAt == arrival.addingTimeInterval(Double(index)), "category receipt time stays independent")
            check(result.timestamp == nil && result.sequence == nil, "receipt time never becomes original source metadata")
            merged = result
        }
        guard let merged else { preconditionFailure("original aggregation fixture") }
        check(merged.metrics["socPct"] == .number(80.5) && merged.metrics["doorLock"] == .integer(1) && merged.metrics["speedKph"] == .integer(36) && merged.metrics["power"] == .integer(1), "all four category values survive")
        check(merged.metrics["tempOut"] == .integer(-6), "shared fields use the last arriving category")
        check(merged.legacyCategories.first(where: { $0.category == .vehicle })?.metrics["tempOut"] == .integer(-5), "shared fields retain their independent category values")
        check(merged.raw["energy"] != nil && merged.raw["vehicle"] != nil && merged.raw["speed"] != nil && merged.raw["ac"] != nil, "raw is preserved by category")
        let crlf = try parse(originalFrames[0].1.replacingOccurrences(of: "\n", with: "\r\n"))
        check(crlf.legacyCategory == .energy && crlf.vehicleId == "CAR-A", "CRLF frame boundary is accepted")
        let punctuatedName = try parse(originalFrames[0].1.replacingOccurrences(of: "CAR-A", with: "CAR{A}[1]"))
        check(punctuatedName.vehicleId == "CAR{A}[1]" && punctuatedName.metrics["socPct"] == .number(80.5), "mqttName punctuation does not become the JSON boundary")
        rejects("non-UTF8 frame") { _ = try LegacyParser.parse(Data([0xff, 0xfe]), fallbackVehicleId: "FALLBACK") }

        let bEnergy = originalFrames[0].1.replacingOccurrences(of: "CAR-A", with: "CAR-B").replacingOccurrences(of: "80.5", with: "12.5")
        let bFirst = try aggregate.ingest(Data(bEnergy.utf8), fallbackVehicleId: "FALLBACK", topic: "configured/topic", receivedAt: arrival)
        check(bFirst.vehicleId == "CAR-B" && bFirst.legacyCategories.count == 1 && bFirst.metrics["speedKph"] == nil, "interleaved CAR-B starts independent")
        let aSpeed = try aggregate.ingest(Data(originalFrames[2].1.utf8), fallbackVehicleId: "FALLBACK", topic: "configured/topic", receivedAt: arrival.addingTimeInterval(10))
        check(aSpeed.vehicleId == "CAR-A" && aSpeed.legacyCategories.count == 4 && aSpeed.metrics["socPct"] == .number(80.5), "CAR-A history returns without CAR-B values")
        let bVehicle = originalFrames[1].1.replacingOccurrences(of: "CAR-A", with: "CAR-B")
        let bSecond = try aggregate.ingest(Data(bVehicle.utf8), fallbackVehicleId: "FALLBACK", topic: "configured/topic", receivedAt: arrival)
        check(bSecond.legacyCategories.count == 2 && bSecond.metrics["socPct"] == .number(12.5) && bSecond.metrics["power"] == nil, "CAR-B keeps only its own categories")
        let otherTopic = try aggregate.ingest(Data(originalFrames[3].1.utf8), fallbackVehicleId: "FALLBACK", topic: "other/topic", receivedAt: arrival)
        check(otherTopic.legacyCategories.count == 1 && otherTopic.metrics["socPct"] == nil, "same name on a different actual Topic is isolated")
        let demoCategory = originalFrames[3].1.replacingOccurrences(of: "\"power\":1", with: "\"source\":\"demo\",\"power\":1")
        let otherSource = try aggregate.ingest(Data(demoCategory.utf8), fallbackVehicleId: "FALLBACK", topic: "configured/topic", receivedAt: arrival)
        check(otherSource.source == "demo" && otherSource.legacyCategories.count == 1 && otherSource.metrics["socPct"] == nil, "same name and Topic with a different source remains isolated")

        let emptyNameEnergy = originalFrames[0].1.replacingOccurrences(of: "CAR-A", with: "DiFans=1710000000001")
        let emptyNameSpeed = originalFrames[2].1.replacingOccurrences(of: "CAR-A", with: "DiFans=1710000000002")
        let anonymousFirst = try aggregate.ingest(Data(emptyNameEnergy.utf8), fallbackVehicleId: "CONFIG-A", topic: "anonymous/a", receivedAt: arrival)
        check(anonymousFirst.vehicleId == "CONFIG-A" && anonymousFirst.legacyVehicleName == nil, "DiFans is never a vehicle name")
        check(anonymousFirst.timestamp == nil && anonymousFirst.sequence == nil && anonymousFirst.messageGeneratedAt == 1710000000001, "DiFans time remains separate")
        let anonymousSecond = try aggregate.ingest(Data(emptyNameSpeed.utf8), fallbackVehicleId: "CONFIG-A", topic: "anonymous/a", receivedAt: arrival.addingTimeInterval(1))
        check(anonymousSecond.legacyCategories.count == 2 && anonymousSecond.metrics["socPct"] == .number(80.5), "changing DiFans milliseconds does not split same anonymous context")
        check(anonymousSecond.legacyCategories.first?.messageGeneratedAt == 1710000000001 && anonymousSecond.legacyCategories.last?.messageGeneratedAt == 1710000000002, "each category retains its own producer time")
        let anonymousTopic = try aggregate.ingest(Data(emptyNameSpeed.utf8), fallbackVehicleId: "CONFIG-A", topic: "anonymous/b", receivedAt: arrival)
        check(anonymousTopic.legacyCategories.count == 1 && anonymousTopic.metrics["socPct"] == nil, "anonymous actual Topics remain isolated")
        let anonymousConfig = try aggregate.ingest(Data(emptyNameSpeed.utf8), fallbackVehicleId: "CONFIG-B", topic: "anonymous/a", receivedAt: arrival)
        check(anonymousConfig.vehicleId == "CONFIG-B" && anonymousConfig.legacyCategories.count == 1, "anonymous configured IDs remain isolated")
        let namedLikeFallback = try aggregate.ingest(Data(originalFrames[2].1.replacingOccurrences(of: "CAR-A", with: "CONFIG-A").utf8), fallbackVehicleId: "CONFIG-A", topic: "anonymous/a", receivedAt: arrival)
        check(namedLikeFallback.legacyCategories.count == 1 && namedLikeFallback.metrics["socPct"] == nil, "named and anonymous identities stay distinct even with the same display ID")
        rejects("anonymous message lacks context") { _ = try aggregate.ingest(Data(emptyNameEnergy.utf8), fallbackVehicleId: "", topic: "", receivedAt: arrival) }

        let partial = try aggregate.ingest(Data("★★★能量更新★★★CAR-A\n{\"bP\":null,\"fE\":-1}".utf8), fallbackVehicleId: "FALLBACK", topic: "configured/topic", receivedAt: arrival.addingTimeInterval(20))
        check(partial.legacyCategories.count == 4 && partial.metrics["speedKph"] == .integer(36) && partial.metrics["power"] == .integer(1), "partial category replaces only itself")
        check(partial.metrics["batteryRangeKm"] == nil && partial.metrics["totalMileageKm"] == nil, "missing fields do not keep stale values from the replaced category")
        check(partial.metrics["socPct"] == .null && partial.metrics["fuelEnergy"] == .null, "null and evidenced fE sentinel are explicit missing values")
        check(partial.legacyCategories.last?.raw["fE"] == .integer(-1), "fuel sentinel raw is retained")
        check(partial.metrics["tempOut"] == .integer(-6) && partial.metrics["wheelAngle"] == .integer(-12), "negative temperature and angles are not blanket-filtered")
        let emptyCategory = try aggregate.ingest(Data("★★★能量更新★★★CAR-A\n{}".utf8), fallbackVehicleId: "FALLBACK", topic: "configured/topic", receivedAt: arrival)
        check(emptyCategory.metrics["socPct"] == nil && emptyCategory.metrics["speedKph"] == .integer(36) && emptyCategory.legacyCategories.count == 4, "empty category clears its own fields and keeps others")
        let collidingFields = try parse("★★★空调状态★★★CAR-A\n{\"speed\":99,\"metrics\":{\"speedKph\":100},\"power\":1}")
        check(collidingFields.metrics["speedKph"] == nil && collidingFields.raw["speed"] == .integer(99), "category mapping does not import another category or injected metrics")

        for malformed in [
            "★★★能量更新★★★CAR-A{\"bP\":1}",
            "★★★能量更新★★★\n{\"bP\":1}",
            "★★★未知类别★★★CAR-A\n{\"bP\":1}",
            "★★车辆状态★★CAR-A\n{}",
            "★★★车辆状态★★★CAR-A\n[1,2]",
            "★★★车辆状态★★★CAR-A\n{bad}",
            "★★★车速相关★★★CAR-A\n{\"speed\":1} trailing",
            "★★★能量更新★★★DiFans=-1\n{}",
            "★★★能量更新★★★DiFans=1710000000000.5\n{}",
            "★★★能量更新★★★DiFans=not-a-time\n{}",
            "★★★能量更新★★★DiFans=253402300800000\n{}",
            "★★★能量更新★★★DiFans=\n{}"
        ] {
            rejects("malformed original frame") { _ = try aggregate.ingest(Data(malformed.utf8), fallbackVehicleId: "FALLBACK", topic: "configured/topic", receivedAt: arrival) }
        }
        let afterBadFrames = try aggregate.ingest(Data(originalFrames[2].1.utf8), fallbackVehicleId: "FALLBACK", topic: "configured/topic", receivedAt: arrival)
        check(afterBadFrames.legacyCategories.count == 4 && afterBadFrames.metrics["doorLock"] == .integer(1), "bad frames leave previous aggregates intact")

        let custom = #"{"schema":"vehiclebridge/1","vehicleId":"CAR-A","timestamp":1710000000123,"sequence":10,"source":"byd","metrics":{"customOnly":true,"speedKph":99},"raw":{"custom":true},"diagnostics":[]}"#
        let customState = try aggregate.ingest(Data(custom.utf8), fallbackVehicleId: "CAR-A", topic: "configured/topic", receivedAt: arrival)
        check(!customState.legacy && customState.legacyCategories.isEmpty && customState.metrics["doorLock"] == nil, "custom v1 does not inherit original categories")
        let customWrapped = try aggregate.ingest(Data(("★★★能量更新★★★CAR-A\n" + custom).utf8), fallbackVehicleId: "CAR-A", topic: "configured/topic", receivedAt: arrival)
        check(!customWrapped.legacy && customWrapped.legacyCategory == nil && customWrapped.sequence == 10 && customWrapped.metrics["customOnly"] == .bool(true), "strict custom envelope does not switch protocol domains")
        rejects("original wrapper cannot bypass custom validation") { _ = try aggregate.ingest(Data(("★★★能量更新★★★CAR-A\n" + custom.replacingOccurrences(of: "\"sequence\":10,", with: "")).utf8), fallbackVehicleId: "CAR-A", topic: "configured/topic", receivedAt: arrival) }
        let legacyAgain = try aggregate.ingest(Data(originalFrames[0].1.utf8), fallbackVehicleId: "CAR-A", topic: "configured/topic", receivedAt: arrival)
        check(legacyAgain.legacy && legacyAgain.legacyCategories.count == 4 && legacyAgain.metrics["customOnly"] == nil && legacyAgain.metrics["speedKph"] == .integer(36), "original aggregate never inherits custom metrics")
        let untitled = try aggregate.ingest(Data("{\"vehicleId\":\"CAR-A\",\"speed\":7}".utf8), fallbackVehicleId: "CAR-A", topic: "configured/topic", receivedAt: arrival)
        check(untitled.legacyCategories.isEmpty && untitled.metrics["socPct"] == nil, "untitled compatibility JSON is standalone")
        let legacyAfterUntitled = try aggregate.ingest(Data(originalFrames[3].1.utf8), fallbackVehicleId: "CAR-A", topic: "configured/topic", receivedAt: arrival)
        check(legacyAfterUntitled.metrics["speedKph"] == .integer(36), "untitled compatibility JSON does not mutate original categories")
        aggregate.reset()
        let afterReset = try aggregate.ingest(Data(originalFrames[3].1.utf8), fallbackVehicleId: "CAR-A", topic: "configured/topic", receivedAt: arrival)
        check(afterReset.legacyCategories.count == 1 && afterReset.metrics["speedKph"] == nil, "connection reset removes previous category caches")
    }

    static func main() throws {
        let text = #"{"schema":"vehiclebridge/1","vehicleId":"V-1","timestamp":1710000000123,"sequence":9223372036854775807,"source":"byd","metrics":{"speedKph":31.125,"opaque":[1,"x",null]},"raw":{"unknown":[1,2]},"diagnostics":["read-only"]}"#
        let value = try parse(text)
        check(value.sequence == Int64.max, "Int64 sequence is preserved exactly")
        check(value.timestamp == 1710000000123, "epoch milliseconds are preserved")
        check(!value.legacy && value.schema == "vehiclebridge/1", "v1 classification")
        check(value.metrics["speedKph"]?.display == "31.125", "metric decimals are not silently rounded")
        check(value.metrics["opaque"] == .array([.integer(1), .string("x"), .null]), "unknown metric array is retained")
        check(value.raw["unknown"] == .array([.integer(1), .integer(2)]), "raw array is retained")

        let required = try JSONDecoder().decode([String: JSONValue].self, from: Data(text.utf8))
        for field in ["vehicleId", "timestamp", "sequence", "source", "metrics", "raw", "diagnostics"] {
            var missing = required
            missing.removeValue(forKey: field)
            let payload = try encoded(missing)
            rejects("missing \(field)") { _ = try parse(payload) }
        }
        let invalidFields: [(String, JSONValue)] = [
            ("schema", .string("vehiclebridge/2")), ("schema", .null),
            ("vehicleId", .string("  ")), ("vehicleId", .integer(12)),
            ("timestamp", .string("1710000000123")), ("timestamp", .bool(true)),
            ("timestamp", .integer(-1)), ("timestamp", .number(1710000000123.5)),
            ("timestamp", .integer(253402300800000)),
            ("sequence", .string("1")), ("sequence", .bool(false)),
            ("sequence", .integer(-1)), ("sequence", .number(1.5)),
            ("source", .string("unverified")), ("source", .null),
            ("metrics", .array([])), ("raw", .null), ("diagnostics", .object([:]))
        ]
        for (field, invalid) in invalidFields {
            var object = required
            object[field] = invalid
            let payload = try encoded(object)
            rejects("invalid \(field)=\(invalid.display)") { _ = try parse(payload) }
        }
        rejects("sequence exceeds Int64") { _ = try parse(text.replacingOccurrences(of: "9223372036854775807", with: "9223372036854775808")) }
        rejects("top-level array") { _ = try parse("[1,2,3]") }
        rejects("prefix wrapped array") { _ = try parse("Vehicle\n[1,2]") }
        rejects("trailing non-JSON") { _ = try parse(text + " trailing") }
        rejects("empty message") { _ = try parse(" \n") }

        let legacy = try parse(#"{"speed":"18.25","bP":80,"bR":300,"fP":50,"fR":400,"tM":1234,"hevM":99,"carType":7,"bE":[1,2],"fE":{"raw":true},"mystery":[8,9]}"#)
        check(legacy.legacy && legacy.vehicleId == "FALLBACK", "legacy fallback label")
        check(Set(legacy.metrics.keys) == Set(["speedKph", "socPct", "batteryRangeKm", "fuelPct", "fuelRangeKm", "totalMileageKm", "hevMileageKm", "carType", "batteryEnergy", "fuelEnergy"]), "only documented legacy fields are mapped")
        check(legacy.raw["mystery"] == .array([.integer(8), .integer(9)]), "unknown legacy raw is retained")
        check(legacy.metrics["batteryEnergy"] == .array([.integer(1), .integer(2)]), "no invented array-to-unit mapping")
        check(legacy.timestamp == nil && legacy.sequence == nil, "missing legacy source timestamp and sequence stay absent")
        check(legacy.diagnostics.contains(.string("legacy 未提供车辆采样 timestamp；本机接收时间独立记录")), "absent source timestamp is diagnosed")
        check(legacy.diagnostics.contains(.string("legacy source default: byd；来源标签未经车辆验证")), "legacy source default is diagnosed")
        for source in ["null", "true", "12", "{}", "[]"] {
            let defaulted = try parse("{\"source\":\(source),\"speed\":1}")
            check(defaulted.source == "byd", "legacy non-string source uses compatibility default")
            check(defaulted.diagnostics.contains(.string("legacy source default: byd；来源标签未经车辆验证")), "all legacy source defaults are diagnosed")
        }
        let wrapped = try parse("Vehicle Bridge\nTEST-CAR\nDiFans=1710000000456\n{\"speed\":12}")
        check(wrapped.legacy && wrapped.vehicleId == "TEST-CAR", "last prefix name is retained")
        check(wrapped.timestamp == nil && wrapped.messageGeneratedAt == 1710000000456, "DiFans is producer wall-clock, not vehicle source time")
        let prefixedV1 = try parse("TEST-CAR\n" + text)
        check(!prefixedV1.legacy && prefixedV1.vehicleId == "V-1", "wrapped v1 keeps the strict custom protocol domain")
        rejects("prefixed unknown schema") { _ = try parse("TEST-CAR\n" + text.replacingOccurrences(of: "vehiclebridge/1", with: "vehiclebridge/2")) }
        let explicit = try parse(#"{"speed":1,"metrics":{"speedKph":3,"custom":"x"},"raw":{"nested":true},"source":"demo","sequence":"42","timestamp":"1710000000000"}"#)
        check(explicit.metrics["speedKph"] == .integer(3) && explicit.metrics["custom"] == .string("x"), "explicit legacy metrics take precedence")
        check(explicit.sequence == 42 && explicit.source == "demo", "legacy numeric string sequence and demo source")
        check(explicit.raw["speed"] == .integer(1) && explicit.raw["raw"] == .object(["nested": .bool(true)]), "entire original legacy object remains available")
        check(VehicleState.demo(vehicleId: "D-1").source == "demo", "local demo source")
        try originalFrameContracts()

        let connect = try MQTTWire.connect(clientId: "test", username: "", password: "pass")
        var connectBuffer = connect
        guard let connectPacket = try MQTTWire.nextPacket(from: &connectBuffer) else { preconditionFailure("CONNECT framing") }
        check(connectPacket.type == 1 && connectPacket.flags == 0 && connectBuffer.isEmpty, "CONNECT framing")
        check(connectPacket.body[7] == 0xc2, "password-only sets username and password flags")
        check(connectPacket.body[8] == 0 && connectPacket.body[9] == 60, "viewer keepalive is 60 seconds")
        rejects("empty client ID") { _ = try MQTTWire.connect(clientId: "", username: "", password: "") }
        rejects("NUL username") { _ = try MQTTWire.connect(clientId: "test", username: "a\0b", password: "") }
        rejects("noncharacter username") { _ = try MQTTWire.connect(clientId: "test", username: String(UnicodeScalar(0xFDD0)!), password: "") }
        rejects("oversized username") { _ = try MQTTWire.connect(clientId: "test", username: String(repeating: "x", count: 65536), password: "") }
        _ = try MQTTWire.connect(clientId: "test", username: "", password: "p\0w")
        checks += 1 // Password is an MQTT binary field.
        for topic in ["vehiclebridge/+/state", "vehiclebridge/#", "/", "#", "+"] {
            var buffer = try MQTTWire.subscribe(topic: topic, packetId: 1)
            let packet = try MQTTWire.nextPacket(from: &buffer)
            check(packet?.type == 8 && packet?.flags == 2 && buffer.isEmpty, "valid filter \(topic)")
        }
        for topic in ["", "a/#/b", "a/b+", "a/#b", "a\0b"] {
            rejects("bad filter \(topic)") { _ = try MQTTWire.subscribe(topic: topic, packetId: 1) }
        }
        rejects("zero subscribe ID") { _ = try MQTTWire.subscribe(topic: "a", packetId: 0) }

        let malformedPackets: [[UInt8]] = [[0x40, 0x82, 0, 0, 1], [0x30, 0x80, 0x80, 0x80, 0x80], [0, 0], [0xf0, 0]]
        for bytes in malformedPackets {
            rejects("malformed packet header/length") { var buffer = Data(bytes); _ = try MQTTWire.nextPacket(from: &buffer) }
        }
        var oversized = Data([0x30, 0x81, 0x80, 0x80, 0x04])
        rejects("over 8 MiB") { _ = try MQTTWire.nextPacket(from: &oversized) }
        let publications: [[UInt8]] = [[0x30, 3, 0, 1, 0x61], [0x32, 7, 0, 1, 0x61, 0, 7, 0x7b, 0x7d]]
        for bytes in publications {
            for count in 0..<bytes.count {
                var fragment = Data(bytes.prefix(count))
                let before = fragment
                let incomplete = try MQTTWire.nextPacket(from: &fragment)
                check(incomplete == nil, "fragment waits for full packet")
                check(fragment == before, "incomplete input is not consumed")
            }
            var stream = Data(bytes + [0xd0, 0])
            guard let first = try MQTTWire.nextPacket(from: &stream) else { preconditionFailure("PUBLISH framing") }
            let publication = try MQTTWire.publish(first)
            check(publication.topic == "a", "publication topic")
            check(publication.packetId == (first.flags == 2 ? 7 : nil), "QoS packet ID")
            let ping = try MQTTWire.nextPacket(from: &stream)
            check(ping?.type == 13 && stream.isEmpty, "concatenated packet framing")
        }
        for packet in [
            MQTTWire.Packet(type: 3, flags: 8, body: Data([0, 1, 0x61])),
            MQTTWire.Packet(type: 3, flags: 4, body: Data([0, 1, 0x61, 0, 1])),
            MQTTWire.Packet(type: 3, flags: 2, body: Data([0, 1, 0x61, 0, 0])),
            MQTTWire.Packet(type: 3, flags: 0, body: Data([0, 1, 0x23])),
            MQTTWire.Packet(type: 3, flags: 0, body: Data([0, 1, 0xff]))
        ] {
            rejects("bad PUBLISH") { _ = try MQTTWire.publish(packet) }
        }
        check(MQTTWire.puback(packetId: 7) == Data([0x40, 2, 0, 7]), "inbound QoS1 ACK")
        print("iOS offline contracts: PASS (\(checks) assertions; production parser/wire only; no transport/device verification)")
    }
}
