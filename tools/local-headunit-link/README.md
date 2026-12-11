# LocalHeadUnitLink 接入与验证

本模块为普通前台 iOS 手机和 Android 车机提供独立 LAN 只读快照传输。调用方明确配置当前车辆 ID、对端 IPv4/主机名并显式启动；手机显式发查询，车机回调交给现有单一采样 worker，再显式选择 TCP 或 UDP 发布。模块不依赖 MQTT、OEM SDK、持久化配置或 UI。

## 状态与文件

- Java socket 合同：**25/25 PASS**，JDK 17.0.21，`--release 8 -Xlint:all -Werror`；使用真实 loopback TCP/UDP。
- Swift Foundation 与 Network 外壳测试源码已提供；当前 Windows 主机没有 `swift` 或 `xcodebuild`，原生结果为 **NOT RUN**。
- 文件与精确签名见 [API.md](<API.md>)；最终验证范围、文件散列及待验项见 [FREEZE.md](<FREEZE.md>)。
- 结果日志：[jvm-test-output.txt](<jvm-test-output.txt>)。

生产文件：

- Android [LocalHeadUnitLink.java](<../../app/src/main/java/com/vehiclebridge/collector/LocalHeadUnitLink.java>)、[LocalTcpFrames.java](<../../app/src/main/java/com/vehiclebridge/collector/LocalTcpFrames.java>)。
- iOS [LocalHeadUnitLink.swift](<../../ios/VehicleBridge/LocalHeadUnitLink.swift>)、[LocalTCPFrames.swift](<../../ios/VehicleBridge/LocalTCPFrames.swift>)。
- 测试 [LocalHeadUnitLinkSocketTest.java](<LocalHeadUnitLinkSocketTest.java>)、[LocalHeadUnitLinkTest.swift](<../LocalHeadUnitLinkTest.swift>)、[run-tests.ps1](<run-tests.ps1>)。

## 角色、端口与消息路径

| 角色 | TCP | UDP |
| --- | --- | --- |
| 手机 | 服务端，监听 `5366`，同一时刻接纳一个明确配置车机 IPv4 的连接 | 监听 `19321`；显式查询发往车机 `19323` |
| 车机 | 客户端，连接配置的手机 `host[:5366]` | 监听 `19323`；快照发往配置手机 `19321` |

1. 手机 `start()` 后只监听；没有自动查询、广播发现或控制命令。
2. 用户明确请求快照时，手机 `requestSnapshot()` 发送 UTF-8 字节 `<vehicleId>联动=车辆状态`。独立 UDP 查询连接的源端口可为临时端口。
3. 车机仅在对端 IP 与本次解析固定 IP 一致、消息完整且字节完全相等时触发 `onSnapshotRequested`。当前 Java 外壳兼容 TCP 完整消息和 UDP 查询两种入口；内置手机仅使用 UDP 查询。
4. Service 将请求排入现有唯一 collector worker；采样前用 `isCurrent(request)` 过滤旧 run，采样后 `reply(request, payload, 显式Channel)`。
5. TCP ACK/NACK 驱动分片传输；UDP 返回 `UDP_SUBMITTED` 仅代表本机 socket 提交。TCP `TCP_CHUNKS_ACKNOWLEDGED_END_WRITTEN` 仅代表 DATA 分片获 ACK 且 END 已写出。两种结果均不构成手机 JSON 解析、UI 更新或采样业务回执。
6. 手机 `onPayload(Data, Context)` 只输出完整且有效 UTF-8。JSON/schema/vehicleId 及聚合语义由现有共享解析器处理。

对端名称在每次 start 时解析一次，固定为一个单播 IPv4；无 IPv6、子网扫描、广播或自动换 peer。手机接收 UDP 还要求源端口等于配置的车机 `19323`；车机接收查询允许同一固定手机 IP 的临时源端口，响应目标始终为已配置的手机 `19321`，不采用报文中的目标信息。

## 车辆 ID 合同

与现有 `HeadUnitPairing.validateVehicleId` 的单层身份语义对齐：

