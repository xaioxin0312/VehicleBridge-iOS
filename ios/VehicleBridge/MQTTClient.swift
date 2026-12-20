import Foundation
import Combine
import Network
import Security

/// MQTT 3.1.1 snapshot transport. Every callback/deadline belongs to one connection
/// generation. Connection, SUBACK, PINGRESP and outbound PUBACK timers are independent.
final class MQTTClient: NSObject, ObservableObject {
    enum Status: Equatable {
        case idle, connecting, connected, error(String), closed(String)
        var text: String {
            switch self {
            case .idle: return "未连接"
            case .connecting: return "连接中…"
            case .connected: return "已连接并订阅"
            case .error(let s): return "连接错误：\(s)"
            case .closed(let s): return s
            }
        }
    }
    enum PublishEvent {
        case acknowledged(correlationID: String, packetId: UInt16, at: Date)
        case timedOut(correlationID: String, packetId: UInt16)
        case disconnected(correlationID: String, packetId: UInt16)
    }
    struct Configuration {
        let address: String
        let topics: [String]
        let username: String
        let password: String
        let clientId: String
        let tlsCertificates: [Data]
        init(address: String, topics: [String], username: String, password: String, clientId: String,
             tlsCertificates: [Data] = []) {
            self.address = address; self.topics = topics; self.username = username; self.password = password; self.clientId = clientId
            self.tlsCertificates = tlsCertificates
        }
        // Preserve the manual legacy single-filter entry point.
        init(address: String, topic: String, username: String, password: String, clientId: String,
             tlsCertificates: [Data] = []) {
            self.init(address: address, topics: [topic], username: username, password: password, clientId: clientId,
                      tlsCertificates: tlsCertificates)
        }
    }
    private struct Endpoint { let url: URL; let configuration: Configuration }
    @Published private(set) var status: Status = .idle
    @Published private(set) var phase = ""
    var onPayload: ((Data, String) -> Void)?
    var onPublication: ((MQTTWire.Publication) -> Void)?
    var onPublishEvent: ((PublishEvent) -> Void)?
    var onDisconnect: ((String) -> Void)?
    var onError: ((String) -> Void)?
    var onDiagnostic: ((String) -> Void)?

    private var webSocket: URLSessionWebSocketTask?
    private var session: URLSession?
    private var tcp: NWConnection?
    private var receiveBuffer = Data()
    private var keepaliveTimer: Timer?
    private var connectionTimer: Timer?
    private var subscriptionTimers: [UInt16: Timer] = [:]
    private var publishTimers: [UInt16: Timer] = [:]
    private var pingResponseTimer: Timer?
    private var awaitingPingResponse = false
    private var awaitingConnack = false
    private var endpoint: Endpoint?
    private var generation = UUID()
    private var inFlight = MQTTInFlight()

    func connect(_ configuration: Configuration) {
        close(notify: false)
        do {
            try MQTTWire.validateAddress(configuration.address, allowedSchemes: ["wss", "mqtts"])
            guard !configuration.topics.isEmpty, Set(configuration.topics).count == configuration.topics.count else { throw MQTTError.invalidTopic }
            _ = try MQTTWire.connect(clientId: configuration.clientId, username: configuration.username, password: configuration.password)
            for topic in configuration.topics { _ = try MQTTWire.subscribe(topic: topic, packetId: 1) }
        } catch { fail(error.localizedDescription); return }
        guard let url = URL(string: configuration.address) else { fail("Broker URL 格式错误"); return }
        endpoint = Endpoint(url: url, configuration: configuration)
        status = .connecting
        let stage = url.scheme?.lowercased() == "wss" ? "WSS/TLS 握手" : "TCP/TLS 握手"
        phase = stage
        armConnectionDeadline(stage, seconds: 15)
        if url.scheme?.lowercased() == "wss" { connectWebSocket() } else { connectMQTTS() }
    }

