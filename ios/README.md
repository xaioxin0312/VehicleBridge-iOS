# Vehicle Bridge iOS 0.2.0 (2)

这是 iOS 16+ 的 SwiftUI 开发工程，提供「概览 / 钥匙 / 设置」三页。版本号为 `0.2.0`、build 为 `2`。当前产品目标为 **iOS 版迪联管家 + 精简车机 APK**，以 [双端架构](<../DUAL-APP-ARCHITECTURE.md>) 为准。

已确认原手机端显示二维码，由比亚迪官方 App 扫码确认；同次会话服务于云车况、云远控和蓝牙材料。此链及原车机配对正在移植，下文手工导入用于现有实验模块联调。当前尚未执行 Xcode 原生编译、签名、安装、真机 CoreBluetooth / Keychain 或实车验证。

## 已接入的功能

- 概览显示本机 BLE 连接状态与只读 MQTT 快照，区分本地演示、本机接收时间和消息时间。MQTT 只订阅状态，不发布车锁命令。
- 钥匙页由用户点击启动 15 秒扫描，最多列出 80 台；权限/蓝牙状态准备最多 20 秒。扫描不选择、不连接、不写入。
- 手动选择后可以只读发现 GATT 服务/特征 UUID 与属性。此模式完成清单后断开，不加载钥匙、不订阅、不认证、不读特征值、不写入。
- 单独导入目标配置和钥匙，在明确目标绑定、计数记录、前台状态与互斥条件齐备后，显式连接并执行 DK 认证，再手动确认发送一次解锁 `0x05` 或上锁 `0x07`。
- 设置页提供脱敏钥匙诊断、原有高级只读 BLE JSON 诊断、通知权限和可选 iBeacon 条件。钥匙 BLE 与高级诊断共用互斥门禁，并等待旧 peripheral 的终止回调后再放行另一条路径。
- Legacy/KA 尚未实现。名称、广播服务、GATT 匹配、密钥导入或协议正回包均不等于车型/实车兼容性证明。

实时字节路径为 [SKBLEManager.m](<VehicleBridge/Key/SKBLEManager.m>) → [SKVerifiedCodec.h](<VehicleBridge/Key/SKVerifiedCodec.h>) / [VehicleVerifiedCodec.swift](<VehicleBridge/VehicleVerifiedCodec.swift>) → [VerifiedDkProtocol.swift](<VehicleBridge/VerifiedDkProtocol.swift>)。保留的 [SKProtocol.c](<VehicleBridge/Key/Core/SKProtocol.c>) 与参考自动机只用于离线比较，实时 BLE 认证、控制和通知路径未调用其 codec。

## 目标与钥匙导入

先显式扫描、选择正确的 CoreBluetooth peripheral，再停止扫描并等待清理结束。CoreBluetooth UUID 是本 App 的设备标识，不是蓝牙 MAC。没有预置 ATTO3 或宋 PLUS 服务/特征 UUID，也没有猜测初始 counter。

目标 JSON 至多 4096 字节，只接受以下字段。将四个 UUID 占位值替换为当前所选设备和已核实的完整 128 位 UUID，将 `NEXT_COUNTER_INTEGER` 替换为明确的 `0…65535` 整数。以下是需要填值的模板，填好后再导入：

```json
{
  "peripheralIdentifier": "SELECTED_PERIPHERAL_UUID",
  "serviceUUID": "VERIFIED_SERVICE_UUID",
  "writeUUID": "VERIFIED_WRITE_UUID",
  "notifyUUID": "VERIFIED_NOTIFY_UUID",
  "nextCounter": NEXT_COUNTER_INTEGER,
  "protocolFamily": "dkey",
  "crcRule": "crc8-poly07-init00-noreflect-xor00-range0to16",
  "derivationRule": "sha256-dk16-car8-app8-split16-16",
  "txFraming": "tx-5bb5-aes128ecb-cmac4-xor-car-app-f5fa",
  "rxFraming": "rx-a55a-or-b55b-20-crc17-f5fa"
}
```

`writeUUID` 与 `notifyUUID` 必须分别指定。五项协议规则必须与模板逐字匹配；缺失或不匹配的规则、缺失 GATT 或 counter 会保持只读状态。未知字段会被退回。目标配置仅在本次进程内保留；声明规则只表明选择了本实现支持的格式。

钥匙文件至多 4096 字节，必须恰好包含 `dkey` 和 `keyNumber` 两个字段：

```json
{
  "dkey": "EXACTLY_32_ASCII_HEX_CHARACTERS",
  "keyNumber": KEY_NUMBER_INTEGER
}
```

