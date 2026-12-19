import Foundation
@preconcurrency import Network
import Darwin
#if canImport(UIKit)
import UIKit
#endif

/// Foreground-only phone server; one explicitly configured IPv4 peer, no discovery or automatic controls.
@MainActor
public final class LocalHeadUnitLink {
    public enum Channel: String, Sendable { case tcp, udp }
    public struct Context: Sendable, Equatable {
        public let channel: Channel
        /// Actual accepted numeric IP and source port. Keep this out of ordinary UI/logs.
        public let sourcePeer: String
        public let runID: UUID
        public let connectionID: UUID
        public let configuredVehicleId: String
        /// Pass this as the aggregator's actual topic/context, never a shared synthetic "LAN" topic.
        public var aggregationKey: String {
            "local/\(runID.uuidString)/\(channel.rawValue)/\(connectionID.uuidString)/\(sourcePeer)"
        }
    }
    public struct Status: Sendable {
        public let running: Bool
        public let tcpListening: Bool
        public let tcpConnected: Bool
        public let udpListening: Bool
        /// Fixed code only: no host, vehicle ID, raw payload or OS error descriptions.
        public let code: String
    }
    public struct Configuration: Sendable {
        public let vehicleId: String
        public let headUnitHost: String
        public let tcpPort: UInt16
        public let phoneUDPPort: UInt16
        public let headUnitUDPPort: UInt16
        public let idleTimeout: TimeInterval
        public let frameTimeout: TimeInterval
        public let messageTimeout: TimeInterval
        public init(vehicleId: String, headUnitHost: String, tcpPort: UInt16 = 5366,
                    phoneUDPPort: UInt16 = 19321, headUnitUDPPort: UInt16 = 19323,
                    idleTimeout: TimeInterval = 30, frameTimeout: TimeInterval = 3,
                    messageTimeout: TimeInterval = 30) throws {
            let host = headUnitHost.trimmingCharacters(in: .whitespacesAndNewlines)
            guard LocalTCPFrames.validVehicleId(vehicleId) else {
                throw LinkError("LOCAL_INVALID_VEHICLE_ID")
            }
            guard !host.isEmpty, host.count <= 253,
                  host.range(of: "^[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?$", options: .regularExpression) != nil,
                  host != "0.0.0.0", host != "255.255.255.255" else { throw LinkError("LOCAL_EXPLICIT_HEAD_UNIT_HOST_REQUIRED") }
            guard tcpPort > 0, phoneUDPPort > 0, headUnitUDPPort > 0,
                  [idleTimeout, frameTimeout, messageTimeout].allSatisfy({ $0.isFinite && $0 >= 0.1 && $0 <= 120 }) else {
                throw LinkError("LOCAL_INVALID_PORT_OR_TIMING")
            }
            self.vehicleId = vehicleId; self.headUnitHost = host; self.tcpPort = tcpPort
            self.phoneUDPPort = phoneUDPPort; self.headUnitUDPPort = headUnitUDPPort
            self.idleTimeout = idleTimeout; self.frameTimeout = frameTimeout; self.messageTimeout = messageTimeout
        }
    }
    public struct LinkError: Error, LocalizedError, Sendable {
        public let code: String
        fileprivate init(_ code: String) { self.code = code }
        public var errorDescription: String? { code }
    }
    public var onPayload: (@MainActor (Data, Context) -> Void)?
    public var onStatus: (@MainActor (Status) -> Void)?
    /// Means only UDP handed to the local stack, never receipt/authentication/business success.
    public var onQuerySubmitted: (@MainActor () -> Void)?
    public var onCommandSubmitted: (@MainActor (String) -> Void)?
    private let configuration: Configuration
    private var engine: Engine?
    private var runID: UUID?
    #if canImport(UIKit)
    private var backgroundObserver: NSObjectProtocol?
    #endif