    /// No automatic retransmission. The correlation ID is the business requestId,
    /// while packetId is allocated from the same pool as subscription packet IDs.
    @discardableResult
    func publishQoS1(topic: String, payload: Data, correlationID: String) throws -> UInt16 {
        guard status == .connected, webSocket != nil || tcp != nil else { throw MQTTError.notConnected }
        let id = try inFlight.reservePublish(correlationID: correlationID)
        let packet: Data
        do { packet = try MQTTWire.outboundPublish(topic: topic, payload: payload, packetId: id) }
        catch { _ = inFlight.acknowledgePublish(id); throw error }
        let identity = generation
        publishTimers[id] = timer(seconds: 8, identity: identity) { [weak self] in
            guard let self, let pending = self.inFlight.markPublishTimedOut(id) else { return }
            self.publishTimers.removeValue(forKey: id)
            // Keep the pending ID reserved: a late PUBACK still matches this request.
            self.onPublishEvent?(.timedOut(correlationID: pending.correlationID, packetId: id))
        }
        send(packet, identity: identity)
        return id
    }

    func close() { close(notify: true) }
    private func close(notify: Bool) {
        let wasActive = endpoint != nil || webSocket != nil || tcp != nil
        // Rotate before cancellation and callbacks, including timer completions.
        generation = UUID()
        keepaliveTimer?.invalidate(); keepaliveTimer = nil
        connectionTimer?.invalidate(); connectionTimer = nil
        pingResponseTimer?.invalidate(); pingResponseTimer = nil
        subscriptionTimers.values.forEach { $0.invalidate() }; subscriptionTimers.removeAll()
        publishTimers.values.forEach { $0.invalidate() }; publishTimers.removeAll()
        let oldSocket = webSocket, oldSession = session, oldTCP = tcp
        webSocket = nil; session = nil; tcp = nil
        oldSocket?.cancel(with: .normalClosure, reason: nil)
        oldSession?.invalidateAndCancel()
        oldTCP?.stateUpdateHandler = nil
        oldTCP?.cancel()
        endpoint = nil
        awaitingConnack = false; awaitingPingResponse = false
        receiveBuffer.removeAll()
        let pending = Array(inFlight.publishes.values)
        inFlight = MQTTInFlight()
        for item in pending { onPublishEvent?(.disconnected(correlationID: item.correlationID, packetId: item.packetId)) }
        if wasActive { onDisconnect?("连接已断开；未确认查询保留，不自动重发") }
        if notify { status = .closed("已断开"); phase = "手动断开；屏幕保留最后一条状态和查询证据" }
    }