将 `dkey` 替换为严格 16 字节、32 个 ASCII 十六进制字符的钥匙；不接受空格、前后缀、分隔符、Unicode 数字或裁剪。`keyNumber` 为 `0…255` 整数，不接受布尔值或浮点数。模板中的占位值不是有效钥匙。

钥匙和所选 peripheral UUID 原子保存到本应用 Keychain：service 为 bundle identifier 加 `.blekey`，account 为 `owner-bound-v1`，关闭同步，使用 Data Protection Keychain 和 `AfterFirstUnlockThisDeviceOnly`。只读取本应用的记录；删除钥匙不会删除、重置 counter 或事务记录。更换 bundle identifier 会使用另一套应用 Keychain 命名空间。

## 单次手动事务与结果恢复

[VehicleCommandJournal.swift](<VehicleBridge/VehicleCommandJournal.swift>) 和 [VehicleKeyModel.swift](<VehicleBridge/VehicleKeyModel.swift>) 将计数消费、协议 ACK 和用户现场核对分开记录：

1. 完整目标配置首次为当前 peripheral 建立独立的持久 journal。已有记录时，重新导入目标或钥匙都保留现有 counter 和待核对状态。
2. 每次连接重新生成 App 随机数，接收本次车端随机数，建立新的 Swift Session 并重新认证。就绪空闲会话最多保留 60 秒。
3. 发送前同步持久写入递增后的 `nextCounter`、operation ID、session ID、命令、已消费 counter 和 `recoveryRequired=true`；成功返回 reservation 后才组帧/写入。每会话只保留一条指令，不回绕 counter，也不自动重试。
4. GATT 写入只使用 `withResponse`，同一时刻一条。碎片/合并通知由严格 Swift stream 校验；早到回包等写入回调后处理。命令 ACK 要求当前 peripheral、前台、阶段、写回调、命令及本地 operation/session/counter 关联均匹配，且接收时刻严格小于 reservation 开始后 8 秒。
5. 匹配的正回包先持久记为协议 ACK，再显示结果并断开。负回包、超时、断连、取消或应用退出保留待核对状态。线上的控制回复只回显命令，不含 counter/session；本实现依靠新鲜认证、单命令会话、本地关联和截止时限减少串扰，不把该回包解释为密码学事务证明或物理执行证明。
6. 每条已预留指令之后都需点击「记录已完成本地现场核对」才能再次认证/发送，包括收到了协议 ACK 的情况。该动作只记录用户已在现场核对，不测量真实锁态、不重发、不重置 counter、不证明上一条指令执行。counter 到 65536 后保持耗尽状态。

journal 在本应用 Keychain 的 `.blekey.journal` service 下按 peripheral UUID 分开保存，只含事务元数据，不含 dkey、随机数或 BLE 帧。读取异常、写入失败、记录损坏、缺少起始 counter 或耗尽均保持发送锁定。后台、重连、暂停、重导入和删除钥匙都保留已消费 counter 与待核对记录。

## 前台预览与临时暂停

自动发送入口始终关闭。真实静止、六门盖、物理门锁、命令关联与现场证据尚未齐备，协议 ACK 不放行这些条件。当前「靠近解锁 / 远离上锁」开关只显示 RSSI 阈值预览，不生成或发送车辆指令。

默认靠近 `−70 dBm / 持续 1 秒`、远离 `−82 dBm / 持续 5 秒`，样本超过 4 秒过期。阈值范围 `−110…−20 dBm`，靠近至少比远离强 5 dB。使用单调时间，信号断档、无效样本、时间倒退或条件丢失会清除持续计时。阈值保存在本机；预览开关默认关闭。

「临时下车暂停」立即停止扫描、断开连接、关闭预览，并保留 journal。暂停期间模型层阻断新的扫描、只读探查、选择/导入、认证、控制和预览启动，前台恢复也不恢复暂停中的扫描。结束暂停后仍需用户显式扫描、选择和连接；不自动重连、恢复预览或重发。进入后台会终止钥匙连接并关闭预览，工程未声明 Bluetooth/location 后台模式。

可选 iBeacon 只在用户主动配置真实 UUID/major/minor 时请求定位。预览附加条件需 Always 授权、匹配区域和 10 秒内有效测距；它不替代车辆状态、不假定车辆自带 iBeacon，也不单独触发控车。通知权限由独立按钮发起。

## 诊断与保留的只读路径

