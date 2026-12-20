// Contract runtime: compile with production Types/WireAdapter/Authorizer.
// Linux runner transparently substitutes cryptographic primitives only; it does not test AES/Keychain.
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private func expect(_ condition: Bool, _ message: String) throws {
    if !condition { throw Failure(message: message) }
}
private struct Failure: Error { let message: String }
private struct PlainOuter: OfficialCloudOuterCodec {
    func seal(_ data: Data, mode: OfficialCloudOuterMode) throws -> String { "TEST:" + data.base64EncodedString() }
    func open(_ encoded: String) throws -> Data {
        guard encoded.hasPrefix("TEST:"), let data = Data(base64Encoded: String(encoded.dropFirst(5))) else { throw OfficialCloudError.invalidJSON }
        return data
    }
}
private struct BrokenOuter: OfficialCloudOuterCodec {
    func seal(_ data: Data, mode: OfficialCloudOuterMode) throws -> String { throw OfficialCloudError.outerModeUnsupported }
    func open(_ encoded: String) throws -> Data { throw OfficialCloudError.outerModeUnsupported }
}
private final class SessionBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: OfficialAuthorizationSession?
    private var saved: [OfficialAuthorizationSession] = []
    init(_ session: OfficialAuthorizationSession?) { value = session }
    func get() -> OfficialAuthorizationSession? { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ session: OfficialAuthorizationSession?) { lock.lock(); defer { lock.unlock() }; value = session }
    func save(_ session: OfficialAuthorizationSession) {
        lock.lock(); defer { lock.unlock() }
        saved.append(session); value = session
    }
    func saveCount() -> Int { lock.lock(); defer { lock.unlock() }; return saved.count }
}
// Event callbacks are @Sendable and may run on a different executor from the test.
private final class AuthEventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [String] = []
    func record(_ event: OfficialQRAuthEvent) {
        let name: String
        switch event {
        case .roundStarted: name = "roundStarted"
        case .qrReady: name = "qrReady"
        case .status: name = "status"
        case .tokenReady: name = "tokenReady"
        case .materialReady: name = "materialReady"
        case .materialUnavailable: name = "materialUnavailable"
        case .issue: name = "issue"
        case .cancelled: name = "cancelled"
        }
        lock.lock(); defer { lock.unlock() }; events.append(name)
    }
    func snapshot() -> [String] { lock.lock(); defer { lock.unlock() }; return events }
}
// Reentrant observer exercises the production store implementation, not a CAS mock.
private final class StoreObserver: @unchecked Sendable {
    private let lock = NSLock()
    private var store: OfficialCloudSessionStore?
    private var observations = 0
    func attach(_ store: OfficialCloudSessionStore) { lock.lock(); defer { lock.unlock() }; self.store = store }
    func changed() {
        lock.lock(); let current = store; lock.unlock()
        _ = try? current?.snapshot() // would deadlock if notification ran under store lock
        lock.lock(); observations += 1; lock.unlock()
    }
    func count() -> Int { lock.lock(); defer { lock.unlock() }; return observations }
}
private struct FastClock: OfficialCloudClock {
    func nowMilliseconds() -> Int64 { 1_700_000_000_000 }
    func monotonicMilliseconds() -> Int64 { 1_000 }
    func sleep(milliseconds: Int64) async throws { try Task.checkCancellation() }
}
private actor PollClock: OfficialCloudClock {
    private var waits: [Int64] = []
    private let onWait: @Sendable (Int) -> Void
    init(onWait: @escaping @Sendable (Int) -> Void = { _ in }) { self.onWait = onWait }
    nonisolated func nowMilliseconds() -> Int64 { 1_700_000_000_000 }
    nonisolated func monotonicMilliseconds() -> Int64 { 1_000 }
    func sleep(milliseconds: Int64) async throws {
        try Task.checkCancellation()
        waits.append(milliseconds)
        onWait(waits.count)
    }
    func delays() -> [Int64] { waits }
}
private actor AuthFlowTransport: OfficialCloudHTTPTransport {
    let session: OfficialAuthorizationSession
    let encryToken: String
    var requests: [URLRequest] = []
    init(session: OfficialAuthorizationSession, encryToken: String) {
        self.session = session; self.encryToken = encryToken
    }
    func send(_ request: URLRequest) async throws -> OfficialCloudHTTPResponse {
        requests.append(request)
        let path = request.url!.lastPathComponent
        let json: String
        switch path {
        case "getServerCurrentTime":
            json = "{\"code\":\"0\",\"serverTime\":\"1700000001000\",\"timeSpan\":\"0\"}"
        case "createQrCode":
            json = "{\"code\":\"0\",\"uuid\":\"fixture-qr-uuid\"}"
        case "getQRCodeStatus":
            json = "{\"code\":\"0\",\"codeStatus\":\"1\",\"appChannel\":\"fixture-channel\"}"
        case "getToken":
            json = OfficialCloudWireAdapter.compactJSON(.object(OfficialCloudObject(strings: [
                ("code", "0"), ("signToken", "authorized-sign"), ("encryToken", encryToken),
                ("passWord", "authorized-command-password"), ("identifier", "fixture-account"),
                ("identifierType", "0"), ("objective", "TESTVIN1234567890"), ("vehicleBrand", "fixture-brand"),
                ("appChannel", "fixture-channel"), ("appVersion", "580"), ("softType", "0"), ("terminalType", "1")
            ])))
        case "getVehicleInfo":
            json = "{\"code\":\"0\",\"dk\":\"fixture-dk\",\"bluetoothPassword\":\"fixture-ble-password\",\"authBluetoothProtocol\":\"0\"}"
        case "getWatchBlueInfo":
            json = "{\"code\":\"0\",\"dk\":\"fixture-dk\",\"bluetoothPassword\":\"fixture-ble-password\",\"authBluetoothProtocol\":\"0\"}"
        default:
            json = "{\"code\":\"0\"}"
        }
        return OfficialCloudHTTPResponse(statusCode: 200, body: Data(json.utf8))
    }
    func allRequests() -> [URLRequest] { requests }
}
private actor MockTransport: OfficialCloudHTTPTransport {
    enum Reply: Sendable { case json(String), status(Int), network, encrypted(String), changeSession, cancel }
    var replies: [Reply]
    var requests: [URLRequest] = []
    let session: OfficialAuthorizationSession
    let box: SessionBox?
    init(_ replies: [Reply], session: OfficialAuthorizationSession, box: SessionBox? = nil) {
        self.replies = replies; self.session = session; self.box = box
    }
    func send(_ request: URLRequest) async throws -> OfficialCloudHTTPResponse {
        requests.append(request)
        guard !replies.isEmpty else { throw Failure(message: "unexpected request") }
        let reply = replies.removeFirst()
        switch reply {
        case .network: throw URLError(.networkConnectionLost)
        case .cancel: throw CancellationError()
        case .status(let code): return OfficialCloudHTTPResponse(statusCode: code, body: Data())
        case .changeSession:
            box?.set(nil)
            return OfficialCloudHTTPResponse(statusCode: 200, body: Data("{\"code\":\"0\",\"requestSerial\":\"real-serial\"}".utf8))
        case .json(let json): return OfficialCloudHTTPResponse(statusCode: 200, body: Data(json.utf8))
        case .encrypted(let plain):
            let cipher = try OfficialCloudCrypto.encrypt(plain, base64Key: session.encryToken!)
            let json = OfficialCloudWireAdapter.compactJSON(.object(OfficialCloudObject(strings: [("code", "0"), ("respondData", cipher)])))
            return OfficialCloudHTTPResponse(statusCode: 200, body: Data(json.utf8))
        }
    }
    func allRequests() -> [URLRequest] { requests }
}
private actor GateTransport: OfficialCloudHTTPTransport {
    let gatedEndpoint: String?
    let failGate: Bool
    var continuation: CheckedContinuation<Void, Never>?
    var entered = false
    var requests: [URLRequest] = []
    init(gatedEndpoint: String? = nil, failGate: Bool = false) {
        self.gatedEndpoint = gatedEndpoint; self.failGate = failGate
    }
    func send(_ request: URLRequest) async throws -> OfficialCloudHTTPResponse {
        requests.append(request)
        let path = request.url!.path
        if gatedEndpoint == nil || path.hasSuffix("/" + gatedEndpoint!) {
            entered = true
            // Deliberately ignore Task cancellation: emulate a transport that returns late.
            await withCheckedContinuation { continuation = $0 }
            if failGate { throw URLError(.networkConnectionLost) }
        }
        let json: String
        if path.hasSuffix("/getServerCurrentTime") {
            json = "{\"code\":\"0\",\"serverTime\":\"1700000001000\",\"timeSpan\":\"0\"}"
        } else if path.hasSuffix("/createQrCode") {
            json = "{\"code\":\"0\",\"uuid\":\"fixture-qr-uuid\"}"
        } else if path.hasSuffix("/getQRCodeStatus") {
            json = "{\"code\":\"0\",\"codeStatus\":\"1\",\"appChannel\":\"fixture-channel\"}"
        } else if path.hasSuffix("/getToken") {
            // exchangeToken consumes these top-level fields; use a genuine 32-byte
            // key so a missing cancellation guard could proceed into material calls.
            let key = Data(repeating: 2, count: 32).base64EncodedString()
            json = OfficialCloudWireAdapter.compactJSON(.object(OfficialCloudObject(strings: [
                ("code", "0"), ("signToken", "authorized-sign"), ("encryToken", key),
                ("passWord", "authorized-command-password"), ("identifier", "fixture-account"),
                ("objective", "TESTVIN1234567890"), ("vehicleBrand", "fixture-brand")
            ])))
        } else if path.hasSuffix("/getVehicleInfo") {
            json = "{\"code\":\"0\",\"model\":\"Refreshed Model\"}"
        } else if path.hasSuffix("/getWatchBlueInfo") {
            json = "{\"code\":\"0\",\"bluetoothPassword\":\"fixture-ble-password\",\"authBluetoothProtocol\":\"0\"}"
        } else {
            json = "{\"requestSerial\":\"serial\"}"
        }
        return OfficialCloudHTTPResponse(statusCode: 200, body: Data(json.utf8))
    }
    func isEntered() -> Bool { entered }
    func release() { continuation?.resume(); continuation = nil }
    func allRequests() -> [URLRequest] { requests }
}