    private func timer(seconds: TimeInterval, identity: UUID, action: @escaping () -> Void) -> Timer {
        Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            guard self?.generation == identity else { return }
            action()
        }
    }
    private func armConnectionDeadline(_ stage: String, seconds: TimeInterval = 12) {
        connectionTimer?.invalidate()
        phase = stage
        connectionTimer = timer(seconds: seconds, identity: generation) { [weak self] in self?.fail("\(stage)超时（\(Int(seconds)) 秒）") }
    }

    private func connectWebSocket() {
        guard let e = endpoint else { return }
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 15
        let s = URLSession(configuration: configuration, delegate: self, delegateQueue: OperationQueue.main)
        session = s
        let task = s.webSocketTask(with: e.url, protocols: ["mqtt"])
        task.maximumMessageSize = MQTTWire.maximumBodyLength + 5
        webSocket = task
        task.resume()
    }
    private func connectMQTTS() {
        guard let e = endpoint, let hostString = e.url.host,
              let portValue = UInt16(exactly: e.url.port ?? 8883), portValue != 0,
              let port = NWEndpoint.Port(rawValue: portValue) else { fail("mqtts 主机或端口无效"); return }
        let tlsOptions = NWProtocolTLS.Options()
        let anchors = e.configuration.tlsCertificates
        if !anchors.isEmpty {
            sec_protocol_options_set_verify_block(tlsOptions.securityProtocolOptions, { _, secTrust, complete in
                let trust = sec_trust_copy_ref(secTrust).takeRetainedValue()
                complete(MQTLCertificate.evaluate(trust: trust, anchorsDER: anchors))
            }, DispatchQueue.global(qos: .userInitiated))
        }
        let parameters = NWParameters(tls: tlsOptions, tcp: NWProtocolTCP.Options())
        let c = NWConnection(host: NWEndpoint.Host(hostString), port: port, using: parameters)
        let identity = generation
        tcp = c
        c.stateUpdateHandler = { [weak self, weak c] state in
            DispatchQueue.main.async {
                guard let self, let c, self.generation == identity, self.tcp === c else { return }
                switch state {
                case .ready: self.sendConnect(identity: identity)
                case .waiting(let error): self.phase = "等待网络/TLS：\(error.localizedDescription)（15 秒连接期限）"
                case .failed(let error): self.fail("TLS/MQTT 连接失败：\(error.localizedDescription)")
                case .cancelled: self.brokerClosed("连接已断开")
                default: break
                }
            }
        }
        c.start(queue: .main)
        receiveTCP(identity: identity)
    }
    private func receiveTCP(identity: UUID) {
        guard generation == identity, let connection = tcp else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self, weak connection] data, _, isComplete, error in
            DispatchQueue.main.async {
                guard let self, let connection, self.generation == identity, self.tcp === connection else { return }
                if let data, !data.isEmpty { self.receiveBuffer.append(data); self.consumePackets(identity: identity) }
                guard self.generation == identity, self.tcp === connection else { return }
                if let error { self.fail("MQTT 接收失败：\(error.localizedDescription)") }
                else if isComplete { self.brokerClosed("Broker 已断开") }
                else { self.receiveTCP(identity: identity) }
            }
        }
    }
    private func sendConnect(identity: UUID) {
        guard generation == identity, let e = endpoint else { return }
        do {
            let config = e.configuration
            let packet = try MQTTWire.connect(clientId: config.clientId, username: config.username, password: config.password)
            awaitingConnack = true
            armConnectionDeadline("等待 MQTT CONNACK")
            send(packet, identity: identity)
        } catch { fail(error.localizedDescription) }
    }
    private func send(_ data: Data, identity: UUID) {
        guard generation == identity else { return }
        if let ws = webSocket {
            ws.send(.data(data)) { [weak self, weak ws] error in
                guard let error else { return }
                DispatchQueue.main.async {
                    guard let self, let ws, self.generation == identity, self.webSocket === ws else { return }
                    self.fail("WebSocket 发送失败：\(error.localizedDescription)")
                }
            }
            return
        }
        guard let connection = tcp else { return }
        connection.send(content: data, completion: .contentProcessed { [weak self, weak connection] error in
            guard let error else { return }
            DispatchQueue.main.async {
                guard let self, let connection, self.generation == identity, self.tcp === connection else { return }
                self.fail("TLS 发送失败：\(error.localizedDescription)")
            }
        })
    }
    private func receiveWebSocket(identity: UUID) {
        guard generation == identity, let ws = webSocket else { return }
        ws.receive { [weak self, weak ws] result in
            DispatchQueue.main.async {
                guard let self, let ws, self.generation == identity, self.webSocket === ws else { return }
                switch result {
                case .failure(let error): self.fail("WebSocket 接收失败：\(error.localizedDescription)")
                case .success(let message):
                    switch message {
                    case .data(let data): self.receiveBuffer.append(data); self.consumePackets(identity: identity)
                    case .string: self.fail("Broker 返回文本而非 MQTT 二进制")
                    @unknown default: self.fail("未知 WebSocket 消息")
                    }
                    if self.generation == identity, self.webSocket === ws { self.receiveWebSocket(identity: identity) }
                }
            }
        }
    }
    private func consumePackets(identity: UUID) {
        do {
            while generation == identity, let packet = try MQTTWire.nextPacket(from: &receiveBuffer) { try handle(packet, identity: identity) }
        } catch { if generation == identity { fail(error.localizedDescription) } }
    }
    private func handle(_ packet: MQTTWire.Packet, identity: UUID) throws {
        guard generation == identity else { return }
        switch packet.type {
        case 2:
            guard awaitingConnack, packet.flags == 0, packet.body.count == 2, packet.body[0] == 0 else { throw MQTTError.malformed }
            guard packet.body[1] == 0 else { throw MQTTError.brokerRejected(packet.body[1]) }
            awaitingConnack = false
            connectionTimer?.invalidate(); connectionTimer = nil
            guard let topics = endpoint?.configuration.topics else { return }
            for topic in topics {
                let id = try inFlight.reserveSubscription(topic: topic)
                subscriptionTimers[id] = timer(seconds: 12, identity: identity) { [weak self] in self?.fail("订阅 SUBACK 超时（12 秒）") }
                send(try MQTTWire.subscribe(topic: topic, packetId: id), identity: identity)
            }
            phase = "等待 \(topics.count) 个明确订阅的 SUBACK"
        case 3:
            guard !awaitingConnack, !inFlight.subscriptions.isEmpty || status == .connected else { throw MQTTError.malformed }
            let publication = try MQTTWire.publish(packet)
            if let id = publication.packetId { send(MQTTWire.puback(packetId: id), identity: identity) }
            guard endpoint?.configuration.topics.contains(where: { MQTTWire.topicMatches(filter: $0, topic: publication.topic) }) == true else { onDiagnostic?("收到未订阅 Topic 的消息，已忽略"); return }
            if let onPublication { onPublication(publication) } else { onPayload?(publication.payload, publication.topic) }
        case 4:
            let id = try MQTTWire.acknowledgement(packet, type: 4)
            // A PUBACK can only resolve the outbound publication table, never a subscription.
            guard let pending = inFlight.acknowledgePublish(id) else { onDiagnostic?("忽略未匹配的 PUBACK \(id)"); return }
            publishTimers.removeValue(forKey: id)?.invalidate()
            onPublishEvent?(.acknowledged(correlationID: pending.correlationID, packetId: id, at: Date()))
        case 9:
            guard packet.flags == 0, packet.body.count == 3 else { throw MQTTError.malformed }
            let id = UInt16(packet.body[0]) << 8 | UInt16(packet.body[1])
            guard id != 0, inFlight.subscriptions[id] != nil else { throw MQTTError.malformed }
            guard packet.body[2] != 0x80 else { throw MQTTError.subscribeRejected }
            guard packet.body[2] <= 1 else { throw MQTTError.malformed }
            _ = inFlight.acknowledgeSubscription(id)
            subscriptionTimers.removeValue(forKey: id)?.invalidate()
            if inFlight.subscriptions.isEmpty {
                status = .connected
                phase = "全部订阅已确认；等待状态与查询回执"
                keepaliveTimer?.invalidate()
                keepaliveTimer = Timer.scheduledTimer(withTimeInterval: 25, repeats: true) { [weak self] _ in
                    guard self?.generation == identity else { return }; self?.sendPing(identity: identity)
                }
            }
        case 13:
            guard status == .connected, packet.flags == 0, packet.body.isEmpty else { throw MQTTError.malformed }
            if awaitingPingResponse {
                awaitingPingResponse = false
                pingResponseTimer?.invalidate(); pingResponseTimer = nil
                phase = "订阅有效；最近心跳已响应"
            }
        default: throw MQTTError.malformed
        }
    }
    private func sendPing(identity: UUID) {
        guard generation == identity, status == .connected, !awaitingPingResponse else { return }
        awaitingPingResponse = true
        pingResponseTimer = timer(seconds: 12, identity: identity) { [weak self] in self?.fail("心跳 PINGRESP 超时（12 秒）") }
        send(MQTTWire.ping(), identity: identity)
    }
    private func brokerClosed(_ message: String) { close(notify: false); phase = "保留最后一条状态和查询证据；不重发查询"; status = .closed(message) }
    private func fail(_ message: String) { close(notify: false); phase = "连接已结束；检查地址、TLS、账号和 Topic 后重连"; status = .error(message); onError?(message) }
}