钥匙页与设置页导出的文本仅含状态、阈值、GATT UUID/属性和最多 100 条固定事件，不导出 dkey、随机数、原始帧、设备名称、完整 peripheral ID 或位置。高级 BLE JSON 保留其原来的只读结构和页面内身份字段说明；它不接入钥匙发送器。MQTT 保留订阅、接收计数、错误保留上一条有效状态、legacy 兼容解析和本地演示，接收新鲜度不证明车辆在线。

## 构建

使用 macOS、Xcode 15+ 和 iOS 16+。工程为 Swift 5 + Objective-C ARC + C11，无第三方包依赖。请在 [Xcode 工程](<VehicleBridge.xcodeproj/project.pbxproj>) 的 VehicleBridge target 中选择自己的 Development Team 和唯一 Bundle Identifier；使用系统支持的签名/设备安装流程。

```sh
cd ios
xcodebuild -list -project VehicleBridge.xcodeproj
xcodebuild -project VehicleBridge.xcodeproj -scheme VehicleBridge \
  -configuration Debug -sdk iphonesimulator \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO build
```

模拟器构建用于检查 Swift/Objective-C 互操作和 SwiftUI；BLE 权限、连接/通知、Keychain 文件导入、后台撤销与物理结果需后续 iPhone 和实车逐项验证。本轮未执行以上 Xcode 命令。

工程 Sources 共 15 个：11 Swift、2 Objective-C、2 C；链接 Foundation、UIKit、CoreBluetooth、Security、CoreLocation、UserNotifications、Network 七个 framework；CommonCrypto 由 SDK/桥接头提供。资源包含完整开源许可 [KeyThirdPartyNotices.txt](<VehicleBridge/KeyThirdPartyNotices.txt>)。

## 可重复的离线验证

在 macOS 或安装了 C11 编译器及 OpenSSL 开发文件的 Linux/WSL 中执行：

```sh
sh ios/tools/run_portable_tests.sh
```

[run_portable_tests.sh](<tools/run_portable_tests.sh>) 直接编译本次目标目录中的 C 源码，使用 `-std=c11 -O2 -Wall -Wextra -Werror -pedantic`。测试二进制保留在输出的唯一临时目录中用于核查，不写入 App 源码目录。

本轮 WSL 实跑结果：

| 测试 | 结果 | 证明范围 |
| --- | --- | --- |
| 参考 C 协议 | 992881 assertions；SHA256=4、AES-NIST=3、CMAC-RFC4493=4、sequences=65535、invalid-controls=254、RX-bit-corruptions=320、RX-split-cases=42、fuzz-bytes=255020、fuzz-frames=251 | 参考 C 字节算法与边界 |
| 参考 C 自动机 | 44 tests / 236564 checks，25000 deterministic mixed events | 参考离线状态机；不是当前预览或 BLE 自动发送 |
| 参考 coordinator policy | 97 checks | C policy 时限/撤销/负回包等；不是 UIKit runtime |
| 当前 RSSI preview | 33 checks | `−70/−82`、near 1s / far 5s / stale 4s、无发送 API |

根目录还提供 [VerifiedDkProtocolTest.swift](<../tools/VerifiedDkProtocolTest.swift>)，可在 macOS 直接编译生产 Swift 核心并读取公开合成 fixtures：

```sh
xcrun swiftc -O -parse-as-library ios/VehicleBridge/VerifiedDkProtocol.swift \
  tools/VerifiedDkProtocolTest.swift -o /tmp/verified-dk-test
/tmp/verified-dk-test protocol-lab/java/tests/vectors/golden-frames.properties \
  protocol-lab/dk-wire/tests/wire-vectors.properties
```

本轮未运行该 Swift 原生命令。桌面 C 测试、fixtures、源码检查和工程成员统计均不替代 Xcode 原生编译、CoreBluetooth/UIKit/Keychain runtime 或实车验证。当前保留的 `tools/_*.py` 是分阶段集成脚本，已有步骤会覆盖较早状态；它们不是重建入口，请使用当前源码和 Xcode 工程构建。

## 来源

主要参考 SongKey16，以及其保留的 zyzo/byd-ios-app 与 PoorGrammerA/BydBleAutoLock 来源。完整版权与 MIT 文本见 [LICENSE.txt](<VehicleBridge/Key/LICENSE.txt>)、[UPSTREAM-LICENSE.txt](<VehicleBridge/Key/UPSTREAM-LICENSE.txt>) 和应用内「开源许可与来源」。独立 Swift 核心对应已复核的 DK 离线字节合同；参考车型参数不会自动成为当前目标参数。
