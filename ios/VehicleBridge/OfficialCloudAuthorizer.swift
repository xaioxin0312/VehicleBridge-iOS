import Foundation

// MARK: - 官方云扫码授权客户端
// 端点与请求结构严格照 phone-cloud-disassembly.txt 还原：
//   POST https://dilinkwatchapp-cn.byd.auto/ + path
//   body  = {"request": <WatchChan.b(body, "F", deviceMap, ?)>}
//   响应   = {code:"0", message:"", respondData: ...}
//
// 端点（WatchApiClient）：
//   watch/watchApp/login/watchLogin/createQrCode
//   watch/watchApp/login/watchLogin/getQRCodeStatus
//   watch/watchApp/login/watchLogin/getToken
//   watch/watchApp/login/watchLogin/getVehicleInfo
//   watch/discern/bluetooth/getWatchBlueInfo
//   watch/watchApp/login/watchLogin/getServerCurrentTime

public actor OfficialCloudAuthorizer {
    public static let baseURL = "https://dilinkwatchapp-cn.byd.auto/"

    // 真实路径（不再使用错误的 watchApp/xxx 简写）
    private enum Path {
        static let createQrCode   = "watch/watchApp/login/watchLogin/createQrCode"
        static let qrStatus       = "watch/watchApp/login/watchLogin/getQRCodeStatus"
        static let token          = "watch/watchApp/login/watchLogin/getToken"
        static let vehicleInfo    = "watch/watchApp/login/watchLogin/getVehicleInfo"
        static let watchBlueInfo  = "watch/discern/bluetooth/getWatchBlueInfo"
        static let serverTime     = "watch/watchApp/login/watchLogin/getServerCurrentTime"
    }

    private let transport: OfficialCloudHTTPTransport
    private let clock: OfficialCloudClock
    private let codec: OfficialCloudOuterCodec
    private var running = false
    /// 服务器时间校正偏移（毫秒）。原版 timeBase：serverTime - localNow，仅当 |偏移| > timeSpan 时生效。
    private var timeBase: Int64 = 0
    private var calibrated = false

    /// 与原版一致：reqTimestamp = 本地时间 + timeBase
    private func nowTimestamp() -> String { String(clock.nowMilliseconds() + timeBase) }

    public init(transport: OfficialCloudHTTPTransport,
                clock: OfficialCloudClock = OfficialSystemClock()) {
        self.transport = transport
        self.clock = clock
        self.codec = WatchCloudOuterAdapter()
    }

    public var isRunning: Bool { running }

    /// 执行一次完整扫码授权：每轮约 110 秒，轮询 2500ms，最多 6 轮。
    public func authorize(device: OfficialCloudDevice,
                          onEvent: @escaping @Sendable (OfficialQRAuthEvent) -> Void) async {
        guard !running else {
            onEvent(.issue(OfficialCloudIssue(stage: "authorize", category: "authorizationBusy")))
            return
        }
        running = true
        defer { running = false }

        var session: OfficialAuthorizationSession
        do {
            session = try OfficialAuthorizationSession.new(device: device)
        } catch {
            onEvent(.issue(.sanitized(error, stage: "session")))
            return
        }

        for round in 1...6 {
            if Task.isCancelled { onEvent(.cancelled); return }
            onEvent(.roundStarted(round))

            // 每轮开始前校时：原版 getServerCurrentTime 会设置 timeBase，
            // 时间偏差过大会被服务端判为「网络繁忙」。
            if !calibrated {
                do { try await calibrateServerTime(session: session) } catch {
                    onEvent(.issue(.sanitized(error, stage: "getServerCurrentTime", round: round)))
                }
            }

            let qr: OfficialQRCode
            do {
                qr = try await createQrCode(session: session, round: round)
            } catch {
                onEvent(.issue(.sanitized(error, stage: "createQrCode", round: round)))
                continue
            }
            onEvent(.qrReady(qr))

            var authorized = false
            var polls = 0
            while polls < 44 {
                if Task.isCancelled { onEvent(.cancelled); return }
                polls += 1
                do { try await clock.sleep(milliseconds: 2500) } catch { onEvent(.cancelled); return }
                do {
                    let status = try await queryQRStatus(session: session, uuid: qr.uuid)
                    onEvent(.status(round: round, rawCodeStatus: status.codeStatus))
                    if status.appChannelReady {
                        session.appChannel = status.appChannel
                        authorized = true
                        break
                    }
                } catch {
                    onEvent(.issue(.sanitized(error, stage: "getQRCodeStatus", round: round)))
                }
            }
            guard authorized else { continue }

            do {
                try await exchangeToken(session: &session, uuid: qr.uuid)
                onEvent(.tokenReady(session))
            } catch {
                onEvent(.issue(.sanitized(error, stage: "getToken", round: round)))
                continue
            }

            do {
                try await fetchVehicleInfo(session: &session)
            } catch {
                onEvent(.issue(.sanitized(error, stage: "getVehicleInfo", round: round)))
            }
            do {
                let material = try await fetchBleCredentials(session: session)
                onEvent(.materialReady(material))
            } catch {
                onEvent(.materialUnavailable(OfficialCloudMaterialReport(
                    session: session,
                    credentials: nil,
                    issues: [OfficialCloudIssue.sanitized(error, stage: "getWatchBlueInfo", round: round)])))
            }
            return
        }
        onEvent(.issue(OfficialCloudIssue(stage: "authorize", category: "authorizationExpired")))
    }

    // MARK: - 校时

    /// 原版逻辑：取 serverTime 与 timeSpan；
    /// 若 serverTime 有效且 |serverTime - localNow| > timeSpan，则 timeBase = serverTime - localNow，否则 timeBase = 0。
    private func calibrateServerTime(session: OfficialAuthorizationSession) async throws {
        let obj = try await request(path: Path.serverTime, session: session, extra: [])
        let serverTime = Int64(obj["serverTime"]?.scalarString ?? "0") ?? 0
        let timeSpan = Int64(obj["timeSpan"]?.scalarString ?? "0") ?? 0
        let localNow = clock.nowMilliseconds()
        if serverTime != 0 {
            let offset = serverTime - localNow
            timeBase = abs(offset) <= timeSpan ? 0 : offset
        } else {
            timeBase = 0
        }
        calibrated = true
    }

    // MARK: - 请求层（严格照 WatchApiClient.post / business）

    /// WatchChan.b：对 body 做 F 模式封装，返回封装后的字符串。
    private func sealBody(_ body: String, session: OfficialAuthorizationSession) throws -> String {
        let wrapped = try OfficialCloudWireAdapter.wrapDevice(
            body: body,
            deviceFields: OfficialCloudWireAdapter.deviceFields(session: session),
            serviceTime: String(clock.nowMilliseconds()))
        return try codec.seal(wrapped, mode: .f)
    }

    /// bodyWatchInfo：组装 params 并交给 bodyParams 生成 {encryData, reqTimestamp, watchImei, sign, ...}
    private func bodyWatchInfo(session: OfficialAuthorizationSession,
                               extra: [(String, OfficialCloudValue)] = []) throws -> String {
        var params = OfficialCloudObject(strings: [
            ("watchImei", session.watchImei),
            ("watchModel", session.device.model),
            ("watchBrand", session.device.brand),
            ("watchName", session.device.name),
            ("reqTimestamp", nowTimestamp()),
            ("watchAppVersion", "470"),
            ("watchOs", "ANDROID"),
        ])
        for (k, v) in extra { params[k] = v }
        // createQrCode 阶段尚无 encryToken/signToken：加密与签名都用 watchImei 作为 key（原实现如此）。
        return try OfficialCloudWireAdapter.bodyParams(
            params,
            session: session,
            encryptionKey: session.encryToken ?? session.watchImei,
            signKey: session.signToken ?? session.watchImei,
            timestamp: nowTimestamp(),
            includeSession: session.isTokenReady,
            includeChannel: session.isTokenReady)
    }

    private func request(path: String, session: OfficialAuthorizationSession,
                         extra: [(String, OfficialCloudValue)] = []) async throws -> OfficialCloudObject {
        // bodyWatchInfo 生成完整请求体（含 encryData/sign），再由 WatchChan.b 做外层 F 封装
        let body = try bodyWatchInfo(session: session, extra: extra)
        var req = makeRequest(path: path, session: session, body: body)

        let response = try await transport.send(req)
        guard (200...299).contains(response.statusCode) else {
            throw OfficialCloudError.httpStatus(response.statusCode)
        }
        guard response.body.count <= 2_097_152 else { throw OfficialCloudError.oversizedResponse }
        return try unwrap(response.body)
    }

    /// WatchChan.b(body, "F", deviceMap, _) + {"request": ...} + 真实请求头
    private func makeRequest(path: String, session: OfficialAuthorizationSession,
                             body: String) -> URLRequest {
        var req = URLRequest(url: URL(string: Self.baseURL + path)!)
        req.httpMethod = "POST"
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.setValue("android-" + UUID().uuidString, forHTTPHeaderField: "X-Request-id")
        req.setValue("okhttp/4.9.1", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 30

        // 外层封装；封装失败时退回原 body，并由 unwrap 的 code 判定暴露真实错误
        if let sealed = try? sealBody(body, session: session) {
            let envelope = OfficialCloudObject(strings: [("request", sealed)])
            req.httpBody = Data(OfficialCloudWireAdapter.compactJSON(.object(envelope)).utf8)
        } else {
            req.httpBody = Data(body.utf8)
        }
        return req
    }

    /// business/unwrap：解析 {code, message, respondData}，code 必须为 "0"。
    private func unwrap(_ data: Data) throws -> OfficialCloudObject {
        // 诊断：把响应原文暴露到错误里，便于定位服务器真实返回
        if data.isEmpty { throw OfficialCloudError.invalidJSON }
        let obj: OfficialCloudObject
        do {
            obj = try OfficialCloudWireAdapter.parseObject(data)
        } catch {
            let preview = String(decoding: data.prefix(200), as: UTF8.self)
            throw OfficialCloudError.business(code: "unparsable", message: preview)
        }
        if let code = obj["code"]?.scalarString, !code.isEmpty, code != "0" {
            let message = obj["message"]?.scalarString ?? ""
            throw OfficialCloudError.business(code: code, message: message)
        }
        // respondData 可能是对象或字符串（需再解一层）
        guard let respond = obj["respondData"] else { return obj }
        switch respond {
        case .object(let nested):
            return nested
        case .string(let text):
            guard let nestedData = text.data(using: .utf8) else { return obj }
            if let nested = try? OfficialCloudWireAdapter.parseObject(nestedData) { return nested }
            return obj
        default:
            return obj
        }
    }

    // MARK: - 具体接口

    private func createQrCode(session: OfficialAuthorizationSession, round: Int) async throws -> OfficialQRCode {
        let obj = try await request(path: Path.createQrCode, session: session,
                                    extra: [])
        let uuid = obj["uuid"]?.scalarString
            ?? obj["qrCode"]?.scalarString
            ?? obj["code"]?.scalarString
        guard let uuid, !uuid.isEmpty else { throw OfficialCloudError.missingUUID }
        return try OfficialQRCode(uuid: uuid, round: round,
                                  expiresAtMilliseconds: clock.nowMilliseconds() + 110_000)
    }

    private func queryQRStatus(session: OfficialAuthorizationSession, uuid: String) async throws -> QRStatus {
        let obj = try await request(path: Path.qrStatus, session: session,
                                    extra: [("uuid", .string(uuid))])
        return QRStatus(codeStatus: obj["codeStatus"]?.scalarString
                                      ?? obj["status"]?.scalarString,
                        appChannel: obj["appChannel"]?.scalarString)
    }

    private func exchangeToken(session: inout OfficialAuthorizationSession, uuid: String) async throws {
        var extra: [(String, OfficialCloudValue)] = [("uuid", .string(uuid))]
        if let channel = session.appChannel { extra.append(("appChannel", .string(channel))) }
        let obj = try await request(path: Path.token, session: session,
                                    extra: extra)
        session.signToken = obj["signToken"]?.scalarString ?? obj["sign"]?.scalarString
        session.encryToken = obj["encryToken"]?.scalarString
        session.cloudPassWord = obj["passWord"]?.scalarString ?? obj["cloudPassWord"]?.scalarString
        session.identifier = obj["identifier"]?.scalarString
        guard session.isTokenReady else { throw OfficialCloudError.missingToken }
    }

    private func fetchVehicleInfo(session: inout OfficialAuthorizationSession) async throws {
        let obj = try await request(path: Path.vehicleInfo, session: session,
                                    extra: [])
        var vehicle = OfficialCloudVehicle()
        vehicle.vin = obj["vin"]?.scalarString ?? ""
        vehicle.autoType = obj["autoType"]?.scalarString ?? ""
        vehicle.energyType = obj["energyType"]?.scalarString ?? "0"
        vehicle.airType = obj["airType"]?.scalarString ?? ""
        vehicle.plate = obj["plate"]?.scalarString ?? ""
        vehicle.model = obj["model"]?.scalarString ?? ""
        vehicle.alias = obj["alias"]?.scalarString ?? ""
        session.vehicle = vehicle
        if let objective = obj["objective"]?.scalarString { session.objective = objective }
    }

    private func fetchBleCredentials(session: OfficialAuthorizationSession) async throws -> BleCredentialSet {
        guard let association = session.vehicleAssociation else {
            throw OfficialCloudError.missingVehicle
        }
        let obj = try await request(path: Path.watchBlueInfo, session: session,
                                    extra: [])
        let dk = obj["dk"]?.scalarString
        let legacy = obj["bluetoothPassword"]?.scalarString ?? obj["password"]?.scalarString
        let family: OfficialBleFamily = (dk?.isEmpty == false) ? .dk : .legacy
        let keyNumber = obj["keyNo"]?.scalarString.flatMap(Int.init)
            ?? obj["keyNumber"]?.scalarString.flatMap(Int.init)
        let material = BleCredentialSet(
            authorizationID: session.id,
            association: association,
            watchImei: session.watchImei,
            family: family,
            dk: dk,
            legacyBluetoothPassword: legacy,
            authBluetoothProtocol: obj["authBluetoothProtocol"]?.scalarString,
            authBluetoothProtocolState: obj["authBluetoothProtocolState"]?.scalarString ?? "0",
            keyNumber: keyNumber.map(Int64.init),
            cloudBluetoothMAC: obj["mac"]?.scalarString ?? obj["bluetoothMac"]?.scalarString,
            ownerPhone: obj["ownerPhone"]?.scalarString,
            phoneCandidates: [],
            obtainedAtMilliseconds: clock.nowMilliseconds())
        guard material.hasUsableMaterial else {
            throw OfficialCloudError.invalidField("material")
        }
        return material
    }

    private struct QRStatus: Sendable {
        let codeStatus: String?
        let appChannel: String?
        var appChannelReady: Bool { !(appChannel ?? "").isEmpty && appChannel != "0" }
    }
}
