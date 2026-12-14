import Foundation

/// Run with the production Foundation codec, independently of Network/UIKit and Models.swift.
@main
@MainActor
struct LocalHeadUnitLinkTest {
    static var passed = 0
    static func check(_ value: @autoclosure () -> Bool, _ message: String) {
        precondition(value(), message)
    }
    static func test(_ name: String, _ body: () throws -> Void) rethrows {
        try body(); passed += 1; print("PASS \(name)")
    }
    static func data(_ sequence: UInt32, _ text: String) -> LocalTCPFrames.Frame {
        LocalTCPFrames.Frame(sequence: sequence, kind: .data, payload: Data(text.utf8))
    }
    static func end(_ sequence: UInt32 = 1) -> LocalTCPFrames.Frame {
        LocalTCPFrames.Frame(sequence: sequence, kind: .end, payload: Data([0]))
    }
    static func expect(_ failure: LocalTCPFrames.Failure, _ body: () throws -> Void) {
        do { try body(); preconditionFailure("Expected \(failure.rawValue)") }
        catch let error as LocalTCPFrames.Failure { check(error == failure, "exact failure code") }
        catch { preconditionFailure("Unexpected error \(error)") }
    }
    static func main() throws {
        test("Unicode single-level ID and exact UTF8 boundaries") {
            let accepted: [String] = ["CAR-A", "车辆甲", " 车辆甲 🚙 ", "e\u{301}", "é", "id\t", "\u{feff}车",
                            String(repeating: "a", count: 65535), String(repeating: "车", count: 21845), String(repeating: "🚙", count: 16383) + "abc"]
            for value in accepted { check(LocalTCPFrames.validVehicleId(value), "valid Unicode ID") }
            let rejected: [String] = ["", " ", "\t\r\n", "\u{85}", "\u{a0}\u{1680}\u{2000}\u{2001}\u{2002}\u{2003}\u{2004}\u{2005}\u{2006}\u{2007}\u{2008}\u{2009}\u{200a}\u{2028}\u{2029}\u{202f}\u{205f}\u{3000}",
                            "car/a", "car+a", "car#a", "car\u{0}", String(UnicodeScalar(0xFDD0)!), String(UnicodeScalar(0xFDEF)!), String(UnicodeScalar(0xFFFE)!), String(UnicodeScalar(0xFFFF)!), String(UnicodeScalar(0x1FFFE)!), String(UnicodeScalar(0x10FFFF)!),
                            String(repeating: "a", count: 65536), String(repeating: "车", count: 21845) + "x", String(repeating: "🚙", count: 16384)]
            for value in rejected { check(!LocalTCPFrames.validVehicleId(value), "invalid Unicode ID") }
            let decomposed = Data(" e\u{301} 联动=车辆状态".utf8), composed = Data(" é 联动=车辆状态".utf8)
            check(decomposed != composed, "wire bytes preserve Unicode normalization form")
        }
        #if LOCAL_HEADUNIT_NATIVE_TESTS
        try test("native configuration preserves untrimmed ID and exact query bytes") {
            let id = " 车辆e\u{301}🚙 "
            let configuration = try LocalHeadUnitLink.Configuration(vehicleId: id, headUnitHost: "127.0.0.1")
            check(Array(configuration.vehicleId.utf8) == Array(id.utf8), "configuration preserves ID bytes")
            let query = Data((configuration.vehicleId + "联动=车辆状态").utf8)
            check(query != Data((id.trimmingCharacters(in: .whitespacesAndNewlines) + "联动=车辆状态").utf8), "query keeps whitespace")
            do {
                _ = try LocalHeadUnitLink.Configuration(vehicleId: "car/a", headUnitHost: "127.0.0.1")
                preconditionFailure("Invalid configuration admitted")
            } catch let error as LocalHeadUnitLink.LinkError { check(error.code == "LOCAL_INVALID_VEHICLE_ID", "fixed configuration error") }
        }
        #endif
        try test("CRC16 MODBUS vector / canonical END wire") {
            check(LocalTCPFrames.crc16(Data("123456789".utf8)) == 0x4b37, "MODBUS vector")
            let expected = Data([0xaa,0x55,0,0,0,1,0,0,0,3,0,0,0,1,0,0,0x40,0xbf,0])
            let wire = try LocalTCPFrames.control(sequence: 1, kind: .end)
            check(wire == expected, "cross-language END vector")
        }
        try test("byte fragments, coalescing, binary UTF8 split across chunks") {
            let bytes = Data("你好".utf8)
            let first = LocalTCPFrames.Frame(sequence: 0, kind: .data, payload: Data(bytes.prefix(2)))
            let second = LocalTCPFrames.Frame(sequence: 1, kind: .data, payload: Data(bytes.dropFirst(2)))
            var stream = try LocalTCPFrames.encode(first)
            stream.append(try LocalTCPFrames.encode(second)); stream.append(try LocalTCPFrames.encode(end()))
            var decoder = LocalTCPFrames.Decoder(), receiver = LocalTCPFrames.Receiver()
            var messages: [Data] = []
            for byte in stream {
                for frame in try decoder.append(Data([byte])) {
                    let result = try receiver.accept(frame)
                    if let payload = result.payload { messages.append(payload) }
                }
            }
            check(messages == [bytes], "assemble UTF8 only once")
            var together = LocalTCPFrames.Decoder()
            let frames = try together.append(stream)
            check(frames.count == 3 && frames[0] == first && frames[1] == second, "coalesced frames")
        }
        try test("matching duplicates including zero ACK without resetting assembly") {
            var receiver = LocalTCPFrames.Receiver()
            let a = data(0, "a"), b = data(1, "b")
            for frame in [a, b, a, b] {
                let result = try receiver.accept(frame)
                check(result.reply?.kind == .ack && result.payload == nil && result.abort == nil, "duplicate ACK")
            }
            let result = try receiver.accept(end())
            check(result.payload == Data("ab".utf8), "no duplicate delivery")
            let duplicateEnd = try receiver.accept(end())
            check(duplicateEnd.abort == .badEnd && duplicateEnd.reply?.kind == .nack, "duplicate end not delivered")
        }
        try test("CRC NACK followed by a correct retry") {
            var receiver = LocalTCPFrames.Receiver()
            let frame = LocalTCPFrames.Frame(sequence: 0, kind: .data, payload: Data([1]), checksum: 0)
            let bad = try receiver.accept(frame)
            check(bad.reply?.kind == .nack && bad.abort == nil, "recoverable CRC failure")
            let good = try receiver.accept(data(0, "a"))
            check(good.reply?.kind == .ack, "retry ACK")
            let complete = try receiver.accept(end())
            check(complete.payload == Data("a".utf8), "retry message")
        }
        try test("conflicting duplicate and sequence gap abort") {
            var receiver = LocalTCPFrames.Receiver()
            _ = try receiver.accept(data(0, "a"))
            let conflict = try receiver.accept(data(0, "b"))
            check(conflict.abort == .conflictingDuplicate && conflict.reply?.kind == .nack, "different duplicate")
            let gap = try receiver.accept(data(1, "a"))
            check(gap.abort == .sequenceGap, "must begin zero")
        }
        test("bad magic and huge unsigned length rejected") {
            expect(.badMagic) { var decoder = LocalTCPFrames.Decoder(); _ = try decoder.append(Data([0xaa,0x54])) }
            expect(.badLength) {
                var decoder = LocalTCPFrames.Decoder()
                _ = try decoder.append(Data([0xaa,0x55,0,0,0,0,0,0,0,0,0xff,0xff,0xff,0xff,0,0,0,0]))
            }
            expect(.badType) {
                var decoder = LocalTCPFrames.Decoder()
                _ = try decoder.append(Data([0xaa,0x55,0,0,0,0,0,0,0,4,0,0,0,1,0,0,0,0]))
            }
        }
        try test("strict END sequence, zero payload, CRC, nonempty assembly") {
            for terminal in [end(2), LocalTCPFrames.Frame(sequence: 1, kind: .end, payload: Data([1])),
                             LocalTCPFrames.Frame(sequence: 1, kind: .end, payload: Data([0]), checksum: 0)] {
                var receiver = LocalTCPFrames.Receiver(); _ = try receiver.accept(data(0, "a"))
                let result = try receiver.accept(terminal)
                check(result.abort == .badEnd && result.payload == nil, "strict terminal")
            }
            var receiver = LocalTCPFrames.Receiver()
            let empty = try receiver.accept(end())
            check(empty.abort == .badEnd, "empty END fails")
        }
        test("ACK/NACK body and checksum are inspectable") {
            check(LocalTCPFrames.Frame(sequence: 0, kind: .ack, payload: Data([0])).validControl, "ACK valid")
            check(!LocalTCPFrames.Frame(sequence: 0, kind: .nack, payload: Data([1])).validControl, "NACK nonzero invalid")
            check(!LocalTCPFrames.Frame(sequence: 0, kind: .ack, payload: Data([0]), checksum: 0).validControl, "ACK CRC invalid")
        }
        try test("one MiB accepted, overflow and chunk count bounded") {
            var receiver = LocalTCPFrames.Receiver(), remaining = LocalTCPFrames.maximumMessageBytes
            var sequence: UInt32 = 0
            while remaining > 0 {
                let count = min(remaining, LocalTCPFrames.maximumChunkBytes)
                let result = try receiver.accept(LocalTCPFrames.Frame(sequence: sequence, kind: .data, payload: Data(repeating: 0, count: count)))
                check(result.reply?.kind == .ack && result.abort == nil, "limit chunk")
                remaining -= count; sequence += 1
            }
            let complete = try receiver.accept(end())
            check(complete.payload?.count == LocalTCPFrames.maximumMessageBytes, "exact size")
            for seq in 0..<16 { _ = try receiver.accept(LocalTCPFrames.Frame(sequence: UInt32(seq), kind: .data, payload: Data(repeating: 0, count: 65000))) }
            let overflow = try receiver.accept(LocalTCPFrames.Frame(sequence: 16, kind: .data, payload: Data(repeating: 0, count: 8577)))
            check(overflow.abort == .messageLimit, "byte limit")
            receiver.reset()
            for seq in 0..<LocalTCPFrames.maximumChunks { _ = try receiver.accept(data(UInt32(seq), "x")) }
            let countOverflow = try receiver.accept(data(UInt32(LocalTCPFrames.maximumChunks), "x"))
            check(countOverflow.abort == .messageLimit, "allocation limit")
        }
        test("monotonic frame/message deadlines") {
            expect(.frameTimeout) {
                var decoder = LocalTCPFrames.Decoder(); _ = try decoder.append(Data([0xaa]), now: 10)
                try decoder.checkDeadline(now: 13, timeout: 3)
            }
            expect(.messageTimeout) {
                var receiver = LocalTCPFrames.Receiver(); _ = try receiver.accept(data(0, "a"), now: 10)
                try receiver.checkDeadline(now: 40, timeout: 30)
            }
        }
        test("UTF8 is strict after complete assembly") {
            expect(.invalidUTF8) { try LocalTCPFrames.requireUTF8(Data([0xc3,0x28])) }
            expect(.invalidUTF8) { try LocalTCPFrames.requireUTF8(Data()) }
        }
        print("PASS \(passed)/\(passed) Foundation codec tests")
    }
}
