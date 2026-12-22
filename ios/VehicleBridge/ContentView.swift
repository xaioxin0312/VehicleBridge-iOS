import SwiftUI
import Combine

@MainActor
final class VehicleViewModel: ObservableObject {
    @Published private(set) var state: VehicleState?
    @Published var broker = "wss://BROKER_HOST/mqtt"
    @Published var vehicleId = "VEHICLE_ID"
    @Published var username = ""
    @Published var password = ""
    @Published var topic = ""
    @Published var clientId = ""
    @Published var tlsCertificatePEM = ""
    @Published private(set) var error = ""
    @Published private(set) var status: MQTTClient.Status = .idle
    @Published private(set) var phase = ""
    @Published private(set) var activeBroker = ""
    @Published private(set) var subscribedTopic = ""
    @Published private(set) var receivedTopic = ""
    @Published private(set) var receivedAt: Date?
    @Published private(set) var rejectedAt: Date?
    @Published private(set) var acceptedCount = 0
    @Published private(set) var rejectedCount = 0
    @Published private(set) var localDemo = false
    @Published private(set) var sequenceNote = ""
    @Published private(set) var pairing: HeadUnitPairing?
    @Published private(set) var pairingNote = ""
    @Published private(set) var queryEvidence: [HeadUnitSnapshotEvidence] = []
    @Published private(set) var replyNote = ""
    let mqtt = MQTTClient()
    private let pairingStore = HeadUnitPairingStore()
    private var activePairing: HeadUnitPairing?
    private var activeVehicleId = ""
    private var aggregator = VehicleStateAggregator()
    private var tracker = HeadUnitSnapshotTracker()
    private var queryTimers: [String: Timer] = [:]
    private var subscriptions = Set<AnyCancellable>()

    var canQuery: Bool { status == .connected && activePairing != nil }
    var latestQuery: HeadUnitSnapshotEvidence? { queryEvidence.last }
    var hasRecentOutstandingQuery: Bool {
        guard let latest = latestQuery, latest.isAwaitingTerminal, let sent = latest.localSentAt else { return false }
        return Date().timeIntervalSince(sent) < 8
    }

    init() {
        clientId = UserDefaults.standard.string(forKey: "dmqtt.mqtt.clientId") ?? ""
        tlsCertificatePEM = UserDefaults.standard.string(forKey: "dmqtt.mqtt.tlsCertificatePEM") ?? ""
        mqtt.$status.sink { [weak self] value in
            guard let self else { return }
            switch value {
            case .error(let message): self.status = .error(self.redacted(message))
            case .closed(let message): self.status = .closed(self.redacted(message))
            default: self.status = value
            }
        }.store(in: &subscriptions)
        mqtt.$phase.sink { [weak self] in self?.phase = self?.redacted($0) ?? $0 }.store(in: &subscriptions)
        mqtt.onPublication = { [weak self] publication in self?.receive(publication) }
        mqtt.onError = { [weak self] message in self?.error = self?.redacted(message) ?? message }
        mqtt.onDiagnostic = { [weak self] message in self?.replyNote = self?.redacted(message) ?? message }
        mqtt.onDisconnect = { [weak self] _ in
            guard let self, let active = self.activePairing else { return }
            self.tracker.disconnected(routingIdentity: active.routingIdentity)
            self.refreshEvidence()
        }
        mqtt.onPublishEvent = { [weak self] event in
            guard let self else { return }
            switch event {
            case .acknowledged(let requestId, let packetId, let at): self.tracker.brokerAcknowledged(requestId: requestId, packetId: packetId, at: at)
            case .timedOut(let requestId, _): self.tracker.brokerUncertain(requestId: requestId, note: "8 秒未收 PUBACK；不重发，仍接受匹配的迟到 PUBACK")
            case .disconnected(let requestId, _): self.tracker.brokerUncertain(requestId: requestId, note: "连接断开；Broker 接收结果待确认")
            }
            self.refreshEvidence()
        }
        do {
            pairing = try pairingStore.load()
            if pairing != nil { pairingNote = "已从本机配置与 Keychain 恢复；请核对摘要后点击连接" }
        } catch { self.error = error.localizedDescription }
    }

