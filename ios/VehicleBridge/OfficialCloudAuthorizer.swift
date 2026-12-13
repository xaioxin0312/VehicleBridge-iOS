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
    /// 最近一次响应的可读预览，用于诊断（不含密钥）
    private var lastResponsePreview = ""
    private var lastEnvelopePreview = ""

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

            // 校时失败不阻断主流程：timeBase 保持 0 继续，二维码仍可生成与轮询。
            if !calibrated {
                if let _ = try? await calibrateServerTime(session: session) {
                    // 已校时
                } else {
                    calibrated = true // 只尝试一次，避免每轮重复失败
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
                    onEvent(.status(round: round, rawCodeStatus: status.codeStatus,
                                    rawAppChannel: status.appChannel, rawKeys: status.rawKeys))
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
        // serverTime() 使用 bodyWatchInfo（明文），并带两个空字段 objective / identifier
        let obj = try await request(path: Path.serverTime, session: session,
                                    extra: [("objective", .string("")), ("identifier", .string(""))],
                                    mode: .watchInfo)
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

    /// 请求体构造模式（原版三类接口用法不同）
    private enum BodyMode {
        /// bodyWatchInfo：明文参数 + sign（createQrCode / getServerCurrentTime）
        case watchInfo
        /// bodyParams：encryData 加密 + sign，key=watchImei，includeSession=false，includeChannel=false（getQRCodeStatus）
        case encrypted
        /// bodyParams：encryData + sign，key=watchImei，includeSession=false，includeChannel=true（getToken）
        case encryptedChannel
        /// bodyLoginParams：登录态，key=encryToken，includeSession=true（getVehicleInfo / getWatchBlueInfo）
        case login
    }

    /// bodyWatchInfo：参数 + sign（key = watchImei），明文 WatchPy 序列化，不含 encryData。
    private func bodyWatchInfo(session: OfficialAuthorizationSession,
                               extra: [(String, OfficialCloudValue)] = []) throws -> String {
        var params = watchInfoParams(session: session, extra: extra)
        let sign = try OfficialCloudCrypto.sign(params, signKey: session.watchImei)
        params["sign"] = .string(sign)
        return OfficialCloudWireAdapter.watchPyValue(.object(params))
    }

    private func watchInfoParams(session: OfficialAuthorizationSession,
                                 extra: [(String, OfficialCloudValue)] = []) -> OfficialCloudObject {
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
        return params
    }

    private func request(path: String, session: OfficialAuthorizationSession,
                         extra: [(String, OfficialCloudValue)] = [],
                         mode: BodyMode = .watchInfo) async throws -> OfficialCloudObject {
        let body: String
        switch mode {
        case .watchInfo:
            body = try bodyWatchInfo(session: session, extra: extra)
        case .encrypted:
            // bodyParams(params, watchImei, null, false, false)：encryData + sign
            let params = watchInfoParams(session: session, extra: extra)
            body = try OfficialCloudWireAdapter.bodyParams(
                params,
                session: session,
                encryptionKey: session.watchImei,
                signKey: session.watchImei,
                timestamp: nowTimestamp(),
                includeSession: false,
                includeChannel: false)
        case .encryptedChannel:
            // getToken：bodyParams({uuid}, watchImei, null, false, true) —— includeChannel=true 带上 appChannel
            let params = watchInfoParams(session: session, extra: extra)
            body = try OfficialCloudWireAdapter.bodyParams(
                params,
                session: session,
                encryptionKey: session.watchImei,
                signKey: session.watchImei,
                timestamp: nowTimestamp(),
                includeSession: false,
                includeChannel: true)
        case .login:
            // bodyLoginParams()：登录态，key=encryToken，includeSession=true
            let params = watchInfoParams(session: session, extra: extra)
            body = try OfficialCloudWireAdapter.bodyParams(
                params,
                session: session,
                encryptionKey: session.encryToken ?? "",
                signKey: session.signToken ?? session.watchImei,
                timestamp: nowTimestamp(),
                includeSession: true,
                includeChannel: true)
        }
        var req = makeRequest(path: path, session: session, body: body)

        let response = try await transport.send(req)
        guard (200...299).contains(response.statusCode) else {
            throw OfficialCloudError.httpStatus(response.statusCode)
        }
        guard response.body.count <= 2_097_152 else { throw OfficialCloudError.oversizedResponse }

        // 响应可能是 F 封装（与请求对称）：先尝试解密，失败则按明文解析。
        let raw = String(decoding: response.body, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        lastEnvelopePreview = String(raw.prefix(120))

        // 主要形态：{"response":"F<密文>"} —— 取出 response 字段再解密
        if let outer = try? OfficialCloudWireAdapter.parseObject(response.body),
           let sealed = outer["response"]?.scalarString ?? outer["respondData"]?.scalarString
                        ?? outer["data"]?.scalarString,
           let opened = try? codec.open(sealed) {
            return try unwrap(opened, session: session, mode: mode)
        }
        // 整个 body 就是纯密文
        if let opened = try? codec.open(raw), opened.count > 1 {
            return try unwrap(opened, session: session, mode: mode)
        }
        // 明文 JSON 直接走
        return try unwrap(response.body, session: session, mode: mode)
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

    /// business/unwrap：解析解密后的业务 JSON（可能仍包一层 response/respondData）。
    private func unwrap(_ data: Data, session: OfficialAuthorizationSession,
                        mode: BodyMode) throws -> OfficialCloudObject {
        lastResponsePreview = String(decoding: data.prefix(300), as: UTF8.self)
        if data.isEmpty { throw OfficialCloudError.invalidJSON }
        let obj: OfficialCloudObject
        do {
            obj = try OfficialCloudWireAdapter.parseObject(data)
        } catch {
            throw OfficialCloudError.business(code: "unparsable", message: lastResponsePreview)
        }
        if let code = obj["code"]?.scalarString, !code.isEmpty, code != "0" {
            throw OfficialCloudError.business(code: code, message: obj["message"]?.scalarString ?? "")
        }
        // 内层解密 key：login 模式用 encryToken，其余用 watchImei
        let innerKey = (mode == .login) ? (session.encryToken ?? session.watchImei) : session.watchImei
        for key in ["respondData", "response", "data"] {
            guard let inner = obj[key], let cipher = inner.scalarString, !cipher.isEmpty else { continue }
            if let plain = try? OfficialCloudCrypto.decrypt(cipher, base64Key: innerKey),
               let decrypted = plain.data(using: .utf8) {
                if let nested = try? OfficialCloudWireAdapter.parseObject(decrypted) {
                    return nested
                }
                throw OfficialCloudError.business(code: "plainNotJSON",
                                                  message: String(plain.prefix(200)))
            }
            if let opened = try? codec.open(cipher),
               let nested = try? OfficialCloudWireAdapter.parseObject(opened) {
                return nested
            }
            if let direct = try? OfficialCloudWireAdapter.parseObject(Data(cipher.utf8)) {
                return direct
            }
        }
        return obj
    }

    // MARK: - 具体接口

    private func createQrCode(session: OfficialAuthorizationSession, round: Int) async throws -> OfficialQRCode {
        let obj = try await request(path: Path.createQrCode, session: session,
                                    extra: [])
        for key in ["uuid", "qrCode", "qrCodeId", "qrcode", "qr", "id", "code"] {
            if let value = obj[key]?.scalarString, !value.isEmpty, value.count >= 8 {
                return try OfficialQRCode(uuid: value, round: round,
                                          expiresAtMilliseconds: clock.nowMilliseconds() + 110_000)
            }
        }
        let keys = obj.fields.map { $0.key }.joined(separator: ",")
        throw OfficialCloudError.business(
            code: "noUUID",
            message: "keys=[\(keys)] resp=\(lastResponsePreview) env=\(lastEnvelopePreview)")
    }

    private func queryQRStatus(session: OfficialAuthorizationSession, uuid: String) async throws -> QRStatus {
        let obj = try await request(path: Path.qrStatus, session: session,
                                    extra: [("uuid", .string(uuid))], mode: .encrypted)
        let codeStatus = obj["codeStatus"]?.scalarString ?? obj["status"]?.scalarString
        let appChannel = obj["appChannel"]?.scalarString
        return QRStatus(codeStatus: codeStatus, appChannel: appChannel,
                        rawKeys: obj.fields.map { $0.key })
    }

    private func exchangeToken(session: inout OfficialAuthorizationSession, uuid: String) async throws {
        var extra: [(String, OfficialCloudValue)] = [("uuid", .string(uuid))]
        if let channel = session.appChannel { extra.append(("appChannel", .string(channel))) }
        // getToken 用 bodyParams（encryData 加密），includeChannel=true 带上 appChannel
        let obj = try await request(path: Path.token, session: session,
                                    extra: extra, mode: .encryptedChannel)
        session.signToken = obj["signToken"]?.scalarString ?? obj["sign"]?.scalarString
        session.encryToken = obj["encryToken"]?.scalarString
        session.cloudPassWord = obj["passWord"]?.scalarString ?? obj["cloudPassWord"]?.scalarString
        session.identifier = obj["identifier"]?.scalarString
        session.identifierType = obj["identifierType"]?.scalarString
        session.objective = obj["objective"]?.scalarString
        session.vehicleBrand = obj["vehicleBrand"]?.scalarString
        if let channel = obj["appChannel"]?.scalarString, !channel.isEmpty { session.appChannel = channel }
        guard session.isTokenReady else { throw OfficialCloudError.missingToken }
    }

    private func fetchVehicleInfo(session: inout OfficialAuthorizationSession) async throws {
        let obj = try await request(path: Path.vehicleInfo, session: session,
                                    extra: [], mode: .login)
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
        // 原版 getWatchBlueInfo 只依赖登录态（bodyLoginParams），不要求 vehicleAssociation。
        // association 用 getToken 已取得的 identifier/objective 构建；vehicle 为空时用空关联，不阻断材料获取。
        let association = session.vehicleAssociation
            ?? OfficialCloudVehicleAssociation(vin: session.objective ?? "",
                                               identifier: session.identifier ?? "",
                                               vehicleBrand: session.vehicleBrand ?? "")
        let obj = try await request(path: Path.watchBlueInfo, session: session,
                                    extra: [], mode: .login)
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
        let rawKeys: [String]
        var appChannelReady: Bool { !(appChannel ?? "").isEmpty && appChannel != "0" }
    }
}