    public init(configuration: Configuration) { self.configuration = configuration }
    public func start() {
        stop()
        let id = UUID(); runID = id
        let fresh = Engine(configuration: configuration, runID: id) { [weak self] event in
            Task { @MainActor [weak self] in
                guard let self, self.runID == id else { return }
                switch event {
                case .payload(let payload, let context): self.onPayload?(payload, context)
                case .status(let status): self.onStatus?(status)
                case .querySubmitted: self.onQuerySubmitted?()
                case .commandSubmitted(let text): self.onCommandSubmitted?(text)
                }
            }
        }
        engine = fresh
        #if canImport(UIKit)
        backgroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
                                                                    object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.applicationDidEnterBackground() }
        }
        #endif
        fresh.start()
    }
    public func requestSnapshot() {
        guard let engine else {
            onStatus?(Status(running: false, tcpListening: false, tcpConnected: false, udpListening: false, code: "LOCAL_STOPPED")); return
        }
        engine.requestSnapshot()
    }
    /// Android-compatible LAN text command: `<vehicleId>联动=<command>`.
    /// This reports only local UDP submission; no receipt or physical outcome is implied.
    public func sendCommand(_ command: String) {
        guard let engine else {
            onStatus?(Status(running: false, tcpListening: false, tcpConnected: false, udpListening: false, code: "LOCAL_STOPPED")); return
        }
        engine.sendCommand(command)
    }
    public func stop() {
        runID = nil; engine?.cancel(); engine = nil
        #if canImport(UIKit)
        if let observer = backgroundObserver { NotificationCenter.default.removeObserver(observer) }
        backgroundObserver = nil
        #endif
        onStatus?(Status(running: false, tcpListening: false, tcpConnected: false, udpListening: false, code: "LOCAL_STOPPED"))
    }
    public func applicationDidEnterBackground() { stop() }
    deinit {
        engine?.cancel()
        #if canImport(UIKit)
        if let observer = backgroundObserver { NotificationCenter.default.removeObserver(observer) }
        #endif
    }

    private enum Event: Sendable {
        case payload(Data, Context), status(Status), querySubmitted
        case commandSubmitted(String)
    }
    /// All network state is queue-confined; only the cancellation registry is protected by a lock.
    private final class Engine: @unchecked Sendable {
        private final class TCPPeer {
            let connection: NWConnection
            let id = UUID()
            let source: String
            var decoder = LocalTCPFrames.Decoder()
            var receiver = LocalTCPFrames.Receiver()
            var lastRead = ProcessInfo.processInfo.systemUptime
            var writeStarted: TimeInterval?
            let cancellationID: UUID
            init(_ connection: NWConnection, source: String, cancellationID: UUID) {
                self.connection = connection; self.source = source; self.cancellationID = cancellationID
            }
        }
        private final class UDPPeer {
            let connection: NWConnection
            let id = UUID()
            let source: String
            let cancellationID: UUID
            var lastRead = ProcessInfo.processInfo.systemUptime
            init(_ connection: NWConnection, source: String, cancellationID: UUID) {
                self.connection = connection; self.source = source; self.cancellationID = cancellationID
            }
        }
        private let queue = DispatchQueue(label: "VehicleBridge.local-head-unit", qos: .utility)
        private let cancelLock = NSLock()
        private var cancelled = false
        private var cancellationActions: [UUID: () -> Void] = [:]
        private let configuration: Configuration
        private let runID: UUID
        private let event: @Sendable (Event) -> Void
        private var pinnedIP: String?
        private var pinnedAddress: IPv4Address?
        private var tcpListener: NWListener?, udpListener: NWListener?
        private var tcp: TCPPeer?, udp: UDPPeer?
        private var tcpReady = false, udpReady = false
        private var timer: DispatchSourceTimer?
        private var query: NWConnection?
        private var queryCancellationID: UUID?
        private var queryStarted: TimeInterval?
        init(configuration: Configuration, runID: UUID, event: @escaping @Sendable (Event) -> Void) {
            self.configuration = configuration; self.runID = runID; self.event = event
        }
        private var isCancelled: Bool { cancelLock.lock(); defer { cancelLock.unlock() }; return cancelled }
        private func register(_ action: @escaping () -> Void) -> UUID {
            let id = UUID()
            cancelLock.lock()
            if cancelled { cancelLock.unlock(); action() } else { cancellationActions[id] = action; cancelLock.unlock() }
            return id
        }
        private func unregister(_ id: UUID) {
            cancelLock.lock(); cancellationActions.removeValue(forKey: id); cancelLock.unlock()
        }
        func cancel() {
            cancelLock.lock()
            if cancelled { cancelLock.unlock(); return }
            cancelled = true; let actions = Array(cancellationActions.values); cancellationActions.removeAll(); cancelLock.unlock()
            // Network cancel is thread safe and nonblocking, even if the serial queue is resolving a hostname.
            for action in actions { action() }
            queue.async { [self] in
                tcp?.decoder.reset(); tcp?.receiver.reset(); tcp = nil; udp = nil; query = nil
                timer = nil; tcpListener = nil; udpListener = nil; pinnedIP = nil; pinnedAddress = nil
            }
        }
        func start() { queue.async { [self] in startOnQueue() } }
        private func startOnQueue() {
            guard !isCancelled else { return }
            status("LOCAL_RESOLVING_EXPLICIT_PEER")
            do {
                let resolved = try resolveIPv4(configuration.headUnitHost)
                guard !isCancelled else { return }
                pinnedIP = resolved; pinnedAddress = IPv4Address(resolved)
                let tcpParameters = NWParameters.tcp
                tcpParameters.allowLocalEndpointReuse = false
                let tcpServer = try NWListener(using: tcpParameters, on: NWEndpoint.Port(rawValue: configuration.tcpPort)!)
                _ = register { tcpServer.cancel() }; tcpListener = tcpServer
                tcpServer.newConnectionHandler = { [weak self] connection in self?.acceptTCP(connection) }
                tcpServer.stateUpdateHandler = { [weak self] state in
                    guard let self, !self.isCancelled else { return }
                    switch state {
                    case .ready: self.tcpReady = true; self.status("LOCAL_TCP_LISTENING_UNAUTHENTICATED")
                    case .failed: self.fail("LOCAL_TCP_LISTENER_FAILED")
                    default: break
                    }
                }
                let udpParameters = NWParameters.udp
                udpParameters.allowLocalEndpointReuse = false
                let udpServer = try NWListener(using: udpParameters, on: NWEndpoint.Port(rawValue: configuration.phoneUDPPort)!)
                _ = register { udpServer.cancel() }; udpListener = udpServer
                udpServer.newConnectionHandler = { [weak self] connection in self?.acceptUDP(connection) }
                udpServer.stateUpdateHandler = { [weak self] state in
                    guard let self, !self.isCancelled else { return }
                    switch state {
                    case .ready: self.udpReady = true; self.status("LOCAL_UDP_LISTENING_UNAUTHENTICATED")
                    case .failed: self.fail("LOCAL_UDP_LISTENER_FAILED")
                    default: break
                    }
                }
                let clock = DispatchSource.makeTimerSource(queue: queue)
                _ = register { clock.cancel() }; timer = clock
                clock.schedule(deadline: .now() + .milliseconds(100), repeating: .milliseconds(100))
                clock.setEventHandler { [weak self] in self?.checkDeadlines() }; clock.resume()
                tcpServer.start(queue: queue); udpServer.start(queue: queue)
            } catch { fail("LOCAL_START_FAILED") }
        }
        private func peerSource(_ connection: NWConnection, udpOnly: Bool = false) -> String? {
            guard let pinnedIP, let pinnedAddress,
                  case .hostPort(let host, let port) = connection.endpoint,
                  case .ipv4(let address) = host, address == pinnedAddress,
                  !udpOnly || port.rawValue == configuration.headUnitUDPPort else { return nil }
            return "\(pinnedIP):\(port.rawValue)"
        }
        private func acceptTCP(_ connection: NWConnection) {
            guard !isCancelled, tcp == nil, let source = peerSource(connection) else { connection.cancel(); return }
            let id = register { connection.cancel() }
            let peer = TCPPeer(connection, source: source, cancellationID: id); tcp = peer
            connection.stateUpdateHandler = { [weak self, weak peer] state in
                guard let self, let peer, self.tcp === peer, !self.isCancelled else { return }
                switch state {
                case .ready: self.status("LOCAL_TCP_CONNECTED_UNAUTHENTICATED"); self.readTCP(peer)
                case .failed: self.closeTCP(peer, "TCP_IO_FAILED")
                case .cancelled: self.closeTCP(peer, "TCP_DISCONNECTED")
                case .waiting: self.closeTCP(peer, "TCP_NOT_READY")
                default: break
                }
            }
            connection.start(queue: queue)
        }
        private func readTCP(_ peer: TCPPeer) {
            guard !isCancelled, tcp === peer else { return }
            peer.connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self, weak peer] data, _, complete, error in
                guard let self, let peer, self.tcp === peer, !self.isCancelled else { return }
                if error != nil { self.closeTCP(peer, "TCP_IO_FAILED"); return }
                do {
                    var frames: [LocalTCPFrames.Frame] = []
                    if let data, !data.isEmpty {
                        peer.lastRead = ProcessInfo.processInfo.systemUptime
                        frames = try peer.decoder.append(data)
                    }
                    self.process(frames, index: 0, peer: peer) { [weak self, weak peer] in
                        guard let self, let peer, self.tcp === peer, !self.isCancelled else { return }
                        if complete { self.closeTCP(peer, "TCP_DISCONNECTED") } else { self.readTCP(peer) }
                    }
                } catch { self.closeTCP(peer, self.frameCode(error)) }
            }
        }
        private func process(_ frames: [LocalTCPFrames.Frame], index: Int, peer: TCPPeer, completion: @escaping () -> Void) {
            guard !isCancelled, tcp === peer else { return }
            guard index < frames.count else { completion(); return }
            let frame = frames[index]
            do {
                // This phone exposes only receive/status and the exact UDP query. No outbound TCP business messages exist.
                if frame.kind == .ack || frame.kind == .nack {
                    guard frame.validControl else { throw LocalTCPFrames.Failure.badControl }
                    closeTCP(peer, "TCP_UNEXPECTED_CONTROL"); return
                }
                let result = try peer.receiver.accept(frame)
                if let payload = result.payload {
                    try LocalTCPFrames.requireUTF8(payload)
                    event(.payload(payload, context(.tcp, source: peer.source, connectionID: peer.id)))
                }
                guard let reply = result.reply else { process(frames, index: index + 1, peer: peer, completion: completion); return }
                let bytes = try LocalTCPFrames.encode(reply)
                queue.asyncAfter(deadline: .now() + LocalTCPFrames.acknowledgementDelay) { [weak self, weak peer] in
                    guard let self, let peer, self.tcp === peer, !self.isCancelled else { return }
                    peer.writeStarted = ProcessInfo.processInfo.systemUptime
                    peer.connection.send(content: bytes, completion: .contentProcessed { [weak self, weak peer] error in
                        guard let self, let peer, self.tcp === peer, !self.isCancelled else { return }
                        peer.writeStarted = nil
                        if error != nil { self.closeTCP(peer, "TCP_WRITE_FAILED"); return }
                        if let abort = result.abort { self.closeTCP(peer, abort.rawValue); return }
                        self.process(frames, index: index + 1, peer: peer, completion: completion)
                    })
                }
            } catch { closeTCP(peer, frameCode(error)) }
        }
        private func closeTCP(_ peer: TCPPeer, _ code: String) {
            guard tcp === peer else { return }
            tcp = nil; peer.decoder.reset(); peer.receiver.reset(); unregister(peer.cancellationID); peer.connection.cancel()
            if !isCancelled { status(code) }
        }
        private func acceptUDP(_ connection: NWConnection) {
            guard !isCancelled, udp == nil, let source = peerSource(connection, udpOnly: true) else { connection.cancel(); return }
            let id = register { connection.cancel() }
            let peer = UDPPeer(connection, source: source, cancellationID: id); udp = peer
            connection.stateUpdateHandler = { [weak self, weak peer] state in
                guard let self, let peer, self.udp === peer, !self.isCancelled else { return }
                switch state {
                case .ready: self.readUDP(peer)
                case .failed, .cancelled: self.closeUDP(peer)
                default: break
                }
            }
            connection.start(queue: queue)
        }
        private func readUDP(_ peer: UDPPeer) {
            guard !isCancelled, udp === peer else { return }
            peer.connection.receiveMessage { [weak self, weak peer] data, _, complete, error in
                guard let self, let peer, self.udp === peer, !self.isCancelled else { return }
                guard error == nil else { self.closeUDP(peer); self.status("LOCAL_UDP_IO_FAILED"); return }
                guard complete, let data, !data.isEmpty else { self.closeUDP(peer); self.status("LOCAL_UDP_INCOMPLETE"); return }
                guard data.count <= 60000 else { self.status("LOCAL_UDP_MESSAGE_LIMIT"); self.readUDP(peer); return }
                do {
                    try LocalTCPFrames.requireUTF8(data)
                    peer.lastRead = ProcessInfo.processInfo.systemUptime
                    self.event(.payload(data, self.context(.udp, source: peer.source, connectionID: peer.id)))
                } catch { self.status("LOCAL_INVALID_UTF8") }
                self.readUDP(peer)
            }
        }
        private func closeUDP(_ peer: UDPPeer) {
            guard udp === peer else { return }
            udp = nil; unregister(peer.cancellationID); peer.connection.cancel()
        }
        func requestSnapshot() { queue.async { [self] in queryOnQueue() } }
        func sendCommand(_ command: String) { queue.async { [self] in commandOnQueue(command) } }

        private func commandOnQueue(_ command: String) {
            guard !isCancelled, let pinnedIP else { return }
            guard udpReady, query == nil else { status("LOCAL_QUERY_NOT_READY_OR_BUSY"); return }
            let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
            let bytes: Data
            do {
                bytes = try LocalHeadUnitTextCommand.command(
                    vehicleId: configuration.vehicleId, command: trimmed)
            } catch LocalTCPFrames.Failure.messageLimit {
                status("LOCAL_UDP_MESSAGE_LIMIT"); return
            } catch {
                status("LOCAL_COMMAND_INVALID"); return
            }
            let connection = NWConnection(host: NWEndpoint.Host(pinnedIP),
                                          port: NWEndpoint.Port(rawValue: configuration.headUnitUDPPort)!, using: .udp)
            queryCancellationID = register { connection.cancel() }; query = connection
            queryStarted = ProcessInfo.processInfo.systemUptime
            connection.stateUpdateHandler = { [weak self, weak connection] state in
                guard let self, let connection, self.query === connection, !self.isCancelled else { return }
                switch state {
                case .ready:
                    connection.send(content: bytes, completion: .contentProcessed { [weak self, weak connection] error in
                        guard let self, let connection, self.query === connection, !self.isCancelled else { return }
                        self.closeQuery()
                        if error == nil {
                            self.event(.commandSubmitted(trimmed))
                            self.status("LOCAL_COMMAND_SUBMITTED_UNCONFIRMED")
                        } else {
                            self.status("LOCAL_COMMAND_SEND_FAILED")
                        }
                    })
                case .failed, .waiting: self.closeQuery(); self.status("LOCAL_COMMAND_SEND_FAILED")
                default: break
                }
            }
            connection.start(queue: queue)
        }
        private func queryOnQueue() {
            guard !isCancelled else { return }
            guard udpReady, let pinnedIP, query == nil else { status("LOCAL_QUERY_NOT_READY_OR_BUSY"); return }
            let bytes: Data
            do {
                bytes = try LocalHeadUnitTextCommand.query(vehicleId: configuration.vehicleId)
            } catch LocalTCPFrames.Failure.messageLimit {
                status("LOCAL_UDP_MESSAGE_LIMIT"); return
            } catch {
                status("LOCAL_INVALID_VEHICLE_ID"); return
            }
            guard bytes.count <= 60000 else { status("LOCAL_UDP_MESSAGE_LIMIT"); return }
            let connection = NWConnection(host: NWEndpoint.Host(pinnedIP),
                                          port: NWEndpoint.Port(rawValue: configuration.headUnitUDPPort)!, using: .udp)
            queryCancellationID = register { connection.cancel() }; query = connection
            queryStarted = ProcessInfo.processInfo.systemUptime
            connection.stateUpdateHandler = { [weak self, weak connection] state in
                guard let self, let connection, self.query === connection, !self.isCancelled else { return }
                switch state {
                case .ready:
                    connection.send(content: bytes, completion: .contentProcessed { [weak self, weak connection] error in
                        guard let self, let connection, self.query === connection, !self.isCancelled else { return }
                        self.closeQuery()
                        if error == nil { self.event(.querySubmitted); self.status("LOCAL_UDP_QUERY_SUBMITTED_UNCONFIRMED") }
                        else { self.status("LOCAL_UDP_QUERY_SEND_FAILED") }
                    })
                case .failed, .waiting: self.closeQuery(); self.status("LOCAL_UDP_QUERY_SEND_FAILED")
                default: break
                }
            }
            connection.start(queue: queue)
        }
        private func closeQuery() {
            let old = query; query = nil; queryStarted = nil
            if let id = queryCancellationID { unregister(id) }; queryCancellationID = nil; old?.cancel()
        }
        private func checkDeadlines() {
            guard !isCancelled else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if let peer = tcp {
                do {
                    try peer.decoder.checkDeadline(now: now, timeout: configuration.frameTimeout)
                    try peer.receiver.checkDeadline(now: now, timeout: configuration.messageTimeout)
                    if let started = peer.writeStarted, now - started >= LocalTCPFrames.acknowledgementTimeout {
                        closeTCP(peer, "TCP_WRITE_TIMEOUT")
                    } else if now - peer.lastRead >= configuration.idleTimeout { closeTCP(peer, "TCP_IDLE_TIMEOUT") }
                } catch { closeTCP(peer, frameCode(error)) }
            }
            if let peer = udp, now - peer.lastRead >= configuration.idleTimeout { closeUDP(peer) }
            if let started = queryStarted, now - started >= 3 { closeQuery(); status("LOCAL_UDP_QUERY_TIMEOUT") }
        }
        private func context(_ channel: Channel, source: String, connectionID: UUID) -> Context {
            Context(channel: channel, sourcePeer: source, runID: runID, connectionID: connectionID, configuredVehicleId: configuration.vehicleId)
        }
        private func status(_ code: String) {
            guard !isCancelled else { return }
            event(.status(Status(running: true, tcpListening: tcpReady, tcpConnected: tcp != nil, udpListening: udpReady, code: code)))
        }
        private func fail(_ code: String) {
            guard !isCancelled else { return }
            event(.status(Status(running: false, tcpListening: false, tcpConnected: false, udpListening: false, code: code)))
            cancel()
        }
        private func frameCode(_ error: Error) -> String { (error as? LocalTCPFrames.Failure)?.rawValue ?? "LOCAL_IO_FAILED" }
        private func resolveIPv4(_ host: String) throws -> String {
            var hints = addrinfo(); hints.ai_family = AF_INET; hints.ai_socktype = SOCK_STREAM
            var results: UnsafeMutablePointer<addrinfo>?
            guard getaddrinfo(host, nil, &hints, &results) == 0 else { throw LinkError("LOCAL_PEER_RESOLUTION_FAILED") }
            defer { if let results { freeaddrinfo(results) } }
            var cursor = results
            while let current = cursor {
                let info = current.pointee
                var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(info.ai_addr, info.ai_addrlen, &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let value = String(cString: text)
                    if let address = IPv4Address(value), let first = address.rawValue.first,
                       first > 0, first < 224, value != "255.255.255.255" { return value }
                }
                cursor = info.ai_next
            }
            throw LinkError("LOCAL_UNICAST_IPV4_REQUIRED")
        }
    }
}
