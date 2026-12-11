# 精确 API 与集成约定

生产签名冻结；接入只需两个 Java 标准库类或两个 Swift 文件。实现说明、wire 与验证命令见 [README.md](<README.md>)。

## Java：车机 LAN 外壳

包 `com.vehiclebridge.collector`，实现 `java.io.Closeable`。字段以下均为 `public final`，除特别说明外方法为 `public`。

```java
public final class LocalHeadUnitLink implements Closeable {
    public static final int PHONE_TCP_PORT = 5366;
    public static final int PHONE_UDP_PORT = 19321;
    public static final int HEAD_UNIT_UDP_PORT = 19323;
    public static final int MAX_UDP_BYTES = 60000;

    public enum Channel { TCP, UDP }
    public enum Delivery {
        TCP_CHUNKS_ACKNOWLEDGED_END_WRITTEN,
        UDP_SUBMITTED
    }

    public static final class Config {
        public final String vehicleId, phoneHost;
        public final int phoneTcpPort, phoneUdpPort, headUnitUdpPort;
        public final LocalTcpFrames.Timing timing;
        public Config(String vehicleId, String phoneAddress);
        public Config(String vehicleId, String phoneAddress,
                      int tcpPort, int phoneUdpPort, int headUnitUdpPort,
                      LocalTcpFrames.Timing timing);
    }
    public static final class Status {
        public final boolean running, tcpConnected, udpListening;
        public final String code;
    }
    public static final class SnapshotRequest {
        public final String vehicleId, sourcePeer;
        public final Channel channel;
        public final long generation;
    }
    public static final class SendResult {
        public final Delivery delivery;
        public final int bytes, acknowledgedChunks;
    }
    public interface Listener {
        void onSnapshotRequested(SnapshotRequest request);
        void onStatus(Status status);
    }

    public LocalHeadUnitLink(Config config, Listener listener);
    public void start() throws IOException;
    public void reconnectTcp() throws IOException;
    public SendResult reply(SnapshotRequest request, byte[] payload, Channel channel) throws IOException;
    public SendResult sendSnapshot(byte[] payload, Channel channel) throws IOException;
    public boolean isRunning();
    public boolean isCurrent(SnapshotRequest request);
    public void onBackground();
    public void stop();
    @Override public void close();
}
```

`Status`、`SnapshotRequest`、`SendResult` 的构造函数私有。请求含所属对象私有身份，跨对象 `reply` 报 `LOCAL_INVALID_REQUEST_CONTEXT`，旧 run 报 `LOCAL_STALE_RUN`。`isCurrent` 检查所属实例与 run，generation 为 run 代数；TCP reconnect 本身不改变 Java 请求代数。若 Service 还要绑定配置修订、启用状态或 UI 生命周期，应另行用 owner revision 检查。

`Config.phoneAddress` 接受 IPv4 或 ASCII hostname，可带与 `tcpPort` 相同的 `:port`；默认端口 `5366`。地址会去掉首尾空白，车辆 ID 保留原样。URI、路径、内嵌账号、IPv6 和任意不同端口不通过校验。主机在 `start()` worker 上解析一次并固定一个单播 IPv4。

- `start()` 先绑车机 UDP，再尝试 TCP；TCP 失败报告 `LOCAL_TCP_CONNECT_FAILED_UDP_AVAILABLE`，UDP 可继续使用。UDP/DNS 启动失败抛出 `LOCAL_START_FAILED` 并停止。
- `start()` 重复调用抛出 `LOCAL_ALREADY_STARTED`；先 `stop()` 再 start 是新 run。
- `reconnectTcp()` 阻塞且仅重连显式 TCP，不重启 UDP、不发查询；已连接/正在连接报告失败。
- `reply()` 和 `sendSnapshot()` 通道显式选择，无自动 fallback；payload 为完整非空有效 UTF-8，TCP 最大 1MiB、UDP 最大 60000 字节。
- `Listener` 在 I/O/调用线程同步执行，回调只排队。`start/reconnectTcp/TCP reply/sendSnapshot` 放 worker；`stop()` 包含有限 reader join。
- 请求源 `.channel` 和响应选择的 `channel` 相互独立；Service 可明确把 UDP 只读请求的完整快照发回 TCP 或 UDP。测试可固定 UDP 避免 TCP 可用性影响，但生产选择由 owner 明确配置。
- 快照是只读数据；模块不生成 v1 JSON、requestId 或 OEM 调用。

