import Foundation
import Combine

/// Keeps LAN receipts in a separate aggregation domain from broker and cloud data.
@MainActor
final class LocalVehicleModel: ObservableObject {
    @Published var vehicleId: String
    @Published var headUnitHost: String
    @Published private(set) var running = false
    @Published private(set) var tcpListening = false
    @Published private(set) var tcpConnected = false
    @Published private(set) var udpListening = false
    @Published private(set) var status = "尚未启动局域网连接"
    @Published private(set) var state: VehicleState?
    @Published private(set) var receivedAt: Date?
    @Published private(set) var channel = ""
    @Published private(set) var acceptedCount = 0
    @Published private(set) var rejectedCount = 0
    @Published private(set) var error = ""
    @Published private(set) var querySubmittedAt: Date?
    @Published private(set) var lastCommand = ""
    @Published private(set) var commandSubmittedAt: Date?
    @Published private(set) var commandStatus = ""
    private let defaults: UserDefaults
    private var link: LocalHeadUnitLink?
    private var aggregator = VehicleStateAggregator()
    private var generation = UUID()

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        vehicleId = defaults.string(forKey: "VehicleBridge.local.vehicleId") ?? ""
        headUnitHost = defaults.string(forKey: "VehicleBridge.local.headUnitHost") ?? ""
    }

    func usePairing(_ pairing: HeadUnitPairing) {
        stop()
        vehicleId = pairing.vehicleId
        status = "已采用配对车辆 ID；填写车机在同一局域网的地址后启动"
    }

    func start() {
        stop()
        do {
            let configuration = try LocalHeadUnitLink.Configuration(
                vehicleId: vehicleId.trimmingCharacters(in: .whitespacesAndNewlines),
                headUnitHost: headUnitHost)
            let run = UUID()
            generation = run
            aggregator.reset()
            state = nil; receivedAt = nil; querySubmittedAt = nil
            acceptedCount = 0; rejectedCount = 0; channel = ""; error = ""
            vehicleId = configuration.vehicleId; headUnitHost = configuration.headUnitHost
            defaults.set(vehicleId, forKey: "VehicleBridge.local.vehicleId")
            defaults.set(headUnitHost, forKey: "VehicleBridge.local.headUnitHost")
            let next = LocalHeadUnitLink(configuration: configuration)
            next.onStatus = { [weak self] update in
                guard let self, self.generation == run else { return }
                self.running = update.running
                self.tcpListening = update.tcpListening
                self.tcpConnected = update.tcpConnected
                self.udpListening = update.udpListening
                self.status = Self.statusText(update.code)
            }
            next.onQuerySubmitted = { [weak self] in
                guard let self, self.generation == run else { return }
                self.querySubmittedAt = Date()
            }
            next.onCommandSubmitted = { [weak self] text in
                guard let self, self.generation == run else { return }
                self.lastCommand = text
                self.commandSubmittedAt = Date()
                self.commandStatus = "已通过局域网 UDP 提交（不代表车辆已执行）"
            }
            next.onPayload = { [weak self] payload, context in
                guard let self, self.generation == run else { return }
                self.receive(payload, context: context)
            }
            link = next
            next.start()
        } catch {
            self.error = (error as? LocalHeadUnitLink.LinkError)?.code ?? "LOCAL_CONFIGURATION_FAILED"
        }
    }

    func stop() {
        generation = UUID()
        let old = link; link = nil
        old?.stop()
        running = false; tcpListening = false; tcpConnected = false; udpListening = false
        aggregator.reset()
        status = "局域网已停止；保留最近有效快照"
    }

    func enteredBackground() {
        stop()
        status = "进入后台，局域网监听已停止；回到前台后手动启动"
    }

    func querySnapshot() {
        guard running, udpListening else { error = "请先启动局域网监听"; return }
        error = ""
        link?.requestSnapshot()
    }

    @discardableResult
    func sendCommand(_ command: String) -> Bool {
        guard running, udpListening else {
            error = "请先启动局域网监听并确认车机地址"
            return false
        }
        let value = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.contains("\n"), !value.contains("\r") else {
            error = "命令为空或包含换行"
            return false
        }
        error = ""
        commandStatus = "正在发送：\(value)"
        lastCommand = value
        link?.sendCommand(value)
        return true
    }

    private func receive(_ payload: Data, context: LocalHeadUnitLink.Context) {
        do {
            let now = Date()
            // Parse first so an explicit foreign identity never changes the aggregation cache.
            let parsed = try LegacyParser.parse(payload, fallbackVehicleId: context.configuredVehicleId)
            guard parsed.vehicleId == context.configuredVehicleId else {
                rejectedCount += 1; error = "忽略与本次配置车辆 ID 不同的状态"; return
            }
            let next = try aggregator.ingest(payload, fallbackVehicleId: context.configuredVehicleId,
                                              topic: context.aggregationKey, receivedAt: now)
            state = next; receivedAt = now; channel = context.channel.rawValue.uppercased()
            acceptedCount += 1; error = ""
        } catch {
            rejectedCount += 1
            self.error = "局域网消息未通过车况解析；保留最近有效快照"
        }
    }

    private static func statusText(_ code: String) -> String {
        switch code {
        case "LOCAL_RESOLVING_EXPLICIT_PEER": return "正在核对已配置的车机地址"
        case "LOCAL_TCP_LISTENING_UNAUTHENTICATED": return "手机 TCP 监听已启动，等待车机连接"
        case "LOCAL_UDP_LISTENING_UNAUTHENTICATED": return "手机 UDP 监听已启动"
        case "LOCAL_TCP_CONNECTED_UNAUTHENTICATED": return "车机 TCP 已连接；等待有效车况"
        case "LOCAL_UDP_QUERY_SUBMITTED_UNCONFIRMED": return "只读查询已交给本机 UDP；等待车况，尚无业务回执"
        case "LOCAL_QUERY_NOT_READY_OR_BUSY": return "查询通道尚未就绪或上次查询仍在发送"
        case "LOCAL_COMMAND_INVALID": return "命令为空或包含换行，未发送"
        case "LOCAL_COMMAND_SUBMITTED_UNCONFIRMED": return "命令已通过局域网 UDP 提交，等待车机状态确认"
        case "LOCAL_COMMAND_SEND_FAILED": return "局域网命令发送失败"
        case "LOCAL_STOPPED": return "局域网已停止"
        case "TCP_IDLE_TIMEOUT": return "TCP 空闲已断开；车机可手动重连，UDP 监听继续"
        default: return "局域网状态：" + code
        }
    }
}
