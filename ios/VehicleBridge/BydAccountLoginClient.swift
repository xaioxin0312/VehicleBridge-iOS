import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Account-password (CN) cloud login client recovered from BydCloud.login/postSecure and
/// BydLoginKeyFetch.call. No automatic login, no credential persistence, no retries.
final class BydAccountLoginClient: @unchecked Sendable {
    private let transport: OfficialCloudHTTPTransport
    private let clock: OfficialCloudClock

    init(transport: OfficialCloudHTTPTransport, clock: OfficialCloudClock = OfficialSystemClock()) {
        self.transport = transport
        self.clock = clock
    }

    /// One login POST to <baseURL>/app/auth/login with the exact Android envelope headers.
    func login(config: BydLoginConfig) async throws -> BydLoginResponse {
        let now = clock.nowMilliseconds()
        let random = OfficialCloudCrypto.hex(try OfficialCloudCrypto.randomBytes(count: 16), uppercase: true)
        let (_, outer) = try BydAccountLogin.buildRequest(
            config: config, timestampMilliseconds: now, randomHex: random, serviceTimeMilliseconds: nil)
        let body = try BydAccountLogin.buildSecureBody(config: config, outerRequest: outer)
        guard let url = URL(string: config.baseURL + "/app/auth/login") else { throw BydLoginError.invalidResponse }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("identity", forHTTPHeaderField: "accept-encoding")
        request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "content-type")
        request.setValue("okhttp/4.12.0", forHTTPHeaderField: "user-agent")
        request.setValue(config.appInnerVersion, forHTTPHeaderField: "version")
        request.setValue("ANDROID", forHTTPHeaderField: "platform")
        request.setValue(config.brandFlag, forHTTPHeaderField: "BrandFlag")
        request.httpBody = Data(body.utf8)
        let response = try await transport.send(request)
        guard (200...299).contains(response.statusCode) else { throw BydLoginError.invalidResponse }
        guard let text = String(data: response.body, encoding: .utf8) else { throw BydLoginError.invalidEncoding }
        let map = try BydAccountLogin.parseSecureResponse(text, password: config.password)
        return try BydAccountLogin.parseLogin(map: map, password: config.password)
    }

    /// Signed token request used after login for vehicle list and other /app or /vehicle APIs.
    /// Mirrors BydCloud.buildCnTokenOuterEnvelope + postSecure. Caller supplies the inner fields.
    func postTokenJSON(endpoint: String, session: BydLoginResponse, config: BydLoginConfig,
                       inner: [(String, BydJsonValue)], identifierType: Int? = nil) async throws -> [String: Any] {
        let now = clock.nowMilliseconds()
        let built = try BydAccountLogin.buildTokenOuterEnvelope(session: session, config: config, inner: inner,
            timestampMilliseconds: now, identifierType: identifierType)
        let encoded = try BydWbsk.encryptEnvelope(built.outer,
            innerKeyHex: BydWbskConstants.keyInnerEncrypt, innerIvHex: BydWbskConstants.ivInnerEncrypt,
            outerKeyHex: BydWbskConstants.keyOuterEncrypt, outerIvHex: BydWbskConstants.ivOuterEncrypt)
        guard let url = URL(string: config.baseURL + endpoint) else { throw BydLoginError.invalidResponse }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("identity", forHTTPHeaderField: "accept-encoding")
        request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "content-type")
        request.setValue("okhttp/4.12.0", forHTTPHeaderField: "user-agent")
        request.setValue(config.appInnerVersion, forHTTPHeaderField: "version")
        request.setValue("ANDROID", forHTTPHeaderField: "platform")
        request.setValue(config.brandFlag, forHTTPHeaderField: "BrandFlag")
        request.httpBody = Data("{\"request\":\"\(encoded)\"}".utf8)
        let response = try await transport.send(request)
        guard (200...299).contains(response.statusCode) else { throw BydLoginError.invalidResponse }
        guard let text = String(data: response.body, encoding: .utf8) else { throw BydLoginError.invalidEncoding }
        return try BydAccountLogin.parseSecureTokenResponse(text, contentKey: built.contentKey)
    }
}
