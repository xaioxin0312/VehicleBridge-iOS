import Foundation

// MARK: - 官方云扫码授权客户端
// 流程（来自原 APK 反编译证据）：
//   createQrCode -> 显示二维码 -> 官方 App 扫码确认 -> 轮询 getQRCodeStatus
//   -> appChannel 就绪 -> getToken -> getVehicleInfo + getWatchBlueInfo
// 基址：https://dilinkwatchapp-cn.byd.auto/

public actor OfficialCloudAuthorizer {
    public static let baseURL = "https://dilinkwatchapp-cn.byd.auto/"

    private let transport: OfficialCloudHTTPTransport
    private let clock: OfficialCloudClock
    private let codec: OfficialCloudOuterCodec
    private var running = false

    public init(transport: OfficialCloudHTTPTransport,
                clock: OfficialCloudClock = OfficialSystemClock()) {
        self.transport = transport
        self.clock = clock
        self.codec = WatchCloudOuterAdapter()
    }

    public var isRunning: Bool { running }

    /// 执行一次完整扫码授权。每轮约 110 秒、轮询 2500ms、最多 6 轮。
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
                try await exchangeToken(session: &session)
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

    // MARK: 单个接口

    private func request(path: String, session: OfficialAuthorizationSession,
                         params: OfficialCloudObject) async throws -> OfficialCloudObject {
        let timestamp = String(clock.nowMilliseconds())
        let inner = try OfficialCloudWireAdapter.loginBody(params, session: session, timestamp: timestamp)
        let wrapped = try OfficialCloudWireAdapter.wrapDevice(
            body: inner,
            deviceFields: OfficialCloudWireAdapter.deviceFields(session: session),
            serviceTime: timestamp)
        let sealed = try codec.seal(wrapped, mode: .f)

        guard let url = URL(string: Self.baseURL + path) else {
            throw OfficialCloudError.invalidField("url")
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(session.watchImei, forHTTPHeaderField: "imei")
        req.httpBody = Data(sealed.utf8)
        req.timeoutInterval = 30

        let response = try await transport.send(req)
        guard (200...299).contains(response.statusCode) else {
            throw OfficialCloudError.httpStatus(response.statusCode)
        }
        if response.body.count > 2_097_152 { throw OfficialCloudError.oversizedResponse }
        let plain = try codec.open(String(decoding: response.body, as: UTF8.self))
        return try OfficialCloudWireAdapter.parseObject(plain)
    }

    private func createQrCode(session: OfficialAuthorizationSession, round: Int) async throws -> OfficialQRCode {
        let params = OfficialCloudObject()
        let obj = try await request(path: "watchApp/createQrCode", session: session, params: params)
        guard let uuid = obj["uuid"]?.scalarString, !uuid.isEmpty else {
            throw OfficialCloudError.missingUUID
        }
        return try OfficialQRCode(uuid: uuid, round: round,
                                  expiresAtMilliseconds: clock.nowMilliseconds() + 110_000)
    }

    private func queryQRStatus(session: OfficialAuthorizationSession, uuid: String) async throws -> QRStatus {
        var params = OfficialCloudObject()
        params["uuid"] = .string(uuid)
        let obj = try await request(path: "watchApp/getQRCodeStatus", session: session, params: params)
        return QRStatus(codeStatus: obj["codeStatus"]?.scalarString,
                        appChannel: obj["appChannel"]?.scalarString)
    }

    private func exchangeToken(session: inout OfficialAuthorizationSession) async throws {
        var params = OfficialCloudObject()
        if let channel = session.appChannel { params["appChannel"] = .string(channel) }
        let obj = try await request(path: "watchApp/getToken", session: session, params: params)
        session.signToken = obj["signToken"]?.scalarString ?? obj["sign"]?.scalarString
        session.encryToken = obj["encryToken"]?.scalarString
        session.cloudPassWord = obj["passWord"]?.scalarString ?? obj["cloudPassWord"]?.scalarString
        session.identifier = obj["identifier"]?.scalarString
        guard session.isTokenReady else { throw OfficialCloudError.missingToken }
    }

    private func fetchVehicleInfo(session: inout OfficialAuthorizationSession) async throws {
        let params = OfficialCloudObject()
        let obj = try await request(path: "watchApp/getVehicleInfo", session: session, params: params)
        var vehicle = OfficialCloudVehicle()
        vehicle.vin = obj["vin"]?.scalarString ?? ""
        vehicle.autoType = obj["autoType"]?.scalarString ?? ""
        vehicle.energyType = obj["energyType"]?.scalarString ?? "0"
        vehicle.airType = obj["airType"]?.scalarString ?? ""
        vehicle.plate = obj["plate"]?.scalarString ?? ""
        vehicle.model = obj["model"]?.scalarString ?? ""
        vehicle.alias = obj["alias"]?.scalarString ?? ""
        session.vehicle = vehicle
    }

    private func fetchBleCredentials(session: OfficialAuthorizationSession) async throws -> BleCredentialSet {
        guard let association = session.vehicleAssociation else {
            throw OfficialCloudError.missingVehicle
        }
        let params = OfficialCloudObject()
        let obj = try await request(path: "watchApp/getWatchBlueInfo", session: session, params: params)
        let dk = obj["dk"]?.scalarString
        let legacy = obj["bluetoothPassword"]?.scalarString ?? obj["password"]?.scalarString
        let family: OfficialBleFamily = (dk?.isEmpty == false) ? .dk : .legacy
        let keyNumber = obj["keyNo"]?.scalarString.flatMap(Int.init) ?? obj["keyNumber"]?.scalarString.flatMap(Int.init)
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