private actor ControlGateTransport: OfficialCloudHTTPTransport {
    let gateReceipt: Bool
    let response: String
    var requests: [URLRequest] = []
    var entered = false
    var continuation: CheckedContinuation<Void, Never>?
    init(response: String, gateReceipt: Bool = false) { self.response = response; self.gateReceipt = gateReceipt }
    func send(_ request: URLRequest) async throws -> OfficialCloudHTTPResponse {
        requests.append(request)
        let path = request.url!.path
        let gated = path.hasSuffix(gateReceipt ? "/remoteControlResult" : "/remoteControl")
        if gated {
            entered = true
            await withCheckedContinuation { continuation = $0 }
            return OfficialCloudHTTPResponse(statusCode: 200, body: Data(response.utf8))
        }
        let json: String
        if path.hasSuffix("/vehicleRealTimeRequest") {
            json = "{\"requestSerial\":\"real-serial\"}"
        } else if path.hasSuffix("/vehicleRealTimeResult") {
            json = "{\"time\":1700000000,\"elecPercent\":81}"
        } else if path.hasSuffix("/remoteControl") {
            json = "{\"uuid\":\"receipt-uuid\"}"
        } else { json = "{}" }
        return OfficialCloudHTTPResponse(statusCode: 200, body: Data(json.utf8))
    }
    func isEntered() -> Bool { entered }
    func release() { continuation?.resume(); continuation = nil }
    func allRequests() -> [URLRequest] { requests }
}

@main struct OfficialCloudControlContractTest {
    static func fixture() throws -> OfficialAuthorizationSession {
        let device = OfficialCloudDevice(model: "TestPhone", brand: "Apple", name: "Fixture", systemName: "iOS", systemVersion: "18")
        var session = try OfficialAuthorizationSession(watchImei: Data(repeating: 1, count: 32).base64EncodedString(), device: device)
        session.signToken = "fixture-sign"; session.encryToken = Data(repeating: 2, count: 32).base64EncodedString()
        session.cloudPassWord = "fixture-command-password"; session.identifier = "fixture-account"
        session.objective = "TESTVIN1234567890"; session.vehicleBrand = "fixture-brand"
        session.vehicle = OfficialCloudVehicle(vin: session.objective!, autoType: "car-type", energyType: "energy", tboxVersion: "tbox", airType: "3", model: "Model", alias: "Car")
        return session
    }
    private static func authorizer(_ transport: OfficialCloudHTTPTransport, _ box: SessionBox,
                           codec: OfficialCloudOuterCodec = PlainOuter(), clock: OfficialCloudClock = FastClock()) -> OfficialCloudAuthorizer {
        OfficialCloudAuthorizer(transport: transport, clock: clock, codec: codec,
                                sessionLoader: { box.get() }, sessionSaver: { box.save($0) })
    }
    static func submit(_ client: OfficialCloudAuthorizer, _ session: OfficialAuthorizationSession,
                       polls: Int = 10) async throws -> OfficialCloudCommandResult {
        try await client.submitControl(action: .acOn, temperature: 99, authorizationID: session.id,
                                      association: session.vehicleAssociation!, maximumReceiptPolls: polls)
    }
    static func decoded(_ request: URLRequest, session: OfficialAuthorizationSession) throws -> OfficialCloudObject {
        try expect(request.httpMethod == "POST", "POST required")
        try expect(request.url?.host == "dilinkwatchapp-cn.byd.auto", "official host")
        let outer = try OfficialCloudWireAdapter.parseObject(request.httpBody!)
        let checked = String(decoding: try PlainOuter().open(outer["request"]!.scalarString!), as: UTF8.self)
        let body = try OfficialCloudWireAdapter.parseObject(Data(checked.utf8))
        try expect(body["identifier"]?.scalarString == session.identifier, "session identity envelope")
        try expect(body["userType"] == nil, "Android does not append userType")
        for (key, value) in [("ostype", "and"), ("imei", "BANGCLE01234"), ("mac", "00:00:00:00:00:00"),
                              ("model", "WATCH"), ("sdk", "35"), ("mod", "Xiaomi")] {
            try expect(body[key]?.scalarString == value, "Android default outer field: \(key)")
        }
        try expect(body["watchImei"]?.scalarString == session.watchImei, "inner watch identity preserved")
        let suffix = ",\"checkcode\":\"" + body["checkcode"]!.scalarString! + "\"}"
        try expect(checked.hasSuffix(suffix), "checkcode appended last")
        let unsigned = String(checked.dropLast(suffix.count)) + "}"
        try expect(body["checkcode"]?.scalarString == OfficialCloudCrypto.obfuscatedMD5(Data(unsigned.utf8)), "checkcode covers exact outer bytes")
        let plain = try OfficialCloudCrypto.decrypt(body["encryData"]!.scalarString!, base64Key: session.encryToken!)
        return try OfficialCloudWireAdapter.parseObject(Data(plain.utf8))
    }
    private static func verifyHevMileageBounds(session: OfficialAuthorizationSession) async throws {
        var mileageSession = session
        mileageSession.cloudPassWord = nil
        let cases: [(String, String, Double?)] = [
            ("below", "{\"time\":1700000003,\"totalMileage\":1000,\"hevMileage\":900}", 900),
            ("equal", "{\"time\":1700000003,\"totalMileage\":1000,\"hevMileage\":1000}", 1000),
            ("above", "{\"time\":1700000003,\"totalMileage\":1000,\"hevMileage\":1001}", 0),
            ("missing-total", "{\"time\":1700000003,\"hevMileage\":1001}", 1001)
        ]
        for (name, payload, expected) in cases {
            let transport = MockTransport([
                .json("{\"code\":\"0\",\"requestSerial\":\"hev-\(name)\"}"),
                .encrypted(payload)
            ], session: mileageSession)
            let client = authorizer(transport, SessionBox(mileageSession))
            let report = try await client.fetchVehicleStatus(authorizationID: mileageSession.id, maximumPolls: 1)
            try expect(report.hybridMileageKm == expected,
                       "Android HEV mileage bound: \(name), got \(String(describing: report.hybridMileageKm))")
        }
    }