- Unicode 字符串；UTF-8 长度 `1...65535` 字节。
- 校验去掉 Foundation `whitespacesAndNewlines` 后非空，保存时保持原始值；首尾空白、组合/分解 Unicode 编码形式保持原样。
- 排除 `/`、`+`、`#`、NUL、Unicode noncharacter。Java 还显式排除孤立 surrogate，防止 UTF-8 编码器替换输入。
- 查询比较原始 UTF-8 字节，不 trim、不做 NFC/NFD 归一化、不按子串匹配。
- Swift 的共用 Foundation 校验入口是 `LocalTCPFrames.validVehicleId(_:)`，外壳配置使用同一入口。Java 标准库实现等价规则，不引入现有 Android JSON/MQTT 依赖。
- 标识符可合法达到 65535 字节，但整个 UDP 查询仍受 `60000` 字节完整数据报上限约束；手机遇到超长查询报告 `LOCAL_UDP_MESSAGE_LIMIT` 且不截断或发送。大 ID 可经外部 TCP 精确查询入口使用；UI 应给出实际通道的长度校验。

## TCP wire 合同

每帧为 `AA 55 | seq:u32be | type:u32be | len:u32be | crc:u32be | payload`，头长 `18` 字节。CRC 为 CRC16/MODBUS：初始 `FFFF`，反向多项式 `A001`，仅覆盖 payload，结果在 u32 字段中零扩展。测试向量 `123456789 → 4B37`。

| type | 意义 | 严格规则 |
| --- | --- | --- |
| `0` | DATA | `1...65000` 字节，消息从 seq `0` 连续开始 |
| `1` | NACK | `len=1`，payload `00`，有效 CRC |
| `2` | ACK | `len=1`，payload `00`，有效 CRC |
| `3` | END | seq `1`，`len=1`，payload `00`，有效 CRC；已有非空连续组包 |

- 单消息最多 `1048576` 字节，额外资源限额为 `4096` 个 DATA 分片。正常按 65000 切分的上限消息需 17 片。
- 同 seq 同字节重传：ACK，不二次追加或交付；包括 seq0，已有组包保持。
- 同 seq 不同字节或跳号：NACK，清空组包并关闭连接。
- DATA CRC 错误：NACK，保留已接收组包，允许后续正确重传。Java 发送侧收到 NACK 立即显式失败；无静默成功。
- 合法 END 组装一次、清空缓存、交付；无 END ACK。重复/空 END 为错误。
- ACK/NACK 回复前延迟 `10ms`。Java 每片最多总计 `3` 次写出，每次写出后等待 ACK `500ms`，第三次也等待，超时关闭且不发送 END。
- 默认 TCP idle `30s`、半帧 `3s`、未完成消息 `30s`；Java timing 与 Swift configuration 可在 `100ms...120s` 范围设置。独立 watchdog/timer 负责超时，关闭 socket 解除 ACK 等待及阻塞写出。
- 数据帧 UTF-8 可在分片中间切断；只在完整消息交付时检查编码。Java 底层 codec 是二进制协议工具；车机外壳只将匹配的精确只读请求交给采样方，并在发送快照前校验 UTF-8。

规范 END wire：`AA 55 00 00 00 01 00 00 00 03 00 00 00 01 00 00 40 BF 00`。

## 与原实现的有意差异

审计依据为配对协议分析报告中的原收发路径。本实现保持 wire 和端口，却对不完整输入显式失败：

| 原路径观察 | 本模块行为 |
| --- | --- |
| NACK 或断连也释放等待，可能表现成功 | 区分 ACK、NACK、断连、超时；后两者不返回 receipt |
| 初始发送再加三次重试，最后一次缺少等待 | 最多总计三次，逐次完整等待 |
| ACK/NACK body/CRC 校验不足 | 控制帧长度、零 payload、CRC 全校验 |
| 再收到 seq0 清空已接收分片 | 同内容 seq0 仅 ACK；冲突 seq0 关闭 |
| 缺片/乱序可能截断或崩溃 | 跳号、冲突、空 END 显式 NACK/关闭 |
| 部分 magic 判断使用 OR | 两个字节均严格验证 |
| 历史查询只构造部分状态分类 | 本模块仅回调，交给现有 worker 构造完整 v1 快照 |

旧协议仍缺少 message ID、总片数、消息总校验和、END 确认和业务回执。同一连接后续消息复用 seq，延迟的同 seq ACK 存在歧义。现有 wire 无法自行证明消息完整性超出已观测连续前缀，TCP 状态与快照业务成功须分开显示。固定 IP/源端口过滤提供路由约束，未加入身份认证、签名或加密。

## 线程、关闭与聚合接入

Android `start()`、`reconnectTcp()`、TCP `reply/sendSnapshot()` 是阻塞调用，应由 worker 执行；DNS 完成由 OS 决定。Listener 可能在 I/O 或调用线程执行，必须短小且仅排队；禁止在 TCP reader 回调内同步发送，本模块会报告 `TCP_DISPATCH_SEND_TO_WORKER`。所有采样继续由 Service 的同一个 collector worker 完成。