Service 接入结构（`collectorWorker`、采样与呈现函数为现有 owner 提供）：

```java
LocalHeadUnitLink link = new LocalHeadUnitLink(
    new LocalHeadUnitLink.Config(rawVehicleId, explicitPhoneHost),
    new LocalHeadUnitLink.Listener() {
        @Override public void onSnapshotRequested(LocalHeadUnitLink.SnapshotRequest request) {
            collectorWorker.execute(() -> handleLocalRequest(request));
        }
        @Override public void onStatus(LocalHeadUnitLink.Status status) {
            postRedactedLocalStatus(status.running, status.tcpConnected, status.udpListening, status.code);
        }
    });
// Publish owner.link before invoking start on its worker.
```

```java
void handleLocalRequest(LocalHeadUnitLink.SnapshotRequest request) {
    LocalHeadUnitLink current = owner.link;
    if (current == null || !current.isCurrent(request)) return;
    byte[] snapshot = collectFullV1EnvelopeOnExistingWorker(request.vehicleId);
    if (current != owner.link || !current.isCurrent(request)) return;
    try {
        LocalHeadUnitLink.SendResult result = current.reply(request, snapshot, owner.selectedLocalChannel);
        showTransportSubmissionOnly(result.delivery, result.bytes);
    } catch (IOException error) {
        showFixedLocalError(error.getMessage());
    }
}
```

owner 另行在 stop、Service 销毁、前后台策略、换配置时停止当前对象；不要将 `sourcePeer`、车辆 ID 或底层 OS 异常文本放普通状态栏。

## Java：独立 AA55 codec/session

```java
public final class LocalTcpFrames {
    public static final int HEADER_BYTES = 18;
    public static final int MAX_CHUNK_BYTES = 65000;
    public static final int MAX_MESSAGE_BYTES = 1048576;
    public static final int MAX_CHUNKS = 4096;
    public static final int DATA = 0, NACK = 1, ACK = 2, END = 3;
    public static final int ACK_TIMEOUT_MS = 500, MAX_WRITES = 3, REPLY_DELAY_MS = 10;
    public static int crc16(byte[] bytes);
    public static byte[] encode(long sequence, int type, byte[] payload);
    public static byte[] control(long sequence, int type);

    public static final class Timing {
        public final int idleMs, frameMs, messageMs;
        public Timing(); // 30000, 3000, 30000
        public Timing(int idleMs, int frameMs, int messageMs);
    }
    public static final class ProtocolException extends IOException {
        public ProtocolException(String code);
    }
    public static final class Frame {
        public final long sequence, checksum;
        public final int type;
        public byte[] payload(); // defensive copy
        public boolean validCRC();
    }
    public interface FrameConsumer { void accept(Frame frame) throws IOException; }
    public static final class Decoder {
        public void feed(byte[] input, int offset, int count, FrameConsumer consumer) throws IOException;
        public synchronized void checkDeadline(long nowNanos, int timeoutMs) throws IOException;
        public synchronized void clear();
    }
    public static final class ReceiveResult {
        public final int replyType; // -1 means no reply
        public final long sequence;
        public final String abortCode; // nullable; reply first, then close
        public byte[] message(); // nullable; defensive copy
    }
    public static final class Receiver {
        public synchronized ReceiveResult accept(Frame frame) throws IOException;
        public synchronized void checkDeadline(long nowNanos, int timeoutMs) throws IOException;
        public synchronized void clear();
    }
    public interface Listener {
        void onPayload(byte[] payload);
        void onClosed(String code);
    }
    public static final class SendReceipt {
        public final int acknowledgedChunks, bytes;
        public final boolean endWritten;
    }
    public static final class Session implements Closeable {
        public Session(Socket socket, Listener listener) throws IOException;
        public Session(Socket socket, Listener listener, Timing timing) throws IOException;
        public void start() throws IOException;
        public boolean isOpen();
        public SendReceipt send(byte[] payload) throws IOException;
        @Override public void close();
    }
}
```