    static func main() async throws {
        let session = try fixture(), association = session.vehicleAssociation!
        let trigger: MockTransport.Reply = .json("{\"code\":\"0\",\"requestSerial\":\"real-serial\"}")
        let awake: MockTransport.Reply = .json("{\"code\":\"0\"}")
        let accepted: MockTransport.Reply = .json("{\"code\":\"0\",\"uuid\":\"receipt-uuid\"}")
        var passed = 0
        func pass(_ label: String) { passed += 1; print("PASS \(label)") }

        do {
            let box = SessionBox(session)
            let transport = MockTransport([.json("{\"code\":\"0\",\"vin\":\"TESTVIN1234567890\",\"autoPlate\":\"陕AF98214\",\"modelName\":\"宋PLUS DM-i\",\"vehicleBrand\":\"BYD\"}")], session: session)
            let summary = try await authorizer(transport, box).refreshVehicleIdentity(authorizationID: session.id)
            try expect(summary.model == "宋PLUS DM-i" && summary.plate == "陕AF98214" && summary.vehicleBrand == "BYD", "identity metadata refresh")
            try expect(box.get()?.vehicle.model == "宋PLUS DM-i" && box.get()?.vehicle.plate == "陕AF98214", "identity metadata persisted")
            pass("vehicleInfo identity refresh persists model/plate/brand through CAS")
        }
        do {
            var fallbackSession = session
            fallbackSession.vehicleBrand = nil
            let box = SessionBox(fallbackSession)
            let transport = MockTransport([
                .json("{\"code\":\"0\",\"vin\":\"TESTVIN1234567890\"}"),
                .json("{\"code\":\"0\",\"vehicleBrand\":\"BYD\",\"plateNumber\":\"陕AF98214\",\"seriesName\":\"宋PLUS DM-i\"}")
            ], session: fallbackSession)
            let summary = try await authorizer(transport, box).refreshVehicleIdentity(authorizationID: fallbackSession.id)
            try expect(summary.vehicleBrand == "BYD" && summary.plate == "陕AF98214", "watchBlueInfo fallback")
            try expect(await transport.allRequests().count == 2, "vehicleInfo before watchBlueInfo")
            pass("watchBlueInfo fills identity fields missing from vehicleInfo")
        }
        do {
            let box = SessionBox(session)
            let transport = MockTransport([.json("{\"code\":\"0\",\"vin\":\"TESTVIN1234567890\",\"autoPlate\":\"陕AF98214\",\"modelName\":\"宋PLUS DM-i\",\"vehicleBrand\":\"BYD\"}")], session: session)
            let summary = try await authorizer(transport, box).refreshVehicleIdentity(authorizationID: session.id)
            try expect(summary.model == "宋PLUS DM-i" && summary.plate == "陕AF98214" && summary.vehicleBrand == "BYD", "identity metadata refresh")
            try expect(box.get()?.vehicle.model == "宋PLUS DM-i" && box.get()?.vehicle.plate == "陕AF98214", "identity metadata persisted")
            pass("vehicleInfo identity refresh persists model/plate/brand through CAS")
        }
        do {
            let box = SessionBox(session)
            let transport = MockTransport([trigger, awake, accepted, .encrypted("{\"res\":1}"), .encrypted("{\"res\":2,\"secret\":\"should-not-escape\"}")], session: session)
            let client = authorizer(transport, box)
            let summary = try await client.storedSessionSummary()!
            try expect(summary.hasToken && summary.hasCloudPassword && summary.maskedVIN != session.resolvedVIN && summary.model == "Model", "summary")
            var malformedIdentity = session
            malformedIdentity.vehicle = OfficialCloudVehicle(vin: session.resolvedVIN, autoType: "type", energyType: "energy", tboxVersion: "tbox", airType: "3", model: "2", alias: "2")
            malformedIdentity.vehicleBrand = "2"
            let malformedSummary = try await authorizer(MockTransport([], session: malformedIdentity), SessionBox(malformedIdentity)).storedSessionSummary()!
            try expect(malformedSummary.model.isEmpty && malformedSummary.alias.isEmpty && malformedSummary.vehicleBrand.isEmpty, "numeric identity fields are suppressed")
            pass("invalid numeric vehicle identity fields are suppressed")
            let result = try await submit(client, session)
            try expect(result.protocolState == .confirmedByProtocol && result.physicalState == .notObserved && result.polls == 2, "protocol/physical split")
            try expect(result.rawReceipt == "\"res\":2" && !(result.rawReceipt ?? "").contains("secret"), "receipt redaction")
            let requests = await transport.allRequests()
            let paths = requests.map { $0.url!.path }
            try expect(paths == ["/watch/vehicleInfo/vehicle/vehicleRealTimeRequest", "/watch/control/rc/remoteAwakeRequest", "/watch/control/rc/remoteControl", "/watch/control/rc/remoteControlResult", "/watch/control/rc/remoteControlResult"], "exact paths")
            let serialParams = try decoded(requests[0], session: session)
            try expect(Set(serialParams.fields.map { $0.key }) == Set(["vin", "energyType", "version", "tboxVersion"]), "trigger exact params")
            let control = try decoded(requests[2], session: session)
            try expect(Set(control.fields.map { $0.key }) == Set(["vin", "tboxVersion", "requestSerial", "autoType", "commandPwd", "commandType", "controlParamsMap", "source", "version", "deviceType"]), "control exact params")
            try expect(control["requestSerial"]?.scalarString == "real-serial" && control["commandPwd"]?.scalarString == session.cloudPassWord && control["commandType"]?.scalarString == "OPENAIR", "control original serial/password/action")
            try expect(control["controlParamsMap"]?.scalarString == OfficialCloudWireAdapter.controlParams(action: .acOn, temperature: 33, airType: "3"), "control params use existing bounded mapping")
            let receipt = try decoded(requests[3], session: session)
            try expect(receipt["requestSerial"]?.scalarString == "receipt-uuid" && receipt["commandPwd"] == nil, "receipt uses uuid not trigger serial")
            _ = try await client.queryControlReceipt(result)
            try expect(await transport.allRequests().count == 5, "terminal receipt does not repoll")
            pass("paths, parameters, privacy, protocol/physical semantics, terminal query")
        }
        for failure in [MockTransport.Reply.network, .status(503), .json("not-json"), .cancel] {
            let transport = MockTransport([trigger, awake, failure], session: session)
            let client = authorizer(transport, SessionBox(session))
            let result = try await submit(client, session)
            try expect(result.protocolState == .deliveryUnknown && result.physicalState == .notObserved, "ambiguous send")
            _ = try await client.queryControlReceipt(result)
            try expect(await transport.allRequests().count == 3, "never replay control")
        }
        pass("network/HTTP/malformed/cancelled send ambiguity never replays")
        do {
            let transport = MockTransport([trigger, awake, .json("{\"code\":\"0\"}")], session: session)
            let result = try await submit(authorizer(transport, SessionBox(session)), session)
            try expect(result.protocolState == .acceptedWithoutReceipt && result.receiptUUID == nil && result.polls == 0, "missing uuid")
            pass("accepted without UUID is not execution")
        }
        do {
            let transport = MockTransport([trigger, .network, accepted, .encrypted("{\"res\":3}")], session: session)
            let result = try await submit(authorizer(transport, SessionBox(session)), session)
            try expect(result.protocolState == .failedByProtocol && result.physicalState == .notObserved, "failed protocol")
            pass("best-effort wake and failed protocol")
        }
        do {
            let transport = MockTransport([trigger, awake, accepted] + Array(repeating: .encrypted("{\"res\":1}"), count: 10) + [.encrypted("{\"res\":2}")], session: session)
            let client = authorizer(transport, SessionBox(session))
            let result = try await submit(client, session)
            try expect(result.protocolState == .pollingExhausted && result.polls == 10, "10 polls")
            let next = try await client.queryControlReceipt(result, maximumPolls: 1)
            try expect(next.protocolState == .confirmedByProtocol && next.polls == 11, "query resume")
            try expect(await transport.allRequests().filter { $0.url!.path.hasSuffix("/remoteControl") }.count == 1, "one submit only")
            pass("bounded polling and query-only resume")
        }
        for reply in [MockTransport.Reply.network, .cancel, .json("{\"code\":\"12\",\"message\":\"private\"}")] {
            let transport = MockTransport([trigger, awake, accepted, reply], session: session)
            let result = try await submit(authorizer(transport, SessionBox(session)), session)
            try expect(result.protocolState == (isCancellation(reply) ? .cancelled : .pollingInterrupted), "query interrupted")
            try expect(result.issue != nil, "sanitized issue")
        }
        pass("poll transport/cancellation/business error state")
        do {
            let transport = MockTransport([.json("{}")], session: session)
            do { _ = try await submit(authorizer(transport, SessionBox(session)), session); throw Failure(message: "expected missing serial") }
            catch OfficialCloudError.missingRequestSerial {}
            try expect(await transport.allRequests().count == 1, "no fabricated serial")
            pass("missing serial stops before control")
        }
        do {
            let box = SessionBox(session), transport = MockTransport([.changeSession], session: session)
            // The change hook needs the same box as the loader.
            let changing = MockTransport([.changeSession], session: session, box: box)
            do { _ = try await submit(authorizer(changing, box), session); throw Failure(message: "expected stale") }
            catch OfficialCloudError.staleAuthorization {}
            _ = transport
            try expect(await changing.allRequests().count == 1, "stale session stops")
            pass("session changes across await stop control")
        }
        do {
            let transport = MockTransport([], session: session), client = authorizer(transport, SessionBox(session))
            do { _ = try await client.triggerVehicleStatus(authorizationID: UUID(), association: association); throw Failure(message: "expected identity failure") }
            catch OfficialCloudError.staleAuthorization {}
            let other = OfficialCloudVehicleAssociation(vin: "OTHER", identifier: association.identifier, vehicleBrand: association.vehicleBrand)
            do { _ = try await client.triggerVehicleStatus(authorizationID: session.id, association: other); throw Failure(message: "expected mismatch") }
            catch OfficialCloudError.vehicleMismatch {}
            var noPassword = session; noPassword.cloudPassWord = nil
            do { _ = try await submit(authorizer(transport, SessionBox(noPassword)), noPassword); throw Failure(message: "expected missing password") }
            catch OfficialCloudError.missingCloudPassword {}
            do { _ = try await submit(authorizer(transport, SessionBox(session), codec: BrokenOuter()), session); throw Failure(message: "expected seal error") }
            catch OfficialCloudError.outerModeUnsupported {}
            try expect(await transport.allRequests().isEmpty, "validation and seal failure send nothing")
            pass("identity/password validation and no plaintext fallback")
        }
        do {
            let gate = GateTransport(), client = authorizer(gate, SessionBox(session))
            let task = Task { try await client.triggerVehicleStatus(authorizationID: session.id, association: association) }
            while !(await gate.isEntered()) { await Task.yield() }
            do { _ = try await submit(client, session); throw Failure(message: "expected busy") }
            catch OfficialCloudError.operationBusy {}
            await client.cancelCurrentOperation()
            await gate.release()
            do { _ = try await task.value; throw Failure(message: "expected cancelled") }
            catch is CancellationError {}
            try expect(!(await client.isRunning), "lock released")
            pass("actor operation exclusion, explicit cancellation, lock cleanup")
        }
        for interruption in 0..<4 {
            for hasUUID in [false, true] {
                for polls in [0, 10] {
                    let box = SessionBox(session)
                    let gate = ControlGateTransport(response: hasUUID ? "{\"uuid\":\"late-uuid\"}" : "{}")
                    let client = authorizer(gate, box)
                    let task = Task { try await submit(client, session, polls: polls) }
                    while !(await gate.isEntered()) { await Task.yield() }
                    switch interruption {
                    case 0: await client.cancelCurrentOperation()
                    case 1: await client.clearStoredSession()
                    case 2: box.set(nil)
                    default: task.cancel()
                    }
                    await gate.release()
                    let result = try await task.value
                    try expect(result.protocolState == (interruption == 2 ? .pollingInterrupted : .cancelled), "late POST interruption state")
                    try expect(result.issue != nil && result.physicalState == .notObserved && result.polls == 0, "late POST remains possibly delivered")
                    try expect(result.requestSerial == "real-serial", "late POST retains operation serial")
                    // Restore the injected session so query failure proves history was not recreated.
                    box.set(session)
                    do { _ = try await client.queryControlReceipt(result); throw Failure(message: "late history recreated") }
                    catch OfficialCloudError.staleAuthorization {}
                    try expect(await gate.allRequests().count == 3, "late response never sends receipt or replays POST")
                    try expect(!(await client.isRunning), "late response releases lock")
                }
            }
        }
        pass("late POST cancel/clear/session/task interruption with UUID/no UUID and zero/default polls")
        for queryOnly in [false, true] {
            let gate = ControlGateTransport(response: "{}", gateReceipt: true)
            let client = authorizer(gate, SessionBox(session))
            let previous = queryOnly ? try await submit(client, session, polls: 0) : nil
            let task = Task { () throws -> OfficialCloudCommandResult in
                if let previous { return try await client.queryControlReceipt(previous) }
                return try await submit(client, session)
            }
            while !(await gate.isEntered()) { await Task.yield() }
            await client.clearStoredSession()
            await gate.release()
            let result = try await task.value
            try expect(result.protocolState == .cancelled && result.issue != nil, "late poll cancellation")
            do { _ = try await client.queryControlReceipt(result); throw Failure(message: "poll history recreated") }
            catch OfficialCloudError.staleAuthorization {}
            try expect(await gate.allRequests().filter { $0.url!.path.hasSuffix("/remoteControl") }.count == 1, "poll clear never replays")
        }
        pass("clear during submit/query receipt await never recreates history")
        do {
            let box = SessionBox(session)
            let client = authorizer(MockTransport([], session: session), box)
            try expect(try await client.storedSessionSummary()!.canControl, "valid summary ready")
            var invalid = session; invalid.vehicle.tboxVersion = ""
            box.set(invalid)
            try expect(!(try await client.storedSessionSummary()!.canControl), "summary requires tbox")
            invalid = session; invalid.cloudPassWord = nil
            box.set(invalid)
            try expect(!(try await client.storedSessionSummary()!.canControl), "summary requires command password")
        }
        pass("summary readiness uses control prerequisites")
        do {
            var mergedSession = session
            mergedSession.cloudPassWord = nil
            let box = SessionBox(mergedSession)
            let transport = MockTransport([
                .json("{\"code\":\"0\",\"requestSerial\":\"merged-serial\"}"),
                .encrypted("{\"time\":1700000100,\"elecPercent\":82,\"totalMileage\":18342,\"hevMileage\":1250,\"engineOn\":false,\"locked\":true,\"windowsOpen\":0,\"doorOpen\":0,\"charging\":false,\"consumption\":\"(6.9度+3.3升)/百公里\"}")
            ], session: mergedSession)
            let telemetry = try await authorizer(transport, box).fetchVehicleStatus(authorizationID: mergedSession.id, maximumPolls: 1)
            let decoded = try JSONDecoder().decode(OfficialCloudTelemetry.self, from: try JSONEncoder().encode(telemetry))
            try expect(decoded.locked == true && decoded.engineOn == false && decoded.windowsOpen == 0
                       && decoded.doorOpen == 0 && decoded.consumption == "(6.9度+3.3升)/百公里", "merged state cache round trip")
            pass("Android merged state fields round trip through telemetry cache")
        }
        do {
            var telemetrySession = session
            telemetrySession.identifier = nil
            telemetrySession.cloudPassWord = nil
            telemetrySession.vehicle.tboxVersion = " tbox "
            let box = SessionBox(telemetrySession)
            let transport = MockTransport([
                .json("{\"code\":\"0\",\"requestSerial\":\"telemetry-serial\"}"),
                .encrypted("{\"time\":0}"),
                .encrypted("{\"time\":1700000000,\"enduranceMileage\":600,\"elecPercent\":82,\"evEndurance\":420,\"oilPercent\":47,\"oilEndurance\":610,\"totalMileage\":18342,\"hevMileage\":1250,\"engineOn\":false,\"locked\":true,\"windowsOpen\":0,\"doorOpen\":0,\"charging\":false,\"consumption\":\"(6.9度+3.3升)/百公里\"}"),
            ], session: telemetrySession)
            let client = authorizer(transport, box)
            let summary = try await client.storedSessionSummary()!
            try expect(summary.hasToken && !summary.hasCloudPassword, "telemetry session token/password summary")
            try expect(summary.canReadVehicleData && !summary.canControl, "telemetry readiness is independent from command credentials")

            let telemetry = try await client.fetchVehicleStatus(authorizationID: telemetrySession.id, maximumPolls: 3)
            try expect(telemetry.snapshotTimeSeconds == 1_700_000_000, "telemetry snapshot time")
            try expect(telemetry.elecPercent == 82 && telemetry.evEnduranceKm == 420, "electric percentage and endurance fallback")
            try expect(telemetry.oilPercent == 47 && telemetry.oilEnduranceKm == 610, "fuel percentage and endurance")
            try expect(telemetry.totalMileageKm == 18_342 && telemetry.hybridMileageKm == 1_250, "mileage fields")
            try expect(telemetry.engineOn == false && telemetry.locked == true && telemetry.windowsOpen == 0 && telemetry.doorOpen == 0, "Android merged state fields")
            try expect(telemetry.charging == false && telemetry.consumption == "(6.9度+3.3升)/百公里", "Android charging and consumption fields")

            let requests = await transport.allRequests()
            try expect(requests.map { $0.url!.lastPathComponent } == ["vehicleRealTimeRequest", "vehicleRealTimeResult", "vehicleRealTimeResult"], "telemetry trigger and zero-time retry paths")
            func telemetryPayload(_ request: URLRequest) throws -> OfficialCloudObject {
                let outer = try OfficialCloudWireAdapter.parseObject(request.httpBody!)
                let body = try OfficialCloudWireAdapter.parseObject(PlainOuter().open(outer["request"]!.scalarString!))
                let plain = try OfficialCloudCrypto.decrypt(body["encryData"]!.scalarString!, base64Key: telemetrySession.encryToken!)
                return try OfficialCloudWireAdapter.parseObject(Data(plain.utf8))
            }
            let triggerParams = try telemetryPayload(requests[0])
            try expect(Set(triggerParams.fields.map { $0.key }) == Set(["vin", "energyType", "version", "tboxVersion"]), "telemetry trigger exact parameters without account identifier/password")
            try expect(triggerParams["tboxVersion"]?.scalarString == "tbox", "telemetry trigger trims tbox version")
            let resultParams = try telemetryPayload(requests[1])
            try expect(Set(resultParams.fields.map { $0.key }) == Set(["vin", "energyType", "tboxVersion", "requestSerial", "version", "support"]), "telemetry result exact parameters")
            try expect(resultParams["tboxVersion"]?.scalarString == "tbox", "telemetry result trims tbox version")
            try expect(resultParams["requestSerial"]?.scalarString == "telemetry-serial" && resultParams["vin"]?.scalarString == telemetrySession.resolvedVIN, "telemetry serial and associated VIN")

            let fallbackTransport = MockTransport([
                .json("{\"code\":\"0\",\"requestSerial\":\"fallback-serial\"}"),
                .encrypted("{\"time\":1700000001,\"evEndurance\":\"invalid\",\"enduranceMileage\":315}")
            ], session: telemetrySession)
            let fallbackClient = authorizer(fallbackTransport, SessionBox(telemetrySession))
            let fallbackTelemetry = try await fallbackClient.fetchVehicleStatus(authorizationID: telemetrySession.id, maximumPolls: 1)
            try expect(fallbackTelemetry.evEnduranceKm == 315, "invalid primary endurance falls back to valid alias")
            pass("telemetry-only readiness, polling, trimmed tbox and Android field mapping without command credentials")
        }
        do {
            var normalizedSession = session
            normalizedSession.cloudPassWord = nil
            let transport = MockTransport([
                .json("{\"code\":\"0\",\"requestSerial\":\"normalized-serial\"}"),
                .encrypted("{\"time\":1700000003,\"battery\":100,\"evRange\":110,\"fuel\":6,\"fuelRange\":111,\"mileage\":54996,\"hevMileage\":24850}")
            ], session: normalizedSession)
            let normalized = try await authorizer(transport, SessionBox(normalizedSession))
                .fetchVehicleStatus(authorizationID: normalizedSession.id, maximumPolls: 1)
            try expect(normalized.elecPercent == 100 && normalized.evEnduranceKm == 110,
                       "Android normalized battery and EV range aliases")
            try expect(normalized.oilPercent == 6 && normalized.oilEnduranceKm == 111,
                       "Android normalized fuel and fuel range aliases")
            try expect(normalized.totalMileageKm == 54_996 && normalized.hybridMileageKm == 24_850,
                       "Android normalized mileage aliases")
            pass("Android WatchCloud.brief normalized energy and mileage fields")
        }
        do {
            var precedenceSession = session
            precedenceSession.cloudPassWord = nil
            let transport = MockTransport([
                .json("{\"code\":\"0\",\"requestSerial\":\"precedence-serial\"}"),
                .encrypted("{\"time\":1700000004,\"elecPercent\":0,\"battery\":100,\"evEndurance\":0,\"evRange\":110,\"oilPercent\":0,\"fuel\":6,\"oilEndurance\":0,\"fuelRange\":111,\"totalMileage\":0,\"mileage\":54996,\"hevMileage\":24850}")
            ], session: precedenceSession)
            let telemetry = try await authorizer(transport, SessionBox(precedenceSession))
                .fetchVehicleStatus(authorizationID: precedenceSession.id, maximumPolls: 1)
            try expect(telemetry.elecPercent == 100 && telemetry.evEnduranceKm == 110
                       && telemetry.oilPercent == 6 && telemetry.oilEnduranceKm == 111
                       && telemetry.totalMileageKm == 54_996,
                       "normalized values override legacy zero aliases")
            pass("Android normalized fields take precedence over legacy zero aliases")
        }
        try await verifyHevMileageBounds(session: session)
        pass("Android HEV mileage is bounded by total mileage when available")
        do {
            var realSession = session
            realSession.cloudPassWord = nil
            let transport = MockTransport([
                .json("{\"code\":\"0\",\"requestSerial\":\"real-report-serial\"}"),
                .encrypted("{\"time\":1700000006,\"battery\":0,\"socPct\":0,\"elecPercent\":26,\"evRange\":0,\"batteryRangeKm\":0,\"enduranceMileage\":22,\"fuel\":0,\"fuelPct\":0,\"oilPercent\":42,\"fuelRange\":0,\"oilEnduranceKm\":0,\"oilEndurance\":474,\"mileage\":0,\"totalMileageKm\":0,\"totalMileage\":55194,\"hevMileage\":24937}")
            ], session: realSession)
            let telemetry = try await authorizer(transport, SessionBox(realSession))
                .fetchVehicleStatus(authorizationID: realSession.id, maximumPolls: 1)
            try expect(telemetry.elecPercent == 26 && telemetry.evEnduranceKm == 22
                       && telemetry.oilPercent == 42 && telemetry.oilEnduranceKm == 474
                       && telemetry.totalMileageKm == 55_194 && telemetry.hybridMileageKm == 24_937,
                       "real report: iOS must not let zero placeholders hide valid Android values")
            pass("real vehicle report keeps 26/22/42/474/55194/24937")
        }
        do {
            var realSession = session
            realSession.cloudPassWord = nil
            let transport = MockTransport([
                .json("{\"code\":\"0\",\"requestSerial\":\"nested-zero-serial\"}"),
                .encrypted("{\"time\":1700000007,\"data\":{\"battery\":0,\"evRange\":0,\"fuel\":0,\"fuelRange\":0,\"mileage\":0,\"hevMileage\":24937},\"vehicle\":{\"elecPercent\":26,\"enduranceMileage\":22,\"oilPercent\":42,\"oilEndurance\":474,\"totalMileage\":55194}}")
            ], session: realSession)
            let telemetry = try await authorizer(transport, SessionBox(realSession))
                .fetchVehicleStatus(authorizationID: realSession.id, maximumPolls: 1)
            try expect(telemetry.elecPercent == 26 && telemetry.evEnduranceKm == 22
                       && telemetry.oilPercent == 42 && telemetry.oilEnduranceKm == 474
                       && telemetry.totalMileageKm == 55_194 && telemetry.hybridMileageKm == 24_937,
                       "nested zero placeholders must not mask real values")
            pass("nested zero placeholders fall through to real values")
        }
        do {
            var embeddedSession = session
            embeddedSession.cloudPassWord = nil
            let embedded = #"{"time":1700000008,"data":"{\"elecPercent\":26,\"enduranceMileage\":22,\"oilPercent\":42,\"oilEndurance\":474,\"totalMileage\":55194,\"hevMileage\":24937}"}"#
            let transport = MockTransport([
                .json("{\"code\":\"0\",\"requestSerial\":\"embedded-json-serial\"}"),
                .encrypted(embedded)
            ], session: embeddedSession)
            let telemetry = try await authorizer(transport, SessionBox(embeddedSession))
                .fetchVehicleStatus(authorizationID: embeddedSession.id, maximumPolls: 1)
            try expect(telemetry.elecPercent == 26 && telemetry.evEnduranceKm == 22
                       && telemetry.oilPercent == 42 && telemetry.oilEnduranceKm == 474
                       && telemetry.totalMileageKm == 55_194 && telemetry.hybridMileageKm == 24_937,
                       "embedded JSON string fields must be visible")
            pass("embedded JSON string telemetry is parsed")
        }
        do {
            var detailSession = session
            detailSession.cloudPassWord = nil
            let transport = MockTransport([
                .json("{\"code\":\"0\",\"requestSerial\":\"detail-serial\"}"),
                .encrypted("{\"time\":1700000005,\"battery\":100,\"evRange\":110}"),
                .encrypted("{\"time\":1700000005,\"leftFrontTirepressure\":245,\"rightFrontTirepressure\":246,\"leftRearTirepressure\":244,\"rightRearTirepressure\":247,\"tire_temp\":[31,32,30,29],\"tempInCar\":24.5,\"tempOutCar\":10,\"inHumidity\":45,\"abs\":0,\"eps\":0,\"ESP\":1,\"warnings\":[\"左前胎压偏低\"]}")
            ], session: detailSession)
            let detail = try await authorizer(transport, SessionBox(detailSession))
                .fetchVehicleStatus(authorizationID: detailSession.id, maximumPolls: 1, includeStatusNow: true)
            try expect(detail.tyreLf == 245 && detail.tyreRf == 246 && detail.tyreLb == 244 && detail.tyreRb == 247,
                       "named tire pressure fields")
            try expect(detail.tyreLfT == 31 && detail.tyreRfT == 32 && detail.tyreLbT == 30 && detail.tyreRbT == 29,
                       "tire temperature array fields")
            try expect(detail.insideTempC == 24.5 && detail.outsideTempC == 10 && detail.insideHumidity == 45,
                       "environment temperature and humidity fields")
            try expect(detail.lampAbs == 0 && detail.lampEps == 0 && detail.lampEsp == 1,
                       "health lamp values")
            try expect(detail.warnings == ["左前胎压偏低"], "health warning list got \(detail.warnings ?? [])")
            pass("Android tire, environment and health fields")
        }
        do {
            let empty: MockTransport.Reply = .encrypted(#"{"time":1700000000}"#)
            let scenarios: [([MockTransport.Reply], Int?, String)] = [
                ([.json(#"{"code":29,"message":"private"}"#)], nil, "business:29"),
                ([trigger, .json(#"{"code":"30"}"#)], 1, "business:30"),
                ([trigger, empty, .encrypted(#"{"code":29,"message":"车辆离线","time":1700000000,"oilPercent":45}"#)], 2, "business:29"),
                ([.encrypted(#"{"code":"TESTVIN1234567890","requestSerial":"private"}"#)], nil, "business:unknown"),
                ([trigger, empty, empty, empty], 3, "noMeasurements")
            ]
            for (replies, round, category) in scenarios {
                let box = SessionBox(session)
                let transport = MockTransport(replies, session: session)
                let client = authorizer(transport, box)
                do {
                    _ = try await client.fetchVehicleStatus(authorizationID: session.id, maximumPolls: 3)
                    throw Failure(message: "expected telemetry failure")
                } catch let issue as OfficialCloudIssue {
                    let stage = round == nil ? "vehicleRealTimeRequest" : "vehicleRealTimeResult"
                    try expect(issue.stage == stage && issue.category == category && issue.round == round, "sanitized telemetry stage and poll count")
                    if category == "business:29" {
                        try expect(issue.telemetryHint == (round == nil ? .unrecognized : .offline), "fixed hints only")
                        try expect(issue.telemetryLayer == (round == nil ? .envelope : .payload), "error response layer")
                    }
                }
                let paths = await transport.allRequests().map { $0.url!.lastPathComponent }
                try expect(paths == ["vehicleRealTimeRequest"] + Array(repeating: "vehicleRealTimeResult", count: round ?? 0), "bounded telemetry with no replay")
                try expect(box.get() == session, "telemetry failure keeps authorization")
                try expect(!(await client.isRunning), "telemetry error releases operation lock")
            }
            pass("telemetry business errors identify stage, redact untrusted codes and stop without replay")
            let transport = MockTransport([trigger, empty, .encrypted(#"{"time":1700000001,"oilPercent":0,"elecPercent":0}"#)], session: session)
            let result = try await authorizer(transport, SessionBox(session)).fetchVehicleStatus(authorizationID: session.id, maximumPolls: 2)
            try expect(result.oilPercent == 0 && result.elecPercent == 0 && result.evEnduranceKm == nil, "skip timestamp-only, keep valid zeros and missing range")
            let zeroMileageTransport = MockTransport([
                .json("{\"code\":\"0\",\"requestSerial\":\"zero-mileage-serial\"}"),
                .encrypted(#"{"time":1700000002,"totalMileage":0,"hevMileage":0}"#)
            ], session: session)
            let zeroMileage = try await authorizer(zeroMileageTransport, SessionBox(session))
                .fetchVehicleStatus(authorizationID: session.id, maximumPolls: 1)
            try expect(zeroMileage.totalMileageKm == 0 && zeroMileage.hybridMileageKm == 0, "explicit zero mileage remains a reported value")
            pass("explicit zero mileage is preserved as reported")
            try expect(await transport.allRequests().count == 3, "one trigger and two polls")
            pass("timestamp-only telemetry waits for usable partial readings including zero")
        }
        do {
            var placeholderSession = session
            placeholderSession.cloudPassWord = nil
            let placeholder = #"{"time":0,"elecPercent":0,"evEndurance":0,"oilPercent":0,"oilEndurance":0,"totalMileage":0,"hevMileage":24937,"leftFrontTirepressure":0,"rightFrontTirepressure":0,"leftRearTirepressure":0,"rightRearTirepressure":0,"engineStatus":0,"onlineStatus":-1,"requestSerial":"6F5E07C43A0B4B8AA768D2E894437779"}"#
            let real = #"{"time":1797739035,"elecPercent":100,"evEndurance":110,"oilPercent":42,"oilEndurance":474,"totalMileage":55194,"hevMileage":24937,"leftFrontTirepressure":227,"rightFrontTirepressure":232,"leftRearTirepressure":230,"rightRearTirepressure":222,"engineStatus":0,"onlineStatus":1,"totalConsumption":"(6.9度+3.3升)/百公里"}"#
            let transport = MockTransport([
                .json("{\"code\":\"0\",\"requestSerial\":\"placeholder-serial\"}"),
                .encrypted(placeholder),
                .encrypted(real)
            ], session: placeholderSession)
            let telemetry = try await authorizer(transport, SessionBox(placeholderSession))
                .fetchVehicleStatus(authorizationID: placeholderSession.id, maximumPolls: 2)
            try expect(telemetry.snapshotTimeSeconds == 1_797_739_035
                       && telemetry.elecPercent == 100 && telemetry.evEnduranceKm == 110
                       && telemetry.oilPercent == 42 && telemetry.oilEnduranceKm == 474
                       && telemetry.totalMileageKm == 55_194 && telemetry.hybridMileageKm == 24_937
                       && telemetry.tyreLf == 227 && telemetry.tyreRf == 232
                       && telemetry.tyreLb == 230 && telemetry.tyreRb == 222,
                       "zero placeholder must be skipped until real telemetry arrives")
            pass("Android zero placeholder is skipped for the real snapshot")
        }
        do {
            var partial = session
            partial.vehicle.tboxVersion = ""
            let transport = MockTransport([.encrypted(#"{"data":{"time":1700000001000,"oilPercent":101,"elecPercent":0}}"#),
                .encrypted(#"{"time":1700000002,"vin":"OTHER","oilPercent":15}"#)], session: partial)
            let client = authorizer(transport, SessionBox(partial))
            let summary = try await client.storedSessionSummary()!
            let report = try await client.reportedStatus(for: summary, metadata: false)
            try expect(report?.snapshotTimeSeconds == 1700000001 && report?.elecPercent == 0 && report?.oilPercent == nil, "status time and valid values")
            let restored = try JSONDecoder().decode(OfficialCloudTelemetry.self, from: JSONEncoder().encode(report!))
            try expect(restored == report, "cache round trip")
            do {
                _ = try await client.reportedStatus(for: summary, metadata: true)
                throw Failure(message: "wrong vehicle accepted")
            } catch OfficialCloudError.vehicleMismatch {}
            try expect(await transport.allRequests().map { $0.url!.lastPathComponent } == ["getStatusNow", "getVehicleInfo"], "report paths")
            pass("reported status without T-box, nested milliseconds, cache round trip and metadata VIN mismatch")
        }
        do {
            // 安卓 bodyLoginParams=0x295698 只发送 appVersion / softType（外加非空 terminalType）。
            // 曾误用 watchInfoParams，把 watchModel/watchBrand/watchName/watchOs 塞进登录态请求，
            // 服务端按登录态校验参数即返回 business:273，导致 getVehicleInfo 与 getWatchBlueInfo 双双失败。
            var loginSession = session
            loginSession.terminalType = nil
            // metadata=true 走 requireVIN 校验，夹具必须回 VIN；这里只关心请求参数集合。
            let vinEcho = #"{"code":"0","vin":"\#(loginSession.resolvedVIN)","dk":"fixture-dk"}"#
            let transport = MockTransport([.encrypted(#"{"time":1700000001,"oilPercent":42}"#),
                                           .encrypted(vinEcho)], session: loginSession)
            let client = authorizer(transport, SessionBox(loginSession))
            let summary = try await client.storedSessionSummary()!
            _ = try await client.reportedStatus(for: summary, metadata: false)
            _ = try await client.reportedStatus(for: summary, metadata: true)
            let requests = await transport.allRequests()
            try expect(requests.map { $0.url!.lastPathComponent } == ["getStatusNow", "getVehicleInfo"], "login paths")
            let loginParams = try decoded(requests[1], session: loginSession)
            let loginKeys = Set(loginParams.fields.map { $0.key })
            try expect(loginKeys == Set(["appVersion", "softType"]),
                       "login params must be appVersion/softType only, got \(loginKeys.sorted())")
            for forbidden in ["watchModel", "watchBrand", "watchName", "watchOs", "watchImei", "reqTimestamp"] {
                try expect(!loginKeys.contains(forbidden), "login params must not carry \(forbidden)")
            }
            try expect(loginParams["appVersion"]?.scalarString == loginSession.appVersion,
                       "login appVersion preserved")
            pass("login-mode params carry only appVersion/softType (business:273 regression)")
        }
        do {
            let pending: MockTransport.Reply = .json(#"{"code":29}"#)
            let ready: MockTransport.Reply = .encrypted(#"{"time":1700000001,"oilPercent":42}"#)
            do {
                let clock = PollClock()
                let transport = MockTransport([trigger, ready], session: session)
                let result = try await authorizer(transport, SessionBox(session), clock: clock)
                    .fetchVehicleStatus(authorizationID: session.id)
                let waits = await clock.delays()
                try expect(result.oilPercent == 42 && waits.isEmpty, "first ready result has no artificial delay")
                _ = try decoded((await transport.allRequests())[1], session: session)
                pass("immediate first telemetry result and Android outer defaults/checkcode")
            }
            for first in [pending, .encrypted(#"{"code":29,"message":"处理中"}"#), .json(#"{"code":29,"message":"unknown"}"#)] {
                let clock = PollClock()
                let transport = MockTransport([trigger, first, ready], session: session)
                let client = authorizer(transport, SessionBox(session), clock: clock)
                let result = try await client.fetchVehicleStatus(authorizationID: session.id)
                try expect(result.oilPercent == 42, "recover after 29")
                try expect(await clock.delays() == [2500], "first result request is immediate; retry is delayed")
                let requests = await transport.allRequests()
                try expect(requests.map { $0.url!.lastPathComponent } == ["vehicleRealTimeRequest", "vehicleRealTimeResult", "vehicleRealTimeResult"], "one trigger across retries")
                for request in requests.dropFirst() {
                    let params = try decoded(request, session: session)
                    try expect(params["requestSerial"]?.scalarString == "real-serial" && params["vin"]?.scalarString == session.resolvedVIN, "reuse original serial and VIN")
                }
            }
            pass("telemetry recovers after transient 29 using the original serial and VIN")
            do {
                let clock = PollClock()
                let noData: MockTransport.Reply = .json(#"{"code":29,"message":"暂无车况数据"}"#)
                let transport = MockTransport([trigger, noData, ready], session: session)
                let client = authorizer(transport, SessionBox(session), clock: clock)
                let result = try await client.fetchVehicleStatus(authorizationID: session.id, maximumPolls: 3)
                try expect(result.oilPercent == 42, "recover from first poll no-data response")
                try expect(await clock.delays() == [3000], "no-data response uses bounded backoff after an immediate first request")
                try expect(await transport.allRequests().map { $0.url!.lastPathComponent } == ["vehicleRealTimeRequest", "vehicleRealTimeResult", "vehicleRealTimeResult"], "no-data retry reuses result endpoint")
            }
            let cases: [(String, OfficialCloudIssue.TelemetryHint, Int, [Int64])] = [
                ("", .absent, 6, [2500, 5000]), ("", .absent, 2, [2500]),
                ("\u{6682}\u{65e0}\u{8f66}\u{51b5}\u{6570}\u{636e}", .noVehicleData, 6, [3000, 4000, 4000, 4000, 4000]),
                ("车辆离线", .offline, 6, []), ("请求频繁", .throttled, 6, []),
                ("授权过期", .authorization, 6, []), ("参数错误", .parameters, 6, [])
            ]
            for (message, hint, limit, waits) in cases {
                let clock = PollClock()
                let reply: MockTransport.Reply = message.isEmpty ? pending : .json(#"{"code":29,"message":"\#(message)"}"#)
                let transport = MockTransport([trigger] + Array(repeating: reply, count: waits.count + 1), session: session)
                let client = authorizer(transport, SessionBox(session), clock: clock)
                do {
                    _ = try await client.fetchVehicleStatus(authorizationID: session.id, maximumPolls: limit)
                    throw Failure(message: "expected terminal 29")
                } catch let issue as OfficialCloudIssue {
                    try expect(issue.category == "business:29" && issue.round == waits.count + 1 && issue.telemetryHint == hint, "terminal 29 classification and poll count")
                }
                try expect(await clock.delays() == waits, "bounded retry delays")
                try expect(await transport.allRequests().count == waits.count + 2, "immediate first read then bounded retry or poll limit")
            }
            pass("telemetry caps 29 retries and stops on explicit terminal hints")
            let box = SessionBox(session)
            let replacement = try fixture()
            let clock = PollClock { if $0 == 1 { box.set(replacement) } }
            let transport = MockTransport([trigger, pending, ready], session: session)
            let client = authorizer(transport, box, clock: clock)
            do {
                _ = try await client.fetchVehicleStatus(authorizationID: session.id)
                throw Failure(message: "expected stale session during backoff")
            } catch OfficialCloudError.staleAuthorization { }
            try expect(await transport.allRequests().count == 2, "no retry after replacement")
            try expect(box.get() == replacement, "keep replacement session")
            try expect(!(await client.isRunning), "release lock on replacement")
            pass("session replacement during telemetry backoff prevents stale reads")
        }
        do {
            var conflicting = session
            conflicting.objective = "OTHER-OBJECTIVE-VIN"
            let transport = MockTransport([], session: conflicting)
            let client = authorizer(transport, SessionBox(conflicting))
            do {
                _ = try await client.fetchVehicleStatus(authorizationID: conflicting.id)
                throw Failure(message: "expected telemetry VIN/objective mismatch")
            } catch OfficialCloudError.vehicleMismatch {}
            try expect(await transport.allRequests().isEmpty, "conflicting objective is rejected before telemetry requests")
            pass("telemetry rejects conflicting vehicle VIN and objective")
        }
        for interruption in 0..<3 {
            let box = SessionBox(session)
            let gate = GateTransport(gatedEndpoint: "vehicleRealTimeResult")
            let client = authorizer(gate, box)
            let task = Task { try await client.fetchVehicleStatus(authorizationID: session.id, maximumPolls: 2) }
            while !(await gate.isEntered()) { await Task.yield() }
            switch interruption {
            case 0:
                task.cancel()
            case 1:
                await client.cancelCurrentOperation()
            default:
                var replacement = session
                replacement.signToken = "replacement-with-same-authorization-id"
                box.set(replacement)
            }
            await gate.release()
            if interruption == 2 {
                do { _ = try await task.value; throw Failure(message: "expected stale telemetry session") }
                catch OfficialCloudError.staleAuthorization {}
            } else {
                do { _ = try await task.value; throw Failure(message: "expected telemetry cancellation") }
                catch is CancellationError {}
            }
            let paths = await gate.allRequests().map { $0.url!.lastPathComponent }
            try expect(paths == ["vehicleRealTimeRequest", "vehicleRealTimeResult"], "interrupted telemetry never polls again")
            try expect(!(await client.isRunning), "interrupted telemetry releases operation lock")
        }
        pass("telemetry Task/cancelCurrentOperation/session replacement stop late result and release lock")
        do {
            let gate = ControlGateTransport(response: "{}")
            let client = authorizer(gate, SessionBox(session))
            let controlTask = Task { try await submit(client, session, polls: 0) }
            while !(await gate.isEntered()) { await Task.yield() }

            let cancelledWait = Task { try await client.fetchVehicleStatus(authorizationID: session.id, maximumPolls: 1) }
            try await Task.sleep(nanoseconds: 250_000_000)
            try expect(await gate.allRequests().count == 3, "telemetry waits without sending while control owns lock")
            cancelledWait.cancel()
            do { _ = try await cancelledWait.value; throw Failure(message: "expected cancelled queued telemetry") }
            catch is CancellationError {}

            let replacementRefresh = Task { try await client.fetchVehicleStatus(authorizationID: session.id, maximumPolls: 1) }
            try await Task.sleep(nanoseconds: 250_000_000)
            try expect(await gate.allRequests().count == 3, "replacement telemetry remains queued behind control")
            await client.cancelCurrentOperation()
            await gate.release()
            let controlResult = try await controlTask.value
            try expect(controlResult.protocolState == .cancelled, "cancelled control completes before queued refresh")
            let telemetry = try await replacementRefresh.value
            try expect(telemetry.snapshotTimeSeconds == 1_700_000_000, "queued replacement telemetry executes after control unlock")
            let paths = await gate.allRequests().map { $0.url!.lastPathComponent }
            try expect(paths == ["vehicleRealTimeRequest", "remoteAwakeRequest", "remoteControl", "vehicleRealTimeRequest", "vehicleRealTimeResult"], "queued refresh sends only after control operation ends")
            try expect(!(await client.isRunning), "queued telemetry releases lock")
            pass("cancelled queued telemetry exits; replacement refresh waits through control cancellation then executes")
        }
        // Every interruption occurs while the transport is suspended, before its late
        // calibration response (or error) reaches the authorizer's continuation.
        for silent in [false, true] {
            for failCalibration in [false, true] {
                for interruption in 0..<3 {
                    let box = SessionBox(session), events = AuthEventLog()
                    let gate = GateTransport(gatedEndpoint: "getServerCurrentTime", failGate: failCalibration)
                    let client = authorizer(gate, box)
                    let task = Task {
                        if silent { await client.refreshSilently(onEvent: { events.record($0) }) }
                        else { await client.authorize(device: session.device, onEvent: { events.record($0) }) }
                    }
                    while !(await gate.isEntered()) { await Task.yield() }
                    let prefix = silent ? [] : ["roundStarted"]
                    try expect(events.snapshot() == prefix, "no authorization result before calibration returns")
                    try expect(box.saveCount() == 0, "no save before calibration returns")
                    switch interruption {
                    case 0: task.cancel()
                    case 1: await client.cancelCurrentOperation()
                    default: await client.clearStoredSession()
                    }
                    await gate.release()
                    await task.value
                    let paths = await gate.allRequests().map { $0.url!.lastPathComponent }
                    try expect(paths == ["getServerCurrentTime"], "cancelled calibration never starts QR/token/material requests")
                    try expect(events.snapshot() == prefix + ["cancelled"], "late calibration emits only cancellation, no token/material/issue")
                    try expect(box.saveCount() == 0, "late calibration never persists a session")
                    try expect(box.get() == session, "interrupted operation never overwrites injected session")
                    try expect(!(await client.isRunning), "authorization cancellation releases operation lock")
                }
            }
        }
        pass("authorize/silent calibration late success/error: Task/cancelCurrentOperation/clear stop requests, events and saves")

        let authorizationEndpoints = ["getServerCurrentTime", "createQrCode", "getQRCodeStatus", "getToken"]
        for endpoint in authorizationEndpoints.dropFirst() {
            for failResponse in [false, true] {
                for interruption in 0..<3 {
                    let box = SessionBox(session), events = AuthEventLog()
                    let gate = GateTransport(gatedEndpoint: endpoint, failGate: failResponse)
                    let client = authorizer(gate, box)
                    let task = Task { await client.authorize(device: session.device, onEvent: { events.record($0) }) }
                    while !(await gate.isEntered()) { await Task.yield() }
                    var prefix = ["roundStarted"]
                    if endpoint != "createQrCode" { prefix.append("qrReady") }
                    if endpoint == "getToken" { prefix.append("status") }
                    try expect(events.snapshot() == prefix, "authorize reaches requested QR/status/token gate")
                    switch interruption {
                    case 0: task.cancel()
                    case 1: await client.cancelCurrentOperation()
                    default: await client.clearStoredSession()
                    }
                    await gate.release()
                    await task.value
                    let expectedPaths = Array(authorizationEndpoints.prefix(authorizationEndpoints.firstIndex(of: endpoint)! + 1))
                    let paths = await gate.allRequests().map { $0.url!.lastPathComponent }
                    try expect(paths == expectedPaths, "late QR/status/token never starts another authorization request")
                    try expect(events.snapshot() == prefix + ["cancelled"], "late QR/status/token emits no progress/token/material/issue")
                    try expect(box.saveCount() == 0 && box.get() == session, "late valid token is never persisted after cancellation")
                    try expect(!(await client.isRunning), "QR/status/token cancellation releases lock")
                }
            }
        }
        pass("authorize QR/status/valid-token late success/error: Task/cancel/clear suppress events and saves")

        for removeSession in [false, true] {
            let box = SessionBox(session), events = AuthEventLog()
            let gate = GateTransport(gatedEndpoint: "getVehicleInfo")
            let client = OfficialCloudAuthorizer(transport: gate, clock: FastClock(), codec: PlainOuter(),
                sessionLoader: { box.get() }, sessionSaver: { saved in
                    box.save(saved)
                    // Deterministic replacement immediately after the token write.
                    // refreshMaterials must retain saved as its expected baseline.
                    box.set(removeSession ? nil : session)
                })
            let task = Task { await client.authorize(device: session.device, onEvent: { events.record($0) }) }
            while !(await gate.isEntered()) { await Task.yield() }
            try expect(box.saveCount() == 1, "valid token fixture reaches injected saver exactly once")
            try expect(events.snapshot() == ["roundStarted", "qrReady", "status", "tokenReady"], "valid token fixture authorizes before material refresh")
            await gate.release()
            await task.value
            let paths = await gate.allRequests().map { $0.url!.lastPathComponent }
            try expect(paths == authorizationEndpoints + ["getVehicleInfo"], "post-save session change stops BLE request")
            try expect(box.saveCount() == 1, "material refresh never overwrites post-save external change")
            try expect(box.get() == (removeSession ? nil : session), "fixed persisted baseline preserves cleared/replaced session")
            try expect(events.snapshot() == ["roundStarted", "qrReady", "status", "tokenReady", "cancelled"], "post-save change suppresses material outcome")
            try expect(!(await client.isRunning), "post-save session change releases authorization lock")
        }
        pass("authorize token-save replacement/removal retains exact persisted baseline through material refresh")

        // Change the persisted value, not just its ID: a replacement sharing the
        // same authorization ID must invalidate an in-flight silent refresh too.
        for endpoint in ["getServerCurrentTime", "getVehicleInfo", "getWatchBlueInfo"] {
            for removeSession in [false, true] {
                for failResponse in [false, true] {
                    let box = SessionBox(session), events = AuthEventLog()
                    let gate = GateTransport(gatedEndpoint: endpoint, failGate: failResponse)
                    let client = authorizer(gate, box)
                    let task = Task { await client.refreshSilently(onEvent: { events.record($0) }) }
                    while !(await gate.isEntered()) { await Task.yield() }
                    let prefix = endpoint == "getServerCurrentTime" ? [] : ["tokenReady"]
                    let expectedSaves = endpoint == "getWatchBlueInfo" ? 1 : 0
                    try expect(events.snapshot() == prefix, "silent refresh has only pre-interruption events")
                    try expect(box.saveCount() == expectedSaves, "silent refresh pre-interruption save boundary")
                    var replacement = box.get()!
                    replacement.signToken = "replacement-sign-with-same-authorization-id"
                    let nextSession: OfficialAuthorizationSession? = removeSession ? nil : replacement
                    box.set(nextSession)
                    await gate.release()
                    await task.value
                    let allEndpoints = ["getServerCurrentTime", "getVehicleInfo", "getWatchBlueInfo"]
                    let expectedPaths = Array(allEndpoints.prefix(allEndpoints.firstIndex(of: endpoint)! + 1))
                    let paths = await gate.allRequests().map { $0.url!.lastPathComponent }
                    try expect(paths == expectedPaths, "changed session stops all subsequent refresh requests")
                    // Vehicle errors are reported before the persisted-session guard;
                    // diagnostics may survive, but no token/material result may do so.
                    let diagnostic = endpoint == "getVehicleInfo" && failResponse ? ["issue"] : []
                    try expect(events.snapshot() == prefix + diagnostic + ["cancelled"], "changed session suppresses late token/material events")
                    try expect(box.saveCount() == expectedSaves, "changed session suppresses all subsequent saves")
                    try expect(box.get() == nextSession, "late refresh preserves replacement or cleared session")
                    try expect(!(await client.isRunning), "changed session releases refresh lock")
                }
            }
        }
        pass("silent session replacement/removal at calibration/vehicle/BLE awaits, late success/error preserves storage")
        // Both actors use the actual synchronous production store implementation.
        // Their transports hold the same original snapshot before either can save.
        for silent in [false, true] {
            let box = SessionBox(silent ? session : nil)
            let observer = StoreObserver()
            let store = OfficialCloudSessionStore(load: { box.get() }, save: { box.save($0) },
                clear: { box.set(nil) }, didChange: { observer.changed() })
            observer.attach(store)
            let endpoint = silent ? "getVehicleInfo" : "getToken"
            let firstGate = GateTransport(gatedEndpoint: endpoint)
            let secondGate = GateTransport(gatedEndpoint: endpoint)
            let firstEvents = AuthEventLog(), secondEvents = AuthEventLog()
            let first = OfficialCloudAuthorizer(transport: firstGate, clock: FastClock(), codec: PlainOuter(), sessionStore: store)
            let second = OfficialCloudAuthorizer(transport: secondGate, clock: FastClock(), codec: PlainOuter(), sessionStore: store)
            let firstTask = Task {
                if silent { await first.refreshSilently(onEvent: { firstEvents.record($0) }) }
                else { await first.authorize(device: session.device, onEvent: { firstEvents.record($0) }) }
            }
            let secondTask = Task {
                if silent { await second.refreshSilently(onEvent: { secondEvents.record($0) }) }
                else { await second.authorize(device: session.device, onEvent: { secondEvents.record($0) }) }
            }
            while true {
                let firstEntered = await firstGate.isEntered()
                let secondEntered = await secondGate.isEntered()
                if firstEntered && secondEntered { break }
                await Task.yield()
            }
            await firstGate.release()
            await firstTask.value
            let winner = box.get(), saved = box.saveCount(), notifications = observer.count()
            try expect(winner != nil && saved == (silent ? 1 : 2), "first actor saves its token/material snapshot")
            await secondGate.release()
            await secondTask.value
            try expect(box.get() == winner && box.saveCount() == saved, "losing actor CAS never writes over winner")
            try expect(observer.count() == notifications, "losing actor CAS never posts change")
            let prefix = silent ? ["tokenReady"] : ["roundStarted", "qrReady", "status"]
            try expect(secondEvents.snapshot() == prefix + ["cancelled"], "CAS loser emits no new token/material outcome")
            try expect(!(await secondGate.allRequests()).contains { $0.url!.lastPathComponent == "getWatchBlueInfo" }, "CAS loser never requests BLE material")
            try expect(firstEvents.snapshot().last == "materialReady", "winning actor completes material refresh")
        }
        pass("shared real store serializes two authorizers: token/material CAS loser writes and notifies nothing")

        do {
            let box = SessionBox(nil), events = AuthEventLog(), observer = StoreObserver()
            let store = OfficialCloudSessionStore(load: { box.get() }, save: { box.save($0) },
                clear: { box.set(nil) }, didChange: { observer.changed() })
            observer.attach(store)
            let before = try store.snapshot()
            let gate = GateTransport(gatedEndpoint: "getToken")
            let pending = OfficialCloudAuthorizer(transport: gate, clock: FastClock(), codec: PlainOuter(), sessionStore: store)
            let clearer = OfficialCloudAuthorizer(transport: MockTransport([], session: session), sessionStore: store)
            let task = Task { await pending.authorize(device: session.device, onEvent: { events.record($0) }) }
            while !(await gate.isEntered()) { await Task.yield() }
            await clearer.clearStoredSession() // nil -> clear -> nil must change revision
            let after = try store.snapshot()
            try expect(before.session == nil && after.session == nil && before != after, "empty clear advances snapshot revision")
            try expect(!(try store.isCurrent(before)), "empty clear invalidates pending snapshot")
            await gate.release()
            await task.value
            try expect(box.get() == nil && box.saveCount() == 0, "late token cannot resurrect nil after another actor clears")
            try expect(events.snapshot() == ["roundStarted", "qrReady", "status", "cancelled"], "ABA suppresses token and material outcomes")
            try expect(await gate.allRequests().map { $0.url!.lastPathComponent } == authorizationEndpoints, "ABA never requests material")
            try expect(try store.compareAndSave(session, expected: before) == nil, "stale nil snapshot CAS rejected")
            try expect(box.saveCount() == 0 && observer.count() == 1, "failed CAS never invokes saver or observer")
        }
        pass("nil-clear-nil ABA across authorizers invalidates revision; rejected CAS has zero side effects")

        do {
            let box = SessionBox(session), observer = StoreObserver()
            let store = OfficialCloudSessionStore(load: { box.get() }, save: { box.save($0) },
                clear: { box.set(nil) }, didChange: { observer.changed() })
            observer.attach(store)
            let baseline = try store.snapshot()
            var replacement = session; replacement.signToken = "same-id-replacement"
            box.set(replacement) // changes outside the store still fail full-value comparison
            try expect(try store.compareAndSave(session, expected: baseline) == nil, "CAS reload compares complete value")
            try expect(box.get() == replacement && box.saveCount() == 0 && observer.count() == 0, "mismatched CAS invokes neither saver nor notification")
            let foreign = OfficialCloudSessionStore(load: { box.get() }, save: { box.save($0) }, clear: { box.set(nil) })
            try expect(try foreign.compareAndSave(session, expected: store.snapshot()) == nil, "snapshot belongs to one store")
        }
        pass("full-value and store-identity CAS rejection writes nothing")
        do {
            let box = SessionBox(nil)
            let store = OfficialCloudSessionStore(load: { box.get() }, save: { box.save($0) }, clear: { box.set(nil) })
            let baseline = try store.snapshot()
            // Concurrent writers start with the exact same revision and nil value.
            // A split compare/write implementation admits multiple backend writes.
            DispatchQueue.concurrentPerform(iterations: 32) { _ in
                _ = try? store.compareAndSave(session, expected: baseline)
            }
            try expect(box.saveCount() == 1 && box.get() == session, "concurrent CAS commits exactly one backend write")
        }
        pass("32 concurrent real-store CAS attempts commit exactly once")
        for silent in [false, true] {
            let box = SessionBox(silent ? session : nil), events = AuthEventLog()
            let store = OfficialCloudSessionStore(load: { box.get() },
                save: { _ in throw OfficialCloudError.persistence(-99) }, clear: { box.set(nil) })
            let gate = GateTransport(gatedEndpoint: "never-gate")
            let client = OfficialCloudAuthorizer(transport: gate, clock: FastClock(), codec: PlainOuter(), sessionStore: store)
            if silent { await client.refreshSilently(onEvent: { events.record($0) }) }
            else { await client.authorize(device: session.device, onEvent: { events.record($0) }) }
            let expected = silent ? ["tokenReady", "issue"] : ["roundStarted", "qrReady", "status", "issue"]
            try expect(events.snapshot() == expected, "persistence failure stops token/material progress")
            try expect(!(await gate.allRequests()).contains { $0.url!.lastPathComponent == "getWatchBlueInfo" }, "failed save never starts BLE retrieval")
            try expect(box.saveCount() == 0 && box.get() == (silent ? session : nil), "failed backend save preserves original state")
        }
        pass("backend save failure stops authorization/material progression")
        do {
            let transport = MockTransport([
                .json("{\"code\":9001,\"message\":\"已在其他手表设备登录，如需登录当前手表，请重新扫码登录\"}")
            ], session: session)
            let box = SessionBox(session)
            let store = OfficialCloudSessionStore(load: { box.get() }, save: { box.save($0) }, clear: { box.set(nil) })
            let client = OfficialCloudAuthorizer(transport: transport, clock: FastClock(), codec: PlainOuter(), sessionStore: store)
            do {
                _ = try await client.fetchVehicleStatus(authorizationID: session.id, maximumPolls: 1)
                throw Failure(message: "expected business:9001 failure")
            } catch let issue as OfficialCloudIssue {
                try expect(issue.category == "business:9001", "cloud code 9001")
                try expect(issue.telemetryHint == .authorization, "9001 classified as authorization")
                try expect(issue.isCloudSessionSuperseded, "9001 marks session superseded")
                await client.invalidateSessionAfterCloudConflict(issue, authorizationID: session.id)
            }
            try expect(box.get() == nil, "9001 clears stored session but keeps no stale identity")
            pass("9001 conflict clears the superseded cloud session")
        }
        do {
            let transport = MockTransport([
                .json("{\"code\":9001,\"message\":\"已在其他手表设备登录，请重新扫码登录\"}")
            ], session: session)
            let box = SessionBox(session)
            let store = OfficialCloudSessionStore(load: { box.get() }, save: { box.save($0) }, clear: { box.set(nil) })
            let client = OfficialCloudAuthorizer(transport: transport, clock: FastClock(), codec: PlainOuter(), sessionStore: store)
            do {
                _ = try await client.refreshVehicleIdentity(authorizationID: session.id)
                throw Failure(message: "expected refreshVehicleIdentity 9001")
            } catch let cloudError as OfficialCloudError {
                guard case .business(let code, _) = cloudError, code == "9001" else {
                    throw Failure(message: "expected business:9001")
                }
            } catch let issue as OfficialCloudIssue {
                try expect(issue.isCloudSessionSuperseded, "refresh identity propagates 9001")
            }
            try expect(box.get() == nil, "refresh identity 9001 clears session and never writes old metadata")
            pass("refreshVehicleIdentity honors 9001 without writing stale metadata")
        }

        do {
            // Official Android flow: createQrCode uses bodyWatchInfo; query/getToken use bodyParams
            // with only uuid. The watch identity literals are WATCH/byd/WATCH, not local iPhone values.
            let tokenKey = Data(repeating: 2, count: 32).base64EncodedString()
            let transport = AuthFlowTransport(session: session, encryToken: tokenKey)
            let box = SessionBox(nil), events = AuthEventLog()
            let client = OfficialCloudAuthorizer(transport: transport, clock: FastClock(), codec: PlainOuter(), sessionStore: OfficialCloudSessionStore(load: { box.get() }, save: { box.save($0) }, clear: { box.set(nil) }))
            await client.authorize(device: session.device, onEvent: { events.record($0) })
            let requests = await transport.allRequests()
            try expect(events.snapshot().contains("materialReady"), "authorization reached material ready")
            let create = try requests.first { $0.url!.lastPathComponent == "createQrCode" } ?? { throw Failure(message: "missing createQrCode") }()
            let createBody = try officialBody(create)
            try expect(createBody["watchModel"]?.scalarString == "WATCH", "QR watchModel uses Android literal")
            try expect(createBody["watchBrand"]?.scalarString == "byd", "QR watchBrand uses Android literal")
            try expect(createBody["watchName"]?.scalarString == "WATCH", "QR watchName uses Android literal")
            try expect(createBody["watchAppVersion"]?.scalarString == "470", "QR app version literal")
            try expect(createBody["watchOs"]?.scalarString == "ANDROID", "QR watchOs literal")
            try expect(!(createBody["watchImei"]?.scalarString ?? "").isEmpty, "QR watchImei is the randomized watch identity")
            let status = try requests.first { $0.url!.lastPathComponent == "getQRCodeStatus" } ?? { throw Failure(message: "missing status") }()
            let statusBody = try officialBody(status)
            try expect(statusBody["watchImei"]?.scalarString == createBody["watchImei"]?.scalarString, "status uses the same watchImei as QR creation")
            let statusParams = try OfficialCloudWireAdapter.parseObject(Data(try OfficialCloudCrypto.decrypt(statusBody["encryData"]!.scalarString!, base64Key: createBody["watchImei"]!.scalarString!).utf8))
            try expect(statusParams.fields.map { $0.key } == ["uuid"], "getQRCodeStatus params contain only uuid")
            let token = try requests.first { $0.url!.lastPathComponent == "getToken" } ?? { throw Failure(message: "missing getToken") }()
            let tokenBody = try officialBody(token)
            try expect(tokenBody["watchImei"]?.scalarString == createBody["watchImei"]?.scalarString, "token uses the same watchImei as QR creation")
            let tokenParams = try OfficialCloudWireAdapter.parseObject(Data(try OfficialCloudCrypto.decrypt(tokenBody["encryData"]!.scalarString!, base64Key: createBody["watchImei"]!.scalarString!).utf8))
            try expect(tokenParams.fields.map { $0.key } == ["uuid"], "getToken params contain only uuid")
            try expect(tokenBody["appChannel"]?.scalarString == "fixture-channel", "getToken keeps appChannel on outer envelope")
            try expect(tokenBody["watchModel"] == nil, "getToken does not inject watch identity")
            pass("QR/token bodyParams only uuid; watchInfo uses Android watch literals")
        }
        print("OfficialCloudControlContractTest: \(passed) groups passed")
    }
    private static func officialBody(_ request: URLRequest) throws -> OfficialCloudObject {
        let outer = try OfficialCloudWireAdapter.parseObject(request.httpBody!)
        let checked = String(decoding: try PlainOuter().open(outer["request"]!.scalarString!), as: UTF8.self)
        return try OfficialCloudWireAdapter.parseObject(Data(checked.utf8))
    }
    private static func isCancellation(_ reply: MockTransport.Reply) -> Bool { if case .cancel = reply { return true }; return false }
}