extension MQTTClient: URLSessionWebSocketDelegate {
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if self.session !== session {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        let anchors = endpoint?.configuration.tlsCertificates ?? []
        guard !anchors.isEmpty else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              MQTLCertificate.evaluate(trust: trust, anchorsDER: anchors) else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol negotiatedProtocol: String?) {
        guard self.session === session, self.webSocket === webSocketTask else { return }
        let identity = generation
        guard negotiatedProtocol == "mqtt" else { fail("Broker 未协商 mqtt WebSocket 子协议"); return }
        sendConnect(identity: identity)
        if generation == identity, self.webSocket === webSocketTask { receiveWebSocket(identity: identity) }
    }
    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        guard self.session === session, self.webSocket === webSocketTask else { return }
        brokerClosed("WebSocket 已断开（\(closeCode.rawValue)）")
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard self.session === session, task === webSocket, let error else { return }
        fail("WebSocket 连接失败：\(error.localizedDescription)")
    }
}

enum MQTTError: LocalizedError {
    case malformed, invalidRemainingLength, packetTooLarge, invalidString, invalidTopic, brokerRejected(UInt8), subscribeRejected, notConnected, packetIdentifiersExhausted, invalidAddress
    var errorDescription: String? {
        switch self {
        case .malformed: return "MQTT 包格式或连接阶段错误"
        case .invalidRemainingLength: return "MQTT 剩余长度异常"
        case .packetTooLarge: return "MQTT 包超过 8 MiB 上限"
        case .invalidString: return "MQTT 字段须为有效 UTF-8，长度最多 65535 字节"
        case .invalidTopic: return "Topic 为空或通配符位置错误（+ 占一个层级，# 须在末尾独占层级）"
        case .brokerRejected(let code):
            let reasons: [UInt8: String] = [1: "协议版本不支持", 2: "Client ID 被拒绝", 3: "服务不可用", 4: "用户名或密码错误", 5: "账号无连接权限"]
            return "CONNACK \(code)：\(reasons[code] ?? "未知返回码")"
        case .subscribeRejected: return "订阅被 broker 拒绝；请检查 Topic ACL"
        case .notConnected: return "请先连接并等待全部订阅确认"
        case .packetIdentifiersExhausted: return "MQTT packet ID 已占满；等待确认或重新连接"
        case .invalidAddress: return "Broker URL 须为支持的主机与端口；禁内嵌账号和片段，只有 wss 可含路径与查询"
        }
    }
}