`stop()/close()/onBackground()` 关闭 UDP、正在连接的 socket 与 TCP，清空组包和 run 状态，唤醒待发送者并有限 join reader。重复 start/stop 测试验证端口释放、模块 reader/watchdog 消失。调用方的任意阻塞回调应自行返回；系统 DNS 查询自身的完成时间仍由系统控制，旧 run 会过滤其后续结果。

Swift public 对象与三个回调均 `@MainActor`；网络状态固定在一个串行队列。取消注册表可直接取消 listener/connection/timer，旧 run 的排队事件被 main actor runID 检查丢弃。真实 `UIApplication.didEnterBackgroundNotification` 会停止链路；scene inactive、退出页面、换车辆时也由 UI/owner 调用 `stop()`。不自动恢复连接或查询。

手机聚合必须使用 `Context.configuredVehicleId` 作为 fallback、`Context.aggregationKey` 作为实际 topic/context。key 隔离 run/channel/connection/实际源端点，防止 UDP/TCP、重连、换车后的旧分类拼接。owner 应在 stop/换配置/生命周期结束时重置已有 aggregator。仅传固定的 `"LAN"` 字符串会失去隔离。实际 `sourcePeer` 用于隔离与诊断，普通 UI/日志只显示固定 code。

## 本机 JVM 验证

在工作区根目录执行：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tools\local-headunit-link\run-tests.ps1
```

默认 JDK 为 `D:\RJ\AI\AIII\lx-car\toolchain\jdk\jdk-17.0.21+9`，可传 `-Jdk PATH`。脚本只编译两个标准库模块和独立测试，输出到本目录 `out`。不运行 Gradle，不加载 Android/OEM 环境。

新增 ID 测试覆盖 Unicode/emoji/组合字符、原样首尾空白、单层特殊字符、纯 Unicode 空白、NUL/noncharacter、无效 surrogate、65535/65536 UTF-8 边界；真实 UDP 证明 trim/归一化/suffix 后的查询无回调，精确原始字节有回调。其他 23 项覆盖 CRC、半包/粘包、重复/冲突/乱序、1MiB/分片数量限制、ACK/NACK/断连/重试、deadline、UDP 来源/目标/长度/UTF-8、stale run 和端口/线程释放。

## macOS / Xcode 待执行命令

以下命令在工作区根目录运行，结果尚未在本机执行：

```bash
mkdir -p /tmp/vehiclebridge-local-headunit
swiftc -parse-as-library -swift-version 5 \
  ios/VehicleBridge/LocalTCPFrames.swift tools/LocalHeadUnitLinkTest.swift \
  -o /tmp/vehiclebridge-local-headunit/codec-tests
/tmp/vehiclebridge-local-headunit/codec-tests

swiftc -parse-as-library -swift-version 5 -D LOCAL_HEADUNIT_NATIVE_TESTS \
  ios/VehicleBridge/LocalTCPFrames.swift ios/VehicleBridge/LocalHeadUnitLink.swift \
  tools/LocalHeadUnitLinkTest.swift \
  -o /tmp/vehiclebridge-local-headunit/native-config-tests
/tmp/vehiclebridge-local-headunit/native-config-tests

SDK=$(xcrun --sdk iphonesimulator --show-sdk-path)
xcrun --sdk iphonesimulator swiftc -typecheck -swift-version 5 \
  -sdk "$SDK" -target arm64-apple-ios16.0-simulator \
  ios/VehicleBridge/LocalTCPFrames.swift ios/VehicleBridge/LocalHeadUnitLink.swift
```

Intel Mac 将最后命令 target 改为 `x86_64-apple-ios16.0-simulator`。可另用 `-swift-version 6 -strict-concurrency=complete` 检查未来迁移；当前源码尚无原生编译证据。Foundation 基础套件现有 12 个测试分组；定义 `LOCAL_HEADUNIT_NATIVE_TESTS` 后另含配置原值/错误码测试，两条命令需使用相应的源码集合。

root 集成时再执行实际项目的 simulator/device build，并注册这两个 Swift 源文件、配置本地网络用途说明；这些共享项目/Info/UI 修改不属于本模块。实机验收须覆盖前台只读快照、两种通道、后台关闭/端口重用、真实 peer 过滤、分片重试和通道/连接聚合隔离。此阶段没有真实设备或车辆测试结果。