    @discardableResult
    func savePairing(_ imported: HeadUnitPairing) -> Bool {
        do {
            try pairingStore.save(imported)
            pairing = imported
            pairingNote = "配对已保存；尚未为此配置建立连接，请核对摘要后点击连接"
            error = ""
            return true
        } catch { self.error = redacted(error.localizedDescription); return false }
    }
    func removePairing() {
        pairingStore.remove()
        pairing = nil
        pairingNote = "配对配置与 Keychain 密码已清除"
    }
    func connectPairing() {
        guard let pairing else { error = "请先导入车机配对码"; return }
        mqtt.close()
        clearReceipt()
        activePairing = pairing
        activeVehicleId = pairing.vehicleId
        activeBroker = redacted(pairing.displayAddress(pairing.phoneAddress))
        subscribedTopic = pairing.stateTopic + "\n" + pairing.responseTopic
        replyNote = ""
        error = ""
        mqtt.connect(.init(address: pairing.phoneAddress, topics: [pairing.stateTopic, pairing.responseTopic], username: pairing.username, password: pairing.password, clientId: "vehicle-bridge-ios-\(UUID().uuidString.prefix(8))"))
        pairingNote = "使用已核对的手机入口；车况与回执分别订阅"
    }

    /// Explicit compatibility mode: one user-supplied Topic/filter, no inferred
    /// command/reply route and no snapshot command button for a legacy connection.
    func connect() {
        error = ""
        let id = vehicleId.trimmingCharacters(in: .whitespacesAndNewlines)
        let configuredTopic = topic.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty || !configuredTopic.isEmpty else { error = "请填写车辆 ID 或 Topic"; return }
        if configuredTopic.isEmpty, id.contains("/") || id.contains("+") || id.contains("#") {
            error = "默认 Topic 的车辆 ID 请使用单一层级；通配符订阅请填写 Topic"
            return
        }
        let actualTopic = configuredTopic.isEmpty ? "vehiclebridge/\(id)/state" : configuredTopic
        let address = broker.trimmingCharacters(in: .whitespacesAndNewlines)
        let certificateText = tlsCertificatePEM.trimmingCharacters(in: .whitespacesAndNewlines)
        let pinned: [Data]
        if certificateText.isEmpty {
            pinned = []
        } else {
            do { pinned = try MQTLCertificate.derCertificates(fromPEM: certificateText) }
            catch { self.error = error.localizedDescription; return }
        }
        UserDefaults.standard.set(certificateText, forKey: "dmqtt.mqtt.tlsCertificatePEM")
        let configuredClientId = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveClientId = configuredClientId.isEmpty
            ? "vehicle-bridge-ios-\(UUID().uuidString.prefix(8))"
            : configuredClientId
        UserDefaults.standard.set(configuredClientId, forKey: "dmqtt.mqtt.clientId")
        mqtt.close()
        clearReceipt()
        activePairing = nil
        activeVehicleId = id
        subscribedTopic = actualTopic
        if var displayURL = URLComponents(string: address) {
            displayURL.user = nil; displayURL.password = nil; displayURL.query = nil; displayURL.fragment = nil
            activeBroker = redacted(displayURL.string ?? "地址格式错误")
        } else { activeBroker = "地址格式错误" }
        topic = actualTopic
        mqtt.connect(.init(address: address, topic: actualTopic, username: username, password: password,
                           clientId: effectiveClientId, tlsCertificates: pinned))
    }