`Decoder`、`Receiver` 有隐式 public 无参构造。`Frame`/`ReceiveResult`/`SendReceipt` 由 codec 生成，不公开构造。`Frame.sequence/checksum` 为承载 unsigned32 的 Java `long`。Decoder 验证长度后才分配，解析锁内仅更新状态，调用 consumer 在锁外；避免 consumer 延迟/写入/应用回调阻塞 watchdog 的 frame deadline 检查。

`Session` 接管 socket 生命周期，构造后必须显式 `start()`；其 reader 可以同时处理反向 DATA 与 outbound ACK。同一时刻一个 outbound send，忙时 `TCP_TRANSFER_BUSY`；reader 上发送为 `TCP_DISPATCH_SEND_TO_WORKER`。底层 `send()` 接受二进制；上层 Link 强制快照 UTF-8。`close()` 使 pending wait 显式失败、关闭 socket 并清空组包。外部 callback 应保持非阻塞。

## Swift：手机前台外壳

```swift
@MainActor public final class LocalHeadUnitLink {
    public enum Channel: String, Sendable { case tcp, udp }
    public struct Context: Sendable, Equatable {
        public let channel: Channel
        public let sourcePeer: String
        public let runID: UUID
        public let connectionID: UUID
        public let configuredVehicleId: String
        public var aggregationKey: String { get }
    }
    public struct Status: Sendable {
        public let running, tcpListening, tcpConnected, udpListening: Bool
        public let code: String
    }
    public struct Configuration: Sendable {
        public let vehicleId, headUnitHost: String
        public let tcpPort, phoneUDPPort, headUnitUDPPort: UInt16
        public let idleTimeout, frameTimeout, messageTimeout: TimeInterval
        public init(vehicleId: String, headUnitHost: String,
                    tcpPort: UInt16 = 5366,
                    phoneUDPPort: UInt16 = 19321,
                    headUnitUDPPort: UInt16 = 19323,
                    idleTimeout: TimeInterval = 30,
                    frameTimeout: TimeInterval = 3,
                    messageTimeout: TimeInterval = 30) throws
    }
    public struct LinkError: Error, LocalizedError, Sendable {
        public let code: String
        public var errorDescription: String? { get }
    }
    public var onPayload: (@MainActor (Data, Context) -> Void)?
    public var onStatus: (@MainActor (Status) -> Void)?
    public var onQuerySubmitted: (@MainActor () -> Void)?
    public init(configuration: Configuration)
    public func start()
    public func requestSnapshot()
    public func stop()
    public func applicationDidEnterBackground()
}
```

`Context`、`Status` 的 memberwise initializer 不作为 public API；`LinkError` 仅由模块创建。`start/requestSnapshot` 本身不抛异常；配置错误在初始化时抛出 `LinkError`，网络异步错误通过 `onStatus` 的固定 code 返回。`start()` 会先 stop 旧 run 再启动新 run。

`headUnitHost` 是裸 IPv4/ASCII hostname，无 `:port`；可配置端口均为独立字段。host 会去首尾空白，vehicleId 原样保留。Configuration timeout 为有限 `0.1...120` 秒。

`onPayload` 是完整 UTF-8 的唯一接入口；只有 TCP 合法 END 或完整 UDP 可触发。手机不暴露 outbound TCP DATA API；收到没有待发请求的 ACK/NACK 会关闭为 `TCP_UNEXPECTED_CONTROL`，不将控制帧当快照。

```swift
@MainActor
func configureLocalLink(rawVehicleId: String, explicitCarHost: String) throws {
    localLink?.stop()
    aggregator = VehicleStateAggregator()
    let config = try LocalHeadUnitLink.Configuration(vehicleId: rawVehicleId, headUnitHost: explicitCarHost)
    let link = LocalHeadUnitLink(configuration: config)
    link.onPayload = { [weak self] data, context in
        guard let self else { return }
        do {
            let state = try self.aggregator.ingest(
                data,
                fallbackVehicleId: context.configuredVehicleId,
                topic: context.aggregationKey
            )
            self.applyParsedSnapshot(state)
        } catch {
            self.applyFixedLocalStatus("LOCAL_PAYLOAD_PARSE_FAILED")
        }
    }
    link.onStatus = { [weak self] status in self?.applyFixedLocalStatus(status.code) }
    link.onQuerySubmitted = { [weak self] in self?.showQuerySubmittedUnconfirmed() }
    localLink = link
    link.start()
}
```