/// Production pending tables and ID allocator, also exercised by offline Mac tests.
struct MQTTInFlight {
    struct PendingPublish: Equatable { let packetId: UInt16; let correlationID: String; var timedOut = false }
    private var nextID: UInt16 = 1
    private(set) var subscriptions: [UInt16: String] = [:]
    private(set) var publishes: [UInt16: PendingPublish] = [:]
    mutating func reserveSubscription(topic: String) throws -> UInt16 {
        let id = try allocate(); subscriptions[id] = topic; return id
    }
    mutating func reservePublish(correlationID: String) throws -> UInt16 {
        let id = try allocate(); publishes[id] = PendingPublish(packetId: id, correlationID: correlationID); return id
    }
    mutating func acknowledgeSubscription(_ id: UInt16) -> String? { subscriptions.removeValue(forKey: id) }
    mutating func acknowledgePublish(_ id: UInt16) -> PendingPublish? { publishes.removeValue(forKey: id) }
    mutating func markPublishTimedOut(_ id: UInt16) -> PendingPublish? {
        guard var pending = publishes[id], !pending.timedOut else { return nil }
        pending.timedOut = true; publishes[id] = pending; return pending
    }
    private mutating func allocate() throws -> UInt16 {
        for _ in 0..<65535 {
            let candidate = nextID
            nextID = nextID == UInt16.max ? 1 : nextID + 1
            if subscriptions[candidate] == nil, publishes[candidate] == nil { return candidate }
        }
        throw MQTTError.packetIdentifiersExhausted
    }
}

