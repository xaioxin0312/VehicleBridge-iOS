import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private struct TestOuter: OfficialCloudOuterCodec {
    func seal(_ data: Data, mode: OfficialCloudOuterMode) throws -> String {
        "TEST:" + data.base64EncodedString()
    }
    func open(_ encoded: String) throws -> Data {
        guard encoded.hasPrefix("TEST:"),
              let data = Data(base64Encoded: String(encoded.dropFirst(5))) else {
            throw OfficialCloudError.invalidJSON
        }
        return data
    }
}

private struct NoDelayClock: OfficialCloudClock {
    func nowMilliseconds() -> Int64 { 1_700_000_000_000 }
    func monotonicMilliseconds() -> Int64 { 1_000 }
    func sleep(milliseconds: Int64) async throws { try Task.checkCancellation() }
}

private actor TelemetryTransport: OfficialCloudHTTPTransport {
    private let key: String
    private let payload: String
    init(key: String, payload: String) { self.key = key; self.payload = payload }
    func send(_ request: URLRequest) async throws -> OfficialCloudHTTPResponse {
        switch request.url?.lastPathComponent {
        case "vehicleRealTimeRequest":
            return OfficialCloudHTTPResponse(statusCode: 200,
                body: Data("{\"code\":\"0\",\"requestSerial\":\"fixture-serial\"}".utf8))
        case "vehicleRealTimeResult":
            let encrypted = try OfficialCloudCrypto.encrypt(payload, base64Key: key)
            let json = "{\"code\":\"0\",\"respondData\":\"\(encrypted)\"}"
            return OfficialCloudHTTPResponse(statusCode: 200, body: Data(json.utf8))
        default:
            throw OfficialCloudError.invalidField("unexpected endpoint")
        }
    }
}

@main
private struct OfficialCloudTelemetryBoundaryTest {
    static func main() async throws {
        let key = Data(repeating: 2, count: 32).base64EncodedString()
        let device = OfficialCloudDevice(model: "fixture", brand: "fixture", name: "fixture",
                                         systemName: "iOS", systemVersion: "18")
        var session = try OfficialAuthorizationSession(
            watchImei: Data(repeating: 1, count: 32).base64EncodedString(), device: device)
        session.signToken = "fixture-sign"
        session.encryToken = key
        session.objective = "TESTVIN1234567890"
        session.vehicle = OfficialCloudVehicle(vin: session.objective!, autoType: "fixture",
                                                energyType: "energy", tboxVersion: "tbox")
        session.cloudPassWord = nil
        let fixtureSession = session

        let cases: [(String, String, Double?)] = [
            ("below", "{\"time\":1700000003,\"totalMileage\":1000,\"hevMileage\":900}", 900),
            ("equal", "{\"time\":1700000003,\"totalMileage\":1000,\"hevMileage\":1000}", 1000),
            ("above", "{\"time\":1700000003,\"totalMileage\":1000,\"hevMileage\":1001}", 0),
            ("missing-total", "{\"time\":1700000003,\"hevMileage\":1001}", 1001)
        ]
        for (name, payload, expected) in cases {
            let transport = TelemetryTransport(key: key, payload: payload)
            let client = OfficialCloudAuthorizer(
                transport: transport, clock: NoDelayClock(), codec: TestOuter(),
                sessionLoader: { fixtureSession }, sessionSaver: { _ in })
            let report = try await client.fetchVehicleStatus(authorizationID: fixtureSession.id, maximumPolls: 1)
            guard report.hybridMileageKm == expected else {
                throw OfficialCloudError.invalidField("HEV boundary \(name): got \(String(describing: report.hybridMileageKm))")
            }
            print("PASS HEV mileage boundary: \(name)")
        }
        print("OfficialCloudTelemetryBoundaryTest: 4 cases passed")
    }
}