示例中的 UI/aggregator owner 由 root 接入；不要把 `Context.aggregationKey` 替换成统一 `LAN` topic。key 为 `local/<runUUID>/<tcp|udp>/<connectionUUID>/<actualIP:sourcePort>`。同一 TCP 连接的多条快照共用 key，重新连接生成新 connectionID；UDP idle 后下一 peer 也生成新 connectionID。换配置、离开页面、scene lifecycle 应 stop 并重置聚合器。

背景通知由外壳实际注册，`applicationDidEnterBackground()` 会 stop；返回前台由 UI 显式重新 start，重新 start 不自动查询。

## Swift：Foundation codec

```swift
public enum LocalTCPFrames {
    public static let headerBytes = 18
    public static let maximumChunkBytes = 65_000
    public static let maximumMessageBytes = 1_048_576
    public static let maximumChunks = 4_096
    public static let acknowledgementDelay: TimeInterval = 0.010
    public static let acknowledgementTimeout: TimeInterval = 0.500
    public static let maximumWrites = 3
    public static func validVehicleId(_ value: String) -> Bool
    public enum Kind: UInt32, Sendable { case data = 0, nack = 1, ack = 2, end = 3 }
    public enum Failure: String, Error, LocalizedError, Sendable {
        case badMagic, badType, badLength, badControl, badEnd, sequenceGap
        case conflictingDuplicate, messageLimit, frameTimeout, messageTimeout, invalidUTF8
        public var errorDescription: String? { get }
    }
    public struct Frame: Sendable, Equatable {
        public let sequence: UInt32
        public let kind: Kind
        public let payload: Data
        public let checksum: UInt32
        public init(sequence: UInt32, kind: Kind, payload: Data, checksum: UInt32? = nil)
        public var validCRC: Bool { get }
        public var validControl: Bool { get }
    }
    public static func crc16(_ payload: Data) -> UInt16
    public static func encode(_ frame: Frame) throws -> Data
    public static func control(sequence: UInt32, kind: Kind) throws -> Data
    public struct Decoder {
        public init()
        public var hasPartialFrame: Bool { get }
        public mutating func append(_ data: Data, now: TimeInterval = ProcessInfo.processInfo.systemUptime) throws -> [Frame]
        public func checkDeadline(now: TimeInterval = ProcessInfo.processInfo.systemUptime, timeout: TimeInterval = 3) throws
        public mutating func reset()
    }
    public struct ReceiveResult: Sendable {
        public let reply: Frame?
        public let payload: Data?
        public let abort: Failure?
    }
    public struct Receiver {
        public init()
        public mutating func accept(_ frame: Frame, now: TimeInterval = ProcessInfo.processInfo.systemUptime) throws -> ReceiveResult
        public mutating func checkDeadline(now: TimeInterval = ProcessInfo.processInfo.systemUptime, timeout: TimeInterval = 30) throws
        public mutating func reset()
    }
    public static func requireUTF8(_ payload: Data) throws
}
```

codec 的 Decoder/Receiver 应由单串行队列或其他 owner 串行化使用；public Foundation 方法不执行 socket、UIKit 或共享模型操作。Failure rawValue 使用固定 `TCP_*`/`LOCAL_INVALID_UTF8`，完整列表见生产 [LocalTCPFrames.swift](<../../ios/VehicleBridge/LocalTCPFrames.swift>)。

## 对接时的固定约定

1. Service/UI 保持自己的 owner revision；旧对象回调先核对实例/修订，再查看请求 run。
2. 采样与 JSON 解析继续复用现有唯一 worker/共享 aggregator，不新建另一条 OEM 数据路径。
3. 配置保存和本地网络权限由 owner 负责。本模块只使用显式传入配置。
4. 显示“监听/连接/已提交”与“已解析快照”为独立状态。TCP/UDP 在线不等于业务成功。
5. 若 owner 决定只允许 UDP 触发采样，应先在 `onSnapshotRequested` 过滤 `request.channel == UDP`；当前模块 wire 兼容入口包含 TCP，只做精确只读查询。