    func querySnapshot() {
        guard canQuery, let active = activePairing else { error = "请先使用配对摘要连接并确认两个订阅"; return }
        guard !hasRecentOutstandingQuery else { return }
        do {
            let command = try HeadUnitSnapshotCommand.make(vehicleId: active.vehicleId)
            let payload = try command.payload()
            tracker.begin(command, pairing: active)
            let packetId = try mqtt.publishQoS1(topic: active.commandTopic, payload: payload, correlationID: command.requestId)
            tracker.sent(requestId: command.requestId, packetId: packetId, at: Date())
            let requestId = command.requestId
            queryTimers[requestId] = Timer.scheduledTimer(withTimeInterval: 8, repeats: false) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.queryTimers.removeValue(forKey: requestId)
                    self.tracker.checkTimeouts(now: Date())
                    self.refreshEvidence()
                }
            }
            refreshEvidence()
            replyNote = ""
            error = ""
        } catch {
            if let latest = tracker.latest, latest.localSentAt == nil { tracker.markUncertain(requestId: latest.id, note: "本机发送失败；未自动重发") }
            refreshEvidence()
            self.error = redacted(error.localizedDescription)
        }
    }

    private func receive(_ publication: MQTTWire.Publication) {
        let data = publication.payload, actualTopic = publication.topic
        // Reply routing has priority even in the manual compatibility mode. A bad
        // result on the reply route never reaches the legacy state fallback parser.
        if actualTopic == activePairing?.responseTopic || HeadUnitSnapshotReply.isCandidate(data) {
            do {
                let reply = try HeadUnitSnapshotReply.parse(data)
                guard let active = activePairing else { replyNote = "未建立新配对的回执路由；收到回执但未关联查询"; return }
                replyNote = tracker.receive(reply, topic: actualTopic, routingIdentity: active.routingIdentity, retained: publication.retained, at: Date()) ?? "已关联 requestId 的车机回执；详见分层证据"
                refreshEvidence()
            } catch { replyNote = "忽略无效回执：\(redacted(error.localizedDescription))；查询证据保持原值" }
            return
        }
        if let active = activePairing, actualTopic != active.stateTopic { replyNote = "忽略未配置的状态 Topic"; return }
        do {
            let receiptTime = Date()
            let next = try aggregator.ingest(data, fallbackVehicleId: activeVehicleId, topic: actualTopic, receivedAt: receiptTime)
            if let active = activePairing, next.vehicleId != active.vehicleId { throw HeadUnitPairingError.invalid("状态 vehicleId 与配对车辆不同") }
            sequenceNote = ""
            if let previous = state, previous.vehicleId == next.vehicleId, !previous.legacy, !next.legacy,
               let oldSequence = previous.sequence, let newSequence = next.sequence, newSequence <= oldSequence {
                sequenceNote = "sequence 未递增：可能是重复消息或采集端重启；屏幕显示本次收到的内容"
            }
            state = next
            receivedTopic = actualTopic
            receivedAt = receiptTime
            acceptedCount += 1
            if let active = activePairing {
                tracker.receive(next, topic: actualTopic, routingIdentity: active.routingIdentity, at: receiptTime)
                refreshEvidence()
            }
            error = ""
        } catch {
            rejectedAt = Date(); rejectedCount += 1
            self.error = "状态解析错误：\(redacted(error.localizedDescription))；保留上一条有效状态"
        }
    }
    func demo() {
        mqtt.close()
        clearReceipt()
        activePairing = nil
        activeBroker = "未连接（本地演示）"
        subscribedTopic = ""
        state = .demo(vehicleId: vehicleId)
        receivedAt = Date()
        localDemo = true
        error = ""
    }
    func redacted(_ message: String) -> String {
        var result = message
        let addresses = [pairing?.phoneAddress, pairing?.headUnitAddress, activePairing?.phoneAddress, activePairing?.headUnitAddress, broker].compactMap({ $0 })
        for address in addresses where !address.isEmpty { result = result.replacingOccurrences(of: address, with: MQTTWire.displayAddress(address)) }
        for secret in [pairing?.password, activePairing?.password, password].compactMap({ $0 }) where !secret.isEmpty { result = result.replacingOccurrences(of: secret, with: "••••") }
        return result
    }
    private func refreshEvidence() { queryEvidence = tracker.records }
    private func clearReceipt() {
        state = nil; receivedAt = nil; receivedTopic = ""; rejectedAt = nil
        aggregator.reset()
        acceptedCount = 0; rejectedCount = 0; localDemo = false; sequenceNote = ""
    }
}

