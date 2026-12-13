import Foundation

// MARK: - 瀹樻柟浜戞壂鐮佹巿鏉冨鎴风
// 娴佺▼锛堟潵鑷師 APK 鍙嶇紪璇戣瘉鎹級锛?//   createQrCode 鈫?鏄剧ず浜岀淮鐮?鈫?瀹樻柟 App 鎵爜纭 鈫?杞 getQRCodeStatus
//   鈫?appChannel 灏辩华 鈫?getToken 鈫?getVehicleInfo + getWatchBlueInfo
// 鍩哄潃锛歨ttps://dilinkwatchapp-cn.byd.auto/
// 璇存槑锛氬灞傚姞瀵嗕娇鐢ㄥ凡鎭㈠鐨?F 妯″紡 codec锛涘唴灞?AES/HMAC 鐢?OfficialCloudCrypto 鎻愪緵銆?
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

    // MARK: 涓绘祦绋?
    /// 鎵ц涓€娆″畬鏁存壂鐮佹巿鏉冦€傛瘡杞害 110 绉掋€佽疆璇?2500ms銆佹渶澶?6 杞€?    public func authorize(device: OfficialCloudDevice,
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

            // 1) 鍒涘缓浜岀淮鐮?            let qr: OfficialQRCode
            do {
                qr = try await createQrCode(session: session, round: round)
            } catch {
                onEvent(.issue(.sanitized(error, stage: "createQrCode", round: round)))
                continue
            }
            onEvent(.qrReady(qr))

            // 2) 杞绛夊緟瀹樻柟 App 纭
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

            // 3) 鎹㈠彇 Token
            do {
                try await exchangeToken(session: &session)
                onEvent(.tokenReady(session))
            } catch {
                onEvent(.issue(.sanitized(error, stage: "getToken", round: round)))
                continue
            }

            // 4) 鍙栬溅杈嗕俊鎭笌钃濈墮鏉愭枡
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

    // MARK: 鍗曚釜鎺ュ彛

    private func request(path: String, session: OfficialAuthorizationSession,
                         params: OfficialCloudObject) async throws -> OfficialCloudObject {
        let timestamp = String(clock.nowMilliseconds())
        let inner = try OfficialCloudWireAdapter.loginBody(params, session: session,
                                                      timestamp: timestamp)
        let wrapped = try OfficialCloudWireAdapter.wrapDevice(
            body: inner,
            deviceFields: OfficialCloudWireAdapter.deviceFields(session: session),
            serviceTime: timestamp)
        let sealed = try codec.seal(wrapped, mode: .f)
        // wrapDevice 宸插啓鍏?checkcode锛涙澶勫彧鍋氬灞傚皝瑁咃紝涓嶉噸澶嶈拷鍔犮€?
        guard let url = URL(string: Self.baseURL + path) else { throw OfficialCloudError.invalidField("url") }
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
        guard let uuid = obj["uuid"]?.stringValue, !uuid.isEmpty else { throw OfficialCloudError.missingUUID }
        return try OfficialQRCode(uuid: uuid, round: round,
                                  expiresAtMilliseconds: clock.nowMilliseconds() + 110_000)
    }

    private func queryQRStatus(session: OfficialAuthorizationSession, uuid: String) async throws -> QRStatus {
        var params = OfficialCloudObject(); params["uuid"] = .string(uuid)
        let obj = try await request(path: "watchApp/getQRCodeStatus", session: session, params: params)
        return QRStatus(codeStatus: obj["codeStatus"]?.stringValue,
                        appChannel: obj["appChannel"]?.stringValue)
    }

    private func exchangeToken(session: inout OfficialAuthorizationSession) async throws {
        var params = OfficialCloudObject()
        if let channel = session.appChannel { params["appChannel"] = .string(channel) }
        let obj = try await request(path: "watchApp/getToken", session: session, params: params)
        session.signToken = obj["signToken"]?.stringValue ?? obj["sign"]?.stringValue
        session.encryToken = obj["encryToken"]?.stringValue
        session.cloudPassWord = obj["passWord"]?.stringValue ?? obj["cloudPassWord"]?.stringValue
        session.identifier = obj["identifier"]?.stringValue
        guard session.isTokenReady else { throw OfficialCloudError.missingToken }
    }

    private func fetchVehicleInfo(session: inout OfficialAuthorizationSession) async throws {
        let params = OfficialCloudObject()
        let obj = try await request(path: "watchApp/getVehicleInfo", session: session, params: params)
        var vehicle = OfficialCloudVehicle()
        vehicle.vin = obj["vin"]?.stringValue ?? ""
        vehicle.autoType = obj["autoType"]?.stringValue ?? ""
        vehicle.energyType = obj["energyType"]?.stringValue ?? "0"
        vehicle.airType = obj["airType"]?.stringValue ?? ""
        vehicle.plate = obj["plate"]?.stringValue ?? ""
        vehicle.model = obj["model"]?.stringValue ?? ""
        vehicle.alias = obj["alias"]?.stringValue ?? ""
        session.vehicle = vehicle
    }

    private func fetchBleCredentials(session: OfficialAuthorizationSession) async throws -> BleCredentialSet {
        guard let association = session.vehicleAssociation else { throw OfficialCloudError.missingVehicle }
        let obj = try await request(path: "watchApp/getWatchBlueInfo", session: session, params: OfficialCloudObject())
        let dk = obj["dk"]?.stringValue
        let legacy = obj["bluetoothPassword"]?.stringValue ?? obj["password"]?.stringValue
        let family: OfficialBleFamily = (dk?.isEmpty == false) ? .dk : .legacy
        let keyNumber = obj["keyNo"]?.intValue ?? obj["keyNumber"]?.intValue
        let material = BleCredentialSet(
            authorizationID: session.id,
            association: association,
            watchImei: session.watchImei,
            family: family,
            dk: dk,
            legacyBluetoothPassword: legacy,
            authBluetoothProtocol: obj["authBluetoothProtocol"]?.stringValue,
            authBluetoothProtocolState: obj["authBluetoothProtocolState"]?.stringValue ?? "0",
            keyNumber: keyNumber.map(Int64.init),
            cloudBluetoothMAC: obj["mac"]?.stringValue ?? obj["bluetoothMac"]?.stringValue,
            ownerPhone: obj["ownerPhone"]?.stringValue,
            phoneCandidates: [],
            obtainedAtMilliseconds: clock.nowMilliseconds())
        guard material.hasUsableMaterial else { throw OfficialCloudError.invalidField("material") }
        return material
    }

    private struct QRStatus: Sendable {
        let codeStatus: String?
        let appChannel: String?
        var appChannelReady: Bool { !(appChannel ?? "").isEmpty && appChannel != "0" }
    }
}

/// 鏉愭枡鑾峰彇澶辫触閫氳繃 OfficialCloudMaterialReport 缁撴瀯鍖栦笂鎶ワ紙涓嶄吉閫犳垚鍔燂級