enum MQTTWire {
    static let maximumBodyLength = 8 * 1024 * 1024
    static func displayAddress(_ value: String) -> String {
        guard var components = URLComponents(string: value) else { return "地址格式错误" }
        components.user = nil; components.password = nil; components.query = nil; components.fragment = nil
        return components.string ?? "地址格式错误"
    }
    static func validateAddress(_ value: String, allowedSchemes: Set<String>) throws {
        guard !value.isEmpty, !value.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }), !value.contains("\\"),
              let components = URLComponents(string: value), let scheme = components.scheme?.lowercased(), allowedSchemes.contains(scheme),
              let host = components.host, !host.isEmpty, !host.contains("+"), !host.contains("#"), components.url != nil,
              components.user == nil, components.password == nil, components.fragment == nil else { throw MQTTError.invalidAddress }
        if let port = components.port, !(1...65535).contains(port) { throw MQTTError.invalidAddress }
        if scheme != "wss", !(components.path.isEmpty || components.path == "/") || components.query != nil { throw MQTTError.invalidAddress }
    }
    struct Packet { let type: UInt8; let flags: UInt8; let body: Data }
    struct Publication {
        let topic: String
        let payload: Data
        let packetId: UInt16?
        let retained: Bool
        let duplicate: Bool
    }
    static func connect(clientId: String, username: String, password: String) throws -> Data {
        let hasPassword = !password.isEmpty
        let hasUser = !username.isEmpty || hasPassword
        guard !clientId.isEmpty else { throw MQTTError.invalidString }
        var flags: UInt8 = 0x02
        if hasUser { flags |= 0x80 }
        if hasPassword { flags |= 0x40 }
        var body = Data([0, 4]) + Data("MQTT".utf8) + Data([4, flags, 0, 60])
        body += try string(clientId)
        if hasUser { body += try string(username) }
        if hasPassword { body += try string(password, allowsNull: true) }
        return packet(header: 0x10, body: body)
    }
    static func subscribe(topic: String, packetId: UInt16) throws -> Data {
        guard !topic.isEmpty, packetId != 0 else { throw MQTTError.invalidTopic }
        let levels = topic.split(separator: "/", omittingEmptySubsequences: false)
        for (index, level) in levels.enumerated() {
            if level.contains("#"), !(level == "#" && index == levels.count - 1) { throw MQTTError.invalidTopic }
            if level.contains("+"), level != "+" { throw MQTTError.invalidTopic }
        }
        let body = Data([UInt8(packetId >> 8), UInt8(packetId & 255)]) + (try string(topic)) + Data([1])
        return packet(header: 0x82, body: body)
    }
    static func outboundPublish(topic: String, payload: Data, packetId: UInt16) throws -> Data {
        guard packetId != 0, !topic.isEmpty, !topic.contains("+"), !topic.contains("#") else { throw MQTTError.invalidTopic }
        let body = (try string(topic)) + Data([UInt8(packetId >> 8), UInt8(packetId & 255)]) + payload
        guard body.count <= maximumBodyLength else { throw MQTTError.packetTooLarge }
        return packet(header: 0x32, body: body) // QoS 1, DUP=false, RETAIN=false.
    }
    static func acknowledgement(_ packet: Packet, type: UInt8) throws -> UInt16 {
        guard packet.type == type, packet.flags == 0, packet.body.count == 2 else { throw MQTTError.malformed }
        let id = UInt16(packet.body[packet.body.startIndex]) << 8 | UInt16(packet.body[packet.body.startIndex + 1])
        guard id != 0 else { throw MQTTError.malformed }
        return id
    }
    static func puback(packetId: UInt16) -> Data { Data([0x40, 2, UInt8(packetId >> 8), UInt8(packetId & 255)]) }
    static func ping() -> Data { Data([0xC0, 0]) }
    static func disconnect() -> Data { Data([0xE0, 0]) }

    private static func string(_ value: String, allowsNull: Bool = false) throws -> Data {
        let bytes = Data(value.utf8)
        guard bytes.count <= 65535, allowsNull || validString(value) else { throw MQTTError.invalidString }
        return Data([UInt8(bytes.count >> 8), UInt8(bytes.count & 255)]) + bytes
    }
    static func validString(_ value: String) -> Bool {
        !value.unicodeScalars.contains { scalar in
            let n = scalar.value
            return n == 0 || (0xFDD0...0xFDEF).contains(n) || n & 0xFFFF == 0xFFFE || n & 0xFFFF == 0xFFFF
        }
    }
    static func topicMatches(filter: String, topic: String) -> Bool {
        if topic.hasPrefix("$"), filter.hasPrefix("#") || filter.hasPrefix("+") { return false }
        let wanted = filter.split(separator: "/", omittingEmptySubsequences: false)
        let actual = topic.split(separator: "/", omittingEmptySubsequences: false)
        for (index, level) in wanted.enumerated() {
            if level == "#" { return true }
            guard index < actual.count, level == "+" || level == actual[index] else { return false }
        }
        return wanted.count == actual.count
    }
    private static func packet(header: UInt8, body: Data) -> Data { Data([header]) + remaining(body.count) + body }
    private static func remaining(_ value: Int) -> Data {
        var n = value, out = Data()
        repeat {
            var digit = UInt8(n % 128); n /= 128
            if n > 0 { digit |= 128 }; out.append(digit)
        } while n > 0
        return out
    }
    static func nextPacket(from buffer: inout Data) throws -> Packet? {
        guard buffer.count >= 2 else { return nil }
        let start = buffer.startIndex, header = buffer[buffer.startIndex]
        guard (1...14).contains(header >> 4) else { throw MQTTError.malformed }
        var index = 1, multiplier = 1, length = 0
        while true {
            guard index < buffer.count else { return nil }
            let digit = buffer[start + index]
            length += Int(digit & 127) * multiplier; index += 1
            if digit & 128 == 0 {
                guard index == 2 || digit != 0 else { throw MQTTError.invalidRemainingLength }; break
            }
            guard index <= 4 else { throw MQTTError.invalidRemainingLength }
            multiplier *= 128
        }
        guard length <= maximumBodyLength else { throw MQTTError.packetTooLarge }
        guard buffer.count >= index + length else { return nil }
        let body = Data(buffer[(start + index)..<(start + index + length)])
        buffer.removeFirst(index + length)
        return Packet(type: header >> 4, flags: header & 15, body: body)
    }
    static func publish(_ packet: Packet) throws -> Publication {
        let bytes = [UInt8](packet.body)
        guard packet.type == 3, bytes.count >= 2 else { throw MQTTError.malformed }
        let topicLength = Int(bytes[0]) * 256 + Int(bytes[1])
        guard topicLength > 0, bytes.count >= 2 + topicLength,
              let topic = String(bytes: bytes[2..<(2 + topicLength)], encoding: .utf8), validString(topic), !topic.contains("#"), !topic.contains("+") else { throw MQTTError.malformed }
        var index = 2 + topicLength
        let qos = (packet.flags >> 1) & 3
        guard qos <= 1, qos != 0 || packet.flags & 8 == 0 else { throw MQTTError.malformed }
        var packetId: UInt16?
        if qos == 1 {
            guard bytes.count >= index + 2 else { throw MQTTError.malformed }
            let id = UInt16(bytes[index]) << 8 | UInt16(bytes[index + 1])
            guard id != 0 else { throw MQTTError.malformed }
            packetId = id; index += 2
        }
        return Publication(topic: topic, payload: Data(bytes[index...]), packetId: packetId, retained: packet.flags & 1 != 0, duplicate: packet.flags & 8 != 0)
    }
}