@MainActor
struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var systemColorScheme
    @AppStorage("dm.themeMode") private var themeModeRaw = DmThemeMode.system.rawValue
    @StateObject private var mqtt = VehicleViewModel()
    @StateObject private var ble: BLEDiagnosticsManager
    @StateObject private var key: VehicleKeyModel
    @StateObject private var local = LocalVehicleModel()
    @State private var tab = 0
    @State private var mqttPresented = false
    @State private var diagnosticsPresented = false

    init() {
        let diagnostics = BLEDiagnosticsManager()
        _ble = StateObject(wrappedValue: diagnostics)
        _key = StateObject(wrappedValue: VehicleKeyModel(diagnostics: diagnostics))
    }

    var body: some View {
        TabView(selection: $tab) {
            DmVehicleView(isSelected: tab == 0, mqtt: mqtt, local: local, key: key)
                .tabItem { Label("车辆", systemImage: "car.side.fill") }.tag(0)
            DmBleView(key: key, ble: ble, mqtt: mqtt, local: local)
                .tabItem { Label("蓝牙", systemImage: "antenna.radiowaves.left.and.right") }.tag(1)
            DmMsgView(mqtt: mqtt, key: key)
                .tabItem { Label("消息", systemImage: "message.fill") }.tag(2)
            DmUserView(key: key, mqtt: mqtt, local: local)
                .tabItem { Label("用户", systemImage: "person.crop.circle") }.tag(3)
            BYDFusionView(mqtt: mqtt, ble: ble, key: key, local: local)
                .tabItem { Label("BYD 控车", systemImage: "car.side.and.exclamationmark") }.tag(4)
        }
        .tint(resolvedTheme.accent)
        .environment(\.dm, resolvedTheme)
        .preferredColorScheme(preferredScheme)
        .onChange(of: tab) { value in
            if value != 1 { key.stopScanForLeavingPage() }
        }
        .onChange(of: scenePhase) { value in
            if value == .background { ble.stopForBackground(); key.stopForBackground() }
            else if value == .active { ble.foregroundBecameActive(); key.foregroundBecameActive() }
        }
        .sheet(isPresented: $mqttPresented) {
            MQTTView(model: mqtt, onClose: { mqttPresented = false })
        }
        .sheet(isPresented: $diagnosticsPresented, onDismiss: closeDiagnostics) {
            BLEDiagnosticsView(model: ble, onClose: { diagnosticsPresented = false })
        }
    }

    /// 主题：跟随系统 / 强制浅色 / 强制深色
    private var preferredScheme: ColorScheme? {
        switch DmThemeMode(rawValue: themeModeRaw) ?? .system {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
    private var resolvedTheme: DmTheme {
        let isDark: Bool
        switch DmThemeMode(rawValue: themeModeRaw) ?? .system {
        case .dark: isDark = true
        case .light: isDark = false
        case .system: isDark = systemIsDark
        }
        return DmTheme(isDark: isDark)
    }
    private var systemIsDark: Bool { systemColorScheme == .dark }

    private func openDiagnostics() {
        guard !key.hasOutstandingOperations else { return }
        key.setDiagnosticsPageOpen(true)
        diagnosticsPresented = true
    }

    private func closeDiagnostics() {
        ble.stopForLeavingPage()
        // Old diagnostic peripherals remain a barrier until their terminal callback.
        key.setDiagnosticsPageOpen(false)
    }
}

@MainActor
struct MQTTView: View {
    @ObservedObject var model: VehicleViewModel
    var onClose: (() -> Void)? = nil
    @State private var pairingPresented = false
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("车况查询 · MQTT 3.1.1").font(.subheadline).foregroundStyle(.secondary)
                    GroupBox("新车机配对") {
                        VStack(alignment: .leading, spacing: 10) {
                            Button { pairingPresented = true } label: { Label("扫码 / 粘贴配对 JSON", systemImage: "qrcode.viewfinder") }.buttonStyle(.borderedProminent)
                            if let pairing = model.pairing {
                                HeadUnitPairingSummary(pairing: pairing)
                                HStack {
                                    Button("连接配对车机", action: model.connectPairing).buttonStyle(.borderedProminent)
                                    Button("清除配对", action: model.removePairing).buttonStyle(.bordered)
                                }
                            }
                            if !model.pairingNote.isEmpty { Text(model.pairingNote).font(.caption).foregroundStyle(.secondary) }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    GroupBox("旧版兼容 · 手工单 Topic 连接") {
                        VStack(spacing: 10) {
                            TextField("wss://BROKER_HOST/mqtt 或 mqtts://BROKER_HOST:8883", text: $model.broker).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                            TextField("车辆 ID", text: $model.vehicleId).textInputAutocapitalization(.never).autocorrectionDisabled()
                            TextField("Topic（留空使用默认）", text: $model.topic).textInputAutocapitalization(.never).autocorrectionDisabled()
                            TextField("用户名（可选）", text: $model.username).textInputAutocapitalization(.never).autocorrectionDisabled()
                            SecureField("密码（可选）", text: $model.password)
                            Button("手工连接并订阅", action: model.connect).buttonStyle(.bordered)
                            Text("单 Topic 保留原订阅过滤器；没有明确 command/reply 路由时仅接收状态。").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    HStack { Button("断开") { model.mqtt.close() }.buttonStyle(.bordered); Button("本地演示", action: model.demo).buttonStyle(.bordered); Spacer(); Circle().fill(color).frame(width: 9, height: 9); Text(model.status.text).font(.footnote) }
                    if !model.phase.isEmpty { Text(model.phase).font(.caption).foregroundStyle(.secondary) }
                    if !model.error.isEmpty { Text(model.error).font(.footnote).foregroundStyle(.red).textSelection(.enabled) }
                    queryView
                    if !model.activeBroker.isEmpty { receiptView }
                    if let state = model.state {
                        StateView(state: state)
                    } else {
                        VStack(spacing: 8) {
                            Image(systemName: "car.side").font(.largeTitle)
                            Text("暂无有效状态").font(.headline)
                            Text(model.status == .connected ? "已订阅，等待采集端后续消息；retain=false 不补发离线历史。" : "连接 broker，或点击本地演示。").font(.subheadline).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity).padding()
                    }
                    Text("后台限制：iOS 可能暂停 MQTT 长连接；本 app 不含推送和离线存储承诺。回到前台后请重新连接。\n接收时效仅表示本机收包时间，不证明车辆在线或数据准确。此处只实现 snapshot 采样查询；Broker PUBACK 与车机回执都不证明车辆物理动作。蓝牙钥匙仍在钥匙页操作。").font(.caption).foregroundStyle(.secondary)
                }.padding()
            }.navigationTitle("MQTT 车况")
                .toolbar {
                    if let onClose { ToolbarItem(placement: .cancellationAction) { Button("完成", action: onClose) } }
                }
        }
        .sheet(isPresented: $pairingPresented) { HeadUnitPairingView(model: model) }
    }

    private var queryView: some View {
        GroupBox("查询车况 · snapshot") {
            VStack(alignment: .leading, spacing: 9) {
                Button("查询车况", action: model.querySnapshot).buttonStyle(.borderedProminent)
                    .disabled(!model.canQuery || model.hasRecentOutstandingQuery)
                Text("只请求车机重新采样并发布状态；等待超过 8 秒或断线显示待确认，保留 requestId，不自动重发。新点一次才生成新的查询。").font(.caption).foregroundStyle(.secondary)
                if let evidence = model.latestQuery { queryEvidence(evidence) }
                if !model.replyNote.isEmpty { Text(model.redacted(model.replyNote)).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                if model.queryEvidence.count > 1 {
                    DisclosureGroup("此前查询证据（\(model.queryEvidence.count - 1)）") {
                        ForEach(Array(model.queryEvidence.dropLast().reversed())) { evidence in
                            queryEvidence(evidence).padding(.vertical, 7)
                        }
                    }
                }
                if !model.canQuery { Text("使用新配对连接并确认车况、回执两个订阅后可查询。").font(.caption).foregroundStyle(.secondary) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func queryEvidence(_ evidence: HeadUnitSnapshotEvidence) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(evidence.summary).font(.subheadline.bold())
            Text("车辆：\(evidence.command.vehicleId) · requestId：\(evidence.id)").font(.caption.monospaced()).textSelection(.enabled)
            Text("1 · 本机发送：\(stamp(evidence.localSentAt))\(evidence.packetId.map { " · QoS1 packet ID \($0)" } ?? "")")
            Text("2 · Broker PUBACK：\(stamp(evidence.brokerAcknowledgedAt))")
            Text(evidence.brokerNote).foregroundStyle(.secondary)
            Text("3 · 车机回执：\(evidence.reply?.status.text ?? "尚未收到匹配回执")")
            if let reply = evidence.reply {
                Text("回执本机接收：\(stamp(evidence.replyReceivedAt)) · 车机 epoch ms：\(reply.timestamp)")
                if !reply.message.isEmpty { Text(model.redacted(reply.message)).textSelection(.enabled) }
            }
            if evidence.terminalArrivedExpired { Text("终态在请求期限后到达，或车机时钟超出窗口；不标为本次确认成功。").foregroundStyle(.orange) }
            Text("4 · 对应 snapshotSequence：\(evidence.reply?.snapshotSequence.map(String.init) ?? "终态尚未引用") · 状态收到：\(stamp(evidence.snapshotReceivedAt))")
            if let source = evidence.snapshotSource { Text("对应状态 source=\(source)；\(source == "demo" ? "演示来源，不作为实车数据" : "BYD 来源标签未独立核验物理状态")").foregroundStyle(source == "demo" ? Color.orange : Color.secondary) }
            if !evidence.uncertainty.isEmpty { Text(evidence.uncertainty).foregroundStyle(.orange) }
        }.font(.caption).frame(maxWidth: .infinity, alignment: .leading)
    }
    private func stamp(_ date: Date?) -> String { date?.formatted(date: .numeric, time: .standard) ?? "待确认" }

    private var receiptView: some View {
        GroupBox("本次连接与接收") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Broker：\(model.activeBroker)").textSelection(.enabled)
                if !model.subscribedTopic.isEmpty { Text("订阅过滤器：\(model.subscribedTopic)").textSelection(.enabled) }
                if !model.receivedTopic.isEmpty { Text("最近有效消息 Topic：\(model.receivedTopic)").textSelection(.enabled) }
                if let receivedAt = model.receivedAt {
                    Text("\(model.localDemo ? "本地生成" : "本机接收")：\(receivedAt.formatted(date: .numeric, time: .standard))")
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let seconds = max(0, context.date.timeIntervalSince(receivedAt))
                        Text(freshness(seconds)).foregroundStyle(seconds > 30 && !model.localDemo ? Color.orange : Color.secondary)
                    }
                }
                if !model.localDemo {
                    Text("有效消息 \(model.acceptedCount) · 解析错误 \(model.rejectedCount)")
                    if let rejectedAt = model.rejectedAt { Text("最近解析错误：\(rejectedAt.formatted(date: .numeric, time: .standard))").foregroundStyle(.secondary) }
                }
                if !model.sequenceNote.isEmpty { Text(model.sequenceNote).foregroundStyle(.orange) }
            }.font(.caption).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func freshness(_ seconds: TimeInterval) -> String {
        if model.localDemo { return "本地演示快照；未接收网络消息" }
        let age = Int(seconds)
        if model.status != .connected { return "当前未订阅；保留快照，接收于 \(age) 秒前" }
        return age > 30 ? "距最近有效消息 \(age) 秒（超过 30 秒提示阈值）" : "距最近有效消息 \(age) 秒"
    }
    private var color: Color { switch model.status { case .connected: return .green; case .connecting: return .orange; case .error: return .red; default: return .gray } }
}

struct StateView: View {
    let state: VehicleState
    private let titles = ["speedKph":"速度", "socPct":"电量", "batteryRangeKm":"剩余续航", "totalMileageKm":"总里程", "fuelPct":"燃油比例", "fuelRangeKm":"燃油续航", "hevMileageKm":"混动里程", "carType":"能源类型原值", "batteryEnergy":"电池能量原值", "fuelEnergy":"燃油能量原值", "windowLf":"左前窗原值", "windowRf":"右前窗原值", "windowLr":"左后窗原值", "windowRr":"右后窗原值", "windowMoon":"天窗原值", "windowSun":"遮阳帘原值", "lfTyreP":"左前胎压原值", "rfTyreP":"右前胎压原值", "lbTyreP":"左后胎压原值", "rbTyreP":"右后胎压原值", "lfTyreT":"左前胎温原值", "rfTyreT":"右前胎温原值", "lbTyreT":"左后胎温原值", "rbTyreT":"右后胎温原值", "doorLock":"门锁原值", "mainBelt":"主驾安全带原值", "tempInBt":"车内温度 BT 原值", "inHumidity":"车内湿度原值", "tempIn":"车内温度原值", "tempOut":"车外温度原值", "motoSpeed":"电机转速原值", "enginSpeed":"发动机转速原值", "wheelAngle":"方向盘角度原值", "breakDeep":"制动深度原值", "accelerate":"加速踏板原值", "power":"空调电源原值", "compress":"压缩机模式原值", "temp":"空调温度原值", "wind":"风量原值", "ventilation":"通风状态原值", "cycleMode":"循环模式原值", "airClean":"空气净化原值", "rearDefrost":"后除霜原值", "frontDefrost":"前除霜原值", "isAcAuto":"自动空调原值", "isFenKong":"分区控制原值"]
    private let units = ["speedKph":" km/h", "socPct":" %", "fuelPct":" %", "batteryRangeKm":" km", "fuelRangeKm":" km", "totalMileageKm":" km", "hevMileageKm":" km"]
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { Text(state.source == "demo" ? "演示来源数据" : "BYD 来源标签").font(.headline); Spacer(); Text(state.vehicleId).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
            stateMetadata
            categoryTimes
            if state.metrics.isEmpty { Text("metrics 为空；请展开诊断与 raw 检查采集结果。").font(.subheadline).foregroundStyle(.secondary) }
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                ForEach(state.metrics.keys.sorted(), id: \.self) { key in
                    if let value = state.metrics[key] {
                        VStack(alignment: .leading) {
                            Text(titles[key] ?? key).font(.caption).foregroundStyle(.secondary)
                            Text((value == .null ? "未提供" : value.display) + (value.number != nil ? units[key] ?? "" : "")).font(.title3.bold()).textSelection(.enabled)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding().background(.thinMaterial).clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                }
            }
            if !state.diagnostics.isEmpty {
                DisclosureGroup("诊断（\(state.diagnostics.count)）") {
                    ForEach(Array(state.diagnostics.enumerated()), id: \.offset) { _, item in Text(item.display).font(.caption).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }
                }
            }
            DisclosureGroup("raw 原始字段（\(state.raw.count)）") {
                if state.raw.isEmpty { Text("{}").font(.caption).frame(maxWidth: .infinity, alignment: .leading) }
                ForEach(state.raw.keys.sorted(), id: \.self) { key in
                    if let value = state.raw[key] {
                        VStack(alignment: .leading, spacing: 2) { Text(key).font(.caption.bold()); Text(value.display).font(.caption.monospaced()).textSelection(.enabled) }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 3)
                    }
                }
            }
        }.padding().background(.regularMaterial).clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private var stateMetadata: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("source=\(state.source) · \(state.legacy ? "legacy 兼容转换" : "v1 JSON")").font(.caption)
            Text("schema：\(state.schema)\(state.legacy ? "（本地规范化，原帧未声明）" : "")").font(.caption).foregroundStyle(.secondary)
            if let timestamp = state.timestamp {
                Label("设备时间：\(Date(timeIntervalSince1970: timestamp / 1000).formatted(date: .numeric, time: .standard))", systemImage: "clock")
                Text("epoch ms \(timestamp, specifier: "%.0f")").font(.caption).foregroundStyle(.secondary)
            } else {
                Label("设备时间未提供", systemImage: "clock").foregroundStyle(.secondary)
            }
            if let sequence = state.sequence {
                Text("sequence \(String(sequence))").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("sequence 未提供；按本机到达顺序更新，不推断车辆采集顺序").font(.caption).foregroundStyle(.secondary)
            }
            if let generatedAt = state.messageGeneratedAt {
                Text("发送端 DiFans：\(Date(timeIntervalSince1970: generatedAt / 1000).formatted(date: .numeric, time: .standard))（非车辆采样时间）").font(.caption).foregroundStyle(.secondary)
            }
            if state.legacyCategory != nil, state.legacyVehicleName == nil {
                Text("无名帧：按配置车辆 ID 与实际 Topic 隔离；该标签未确认车辆身份").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var categoryTimes: some View {
        if !state.legacyCategories.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("类别快照（分别保留最近一次）").font(.subheadline.bold())
                ForEach(state.legacyCategories, id: \.category) { snapshot in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(snapshot.category.title).font(.caption.bold())
                        Text("本机接收：\(snapshot.receivedAt.formatted(date: .numeric, time: .standard)) · \(snapshot.raw.count) 个原始字段").font(.caption)
                        if let generatedAt = snapshot.messageGeneratedAt {
                            Text("DiFans 生成：\(Date(timeIntervalSince1970: generatedAt / 1000).formatted(date: .numeric, time: .standard))").font(.caption)
                        }
                    }
                }
                Text("不同类别可能采集于不同时刻；共有字段显示最近到达类别的值，分类原值保留于 raw。").font(.caption)
            }.foregroundStyle(.secondary)
        }
    }
}
