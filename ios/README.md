# Vehicle Bridge iOS 0.2.0 (2)

这是 iOS 16+ 的 SwiftUI 开发工程，当前主界面为「车辆 / 蓝牙 / 消息 / 用户」四页。工程版本号为 `0.2.0`、build 为 `2`。当前产品目标为 **iOS 版迪联管家 + 精简车机 APK**，以 [双端架构](<../DUAL-APP-ARCHITECTURE.md>) 为准。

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

当前 BLE 自动化不是纯预览，但仅覆盖前台靠近解锁/离开锁车子集，不等于 Android `BleAutoJudge` 全链。用户显式开启后，自动动作要求钥匙已认证、协议发送就绪、RSSI 观测新鲜、车辆 0x3D 状态未过期且满足门锁/门盖条件；可选 iBeacon 门禁只有在用户配置后才参与。自动状态机只发解锁/锁车，协议回包不等于物理动作；发送结果未确认会关闭自动发送，现场仍需核实。

默认阈值为走近 `−70 dBm`、离开 `−82 dBm`；RSSI EMA 默认系数 α=`0.20`，可在蓝牙设置页调节 `0.05…1.00`。越小更平滑但响应更慢。调节会清空滤波/判定窗口；每个 RSSI 样本只计入一次，车辆状态回调不会重复延长同一读数。预览标签采用近 1 秒/远 5 秒稳定窗口；自动动作内核采用近 2 秒/远 4 秒、30 秒冷却和 4 秒样本有效期。离车锁车还要求 4 秒内收到至少 4 个不同采样时刻的原始 RSSI，且每帧不高于离开阈值；EMA 远场稳定时间不能替代这项确认。无效样本、断档、会话变化及策略变更都会重置必要的观测状态。

「手机静止省电」默认关闭，用户主动开启后才请求 CoreMotion 状态。前台连续静止 2 分钟后 RSSI 读取降为每 2 秒；连续静止 10 分钟且自动化关闭时暂停 RSSI 读取。明确运动事件立即恢复正常采样；未知/低置信度运动状态保持正常采样。省电停采期间不取消已认证 BLE 直连；进入后台会停 CoreMotion 更新并重置静止计时，后台不采集 RSSI，回到前台重新观察。

蓝牙页的「蓝牙信号波形」绘制当前所选设备的原始 RSSI 样本（扫描广播与已认证连接读取），最多保留最近 10 分钟、1200 个点；无效样本不绘入。切换所选设备、已认证会话断开或进入后台时清空曲线。该曲线仅用于观测，不参与自动控制判定。

蓝牙页右上角「总开关」是钥匙功能的运行门控。关闭时停止扫描、撤销自动解锁/锁车、断开 BLE 并清空波形；扫描、鉴权连接、手动直控和开启自动开关都会被拒绝并显示原因。已保存的自动偏好保留，重新打开后恢复，临时下车抑制仍然生效。

蓝牙设置页的「操作反馈」提供提示音与震动开关（默认开启）。手动或自动 BLE 命令收到匹配的协议回包后，仅在应用处于前台时触发一次提示音和成功/失败触觉反馈；提示音受设备静音开关影响。反馈只是本地结果提示，不改变门控、计数或事务记录，也不代表车辆已实际动作。

手动或自动锁车收到匹配协议回包后，若本机存在官方云端会话，钥匙模型会用云车况接口异步复核 `locked` 并更新钥匙页提示：显示已锁、未锁、未返回锁态或复核失败分别处理；无云端会话、云端显示未锁和复核失败都要求现场确认。复核只读，不重发锁车指令，云端与协议结果都不等同于物理车锁状态。

「临时下车」支持 1–720 分钟，暂时抑制离开锁车，同时保留走近解锁偏好。开始/结束时间与偏好保存在本机并在启动时恢复。后台连接开关只决定是否尽量保留已认证空闲通知链路，不在后台扫描、重新认证或执行自动控车。

可选 iBeacon 只在用户主动配置真实 UUID/major/minor 时请求定位。预览附加条件需 Always 授权、匹配区域和 10 秒内有效测距；它不替代车辆状态、不假定车辆自带 iBeacon，也不单独触发控车。通知权限由独立按钮发起。

## 诊断与保留的只读路径

钥匙页与设置页导出的文本仅含状态、阈值、GATT UUID/属性和最多 100 条固定事件，不导出 dkey、随机数、原始帧、设备名称、完整 peripheral ID 或位置。高级 BLE JSON 保留其原来的只读结构和页面内身份字段说明；它不接入钥匙发送器。MQTT 保留订阅、接收计数、错误保留上一条有效状态、legacy 兼容解析和本地演示，接收新鲜度不证明车辆在线。

连接设置页的手动 MQTT 连接支持可选 PEM 证书锚点：粘贴一张或多张 `BEGIN/END CERTIFICATE` 块后，`mqtts` 与 `wss` 握手只把这些证书作为信任锚点校验服务器；留空则使用系统信任。证书文本保存在本机 UserDefaults（非私钥/账号凭据）。PEM 解析与格式校验有 Linux 离线合同；Apple Security/Network 的实际信任校验尚未在原生环境验证。手动连接还可填写 Client ID，留空时自动生成并随连接保存在本机；配对连接继续使用自动生成的 Client ID。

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

当前源码提供 [Mac 原生构建入口](<../tools/build_ios_review.sh>)：在 Mac 工程根目录执行 `bash tools/build_ios_review.sh`，依次运行生产车况/云控契约、模拟器编译、设备 archive，并打包未签名 IPA。每次使用全新输出目录，保留源码 SHA256 清单、Xcode 版本、构建日志和产物 SHA256；构建中输入发生变化则退出且不写成功记录。默认输出位于 `ios/build-review/`。macOS compile-check 工作流调用同一入口，并在失败时上传已产生的日志；初始化输出目录且 Python 可用后，非零退出会生成包含阶段与退出码的 `build-failure.json`。编译和测试运行日志均收集 stdout/stderr；Linux stub 回归验证失败传播，不代表 Xcode 执行成功。此脚本已通过 Bash 语法检查，尚未在 Xcode 环境执行。未签名 IPA 仅用于构建结构核验，设备安装另需适用签名。打包后的 [IPA 校验器](<../tools/verify_unsigned_ipa.py>) 核对源 plist 的显示名／版本／build、已解析的 bundle 标识和可执行文件名、iPhoneOS 平台、thin arm64 Mach-O 完整 64 位头、加载命令边界及唯一的 iOS 设备 `LC_BUILD_VERSION`、执行权限，以及 ZIP 与 Payload 应用目录的逐文件字节和符号链接类型一致性；重复项、路径穿越和额外文件会导致失败。ZIP 使用 `-y` 保留符号链接。校验通过后才写构建成功记录；结果包含 `ipa_structure` 和 bundle 版本信息。[合成归档回归](<../tools/test_verify_unsigned_ipa.py>) 的 19 项检查通过，包括截断头、加载命令截断／尺寸、模拟器平台伪装和符号链接；fixture 仅含结构化测试数据，既不是 Apple 链接产物，也不验证完整链接语义、代码签名或设备兼容性。核验 stderr 保存到 `ipa-verification.log`，工作流同时上传该日志与核验 JSON。

本轮发现 GitHub 签名工作流依赖的仓库 secrets 名单为空，现有成功运行对应旧提交，本地改动尚未提交或推送；Remote Host 发现返回 `REMOTE_DISCOVERY_FAILED`。因此尚无本轮源码对应的 Apple 构建或签名产物。

工程安装显示名已统一为「迪联管家」，当前 bundle 版本为 `0.3.0`、build `3`；设置页和关于页读取 `CFBundleShortVersionString`，避免页面文案与安装包版本分离。以上 plist/SwiftUI 修改尚待 Apple 构建验证。

工程包含 SwiftUI、云授权/云控、MQTT/局域网和钥匙模块，链接 Foundation、UIKit、CoreBluetooth、Security、CoreLocation、UserNotifications、Network 等系统 framework；CommonCrypto 由 SDK/桥接头提供。资源包含完整开源许可 [KeyThirdPartyNotices.txt](<VehicleBridge/KeyThirdPartyNotices.txt>)。

## 车况展示的来源与新鲜度

首页和 HUD 共用 [DmSnapshot.swift](<VehicleBridge/DmSnapshot.swift>) 的展示选择器：按字段本地接收时间选最新有效值，原版分类帧保留各类别时间；时间完全相同按稳定顺序选择本地通道。这是当前 iOS 展示规则，尚未证明等同于 Android 完整来源优先级。不同 vehicleId 不混合，有真实来源时排除演示来源。两通道车辆不同则显示最新接收状态所属车辆；暂未加入跨标识车辆映射。

展示层允许缺失、null 或无效字段回退到另一来源的有效值，并保留回退值原来的接收时间；这不是一次同步车辆采样。首页「数据来源」仅统计最终有效展示字段的获胜输入：例如 `MQTT/byd + 局域网/byd`；被覆盖或排除的 demo、其它车辆和未知字段均不贡献标签，无有效字段显示 `--`。标签中的来源为输入上报值，不证明物理来源。更新时间与两分钟过期提示仅统计快照消费的有效字段，不把车端时间或未展示字段算作新鲜度。系统时钟调整仍可能影响此墙钟判定。仅空调、门窗、胎温或告警数据也视为有数据。

离线回归 [DmSnapshotContractTest.swift](<../tools/DmSnapshotContractTest.swift>) 覆盖字段新旧、等时、跨车辆、演示隔离、别名、缺值回退、分类时间和异常数值；已接入 macOS compile-check 工作流。本轮使用已核验的 Swift 6.0.3 Linux 工具链编译生产 Models + DmSnapshot，122 项检查通过。四窗摘要对齐 Android `f2/l.Z(CarInfo)` 回退及文字分支：全部缺失或负数显示 `--`，否则严格统计正数，0 扇显示 `已关`、正数显示 `开 N 扇`；255/65535 在此分支作为正数计数。部分负数混合 0 同样显示 `已关`，只表示该算法结果，不证明四窗完整上报。Android 优先使用非空缓存 windowsOpen，缓存来源与时效尚待研究；当前 iOS 仍由逐字段合并值计算摘要。天窗文字对齐 Android 手机端：负数为未知、0 为关闭、正数为开启；负数不参与来源或新鲜度统计，允许另一来源有效值回退。18/255 的物理含义仍待核实。门锁核查确认 `doorLock=2` 在 Android 显示锁图标并走 `door_lock` 音频，非 2 隐藏图标并走解锁音频；未发现负数专用未知分支。Android 文字摘要使用独立的 `locked` 布尔值；当前 iOS 详情已按此字段显示：true 为 `已锁`、false 为 `未锁`、缺失/null/非布尔值为 `--`，不从 `doorLock` 推断文字。布尔字段参与相同的逐字段时间、车辆隔离和来源选择，false 保留为有效值；新增回归覆盖枚举冲突、类型拒收、回退时间与来源、等时优先级及 JSON false 解码。此改动仅消费实际收到的 `locked`，尚未补齐 Android 各传输格式产生该布尔字段的所有路径。原先对数组索引 24 的解释已纠正：它是槽位，不是归一化常量；解码在槽位 41 等于 2 时取 2，否则保留槽位 24。验证入口在失败时返回非零退出码；[隔离回归](<../tools/test_display_check_exit_linux.py>) 的编译失败、运行失败、编译器缺失及成功 4 项均通过，使用 stub 不代表 Apple 构建。以下为 macOS 对应命令：

```sh
xcrun swiftc -O -parse-as-library ios/VehicleBridge/Models.swift \
  ios/VehicleBridge/DmSnapshot.swift tools/DmSnapshotContractTest.swift \
  -o /tmp/dm-snapshot-test
/tmp/dm-snapshot-test
```

## 官方云会话与手动云控

扫码与静默刷新分离；已获会话保存在本应用 Keychain，摘要显示 token/口令状态、脱敏 VIN、车牌、能源类型，并分别报告车况读取与远控就绪条件。首页空调开关、17–33°C 目标温度、车窗关闭/通风和尾箱开关已接入单次确认的云控调用；即使尚未收到 MQTT/局域网车况，具备完整云控会话时仍显示入口。时长按钮保留布局并禁用。Android `Lf2/j.onClick` / `Lf2/l.s0` 确有 10/15/20/25 选择，`Lf2/q.invoke` 组装 temp/min；但厂家云 `OPENAIR` 只读取 temp（默认 22、限制 17–33），`airParams` 对温度减 16 并固定 `timeSpan=1`，尚无证据将 1 解释为分钟或档位。另一个 `BydLocal.command$2` 路径包含 min，故不能将云路径的限制扩大为所有 Android 控制路径不支持时长。当前 iOS 云路径保持固定参数，尚未实现本地时长控制。另已核对 Android 手机 DEX：`mikDmqtt` 偏好 `ctrl_confirm` 为 Boolean，默认 false；主页控制盘按 `danger || ctrl_confirm` 决定确认，开启尾箱／熄火锁车／熄火始终确认，空调开关按该偏好确认。Widget 的 3 秒二次点击为独立逻辑。当前 iOS `dm.confirmControl` 新安装默认 false，主页解锁、上锁与空调开关已读取该偏好；已有保存值继续生效。车窗／尾箱保留动作选择对话框，点击具体动作发送一次，打开尾箱仍需明确确认；钥匙专页仍使用独立确认，尚无证据证明 Android 对应专页也读取同一偏好。SwiftUI 弹窗、偏好持久化及跨页面交互尚待 Apple SDK 和设备验证。

[OfficialCloudAuthorizer.swift](<VehicleBridge/OfficialCloudAuthorizer.swift>) 的手动云控先触发车况并取得真实 requestSerial，尽力唤醒后只提交一次 remoteControl；remoteControlResult 使用控制响应 UUID 查询，单次默认最多 10 次。每次 await 后检查会话/车辆关联，actor 内控制互斥，结果未知不重发。查询恢复仅接受同 actor 最近 32 个已登记操作，重启后不恢复；无 UUID 时只报告结果未知。协议成功仍需核实车辆实际状态。

车况读取使用 `fetchVehicleStatus` 独立触发 `vehicleRealTimeRequest`，使用真实 requestSerial 有界轮询 `vehicleRealTimeResult`；仅要求有效 token 和关联车辆身份，不依赖远控所需的账户标识或云密码。读取前校验授权 ID、`resolvedVIN`、车辆 VIN 与 T-box，等待期间检查取消和会话替换；`time` 尚未生成时继续轮询。解析 EV 百分比、纯电续航、燃油百分比/续航、总里程和混动里程，并允许 `enduranceMileage` 作为 EV 续航别名。车辆展示按所选 VIN 合并官方云、MQTT 与局域网字段，保留来源和接收新鲜度；云车况可用状态与云控就绪状态分别展示，旧授权响应不会覆盖新请求状态。测试以 Linux 透明加密/会话替身覆盖这些协议合同；云端字段及实际车辆回报仍需在原生网络环境核验。

车辆页在重新选中、回到前台或从钥匙授权页返回时刷新 Keychain 会话摘要；Keychain 成功保存/删除也会发出不含身份或密钥的进程内通知触发重读。钥匙页离开时取消当前扫码／静默刷新任务，使用任务代数丢弃旧流程事件；单一 AsyncStream 消费者按顺序更新 UI，会话存在性异步读取也按代数丢弃旧结果。授权 ID、车辆关联或可控条件变化会清空旧回执、确认选择与提示，并取消旧任务、递增本地任务代数。已发起的有界回执查询跨标签切换继续等待，系统挂起或退出进程仍可能中断，页面不会因此重发控制 POST。旧任务只向匹配的当前授权/车辆写回结果。钥匙页确认框支持交互关闭并清除待选命令。这些 SwiftUI 生命周期行为尚待 Xcode 与设备验证。

[OfficialCloudControlContractTest.swift](<../tools/OfficialCloudControlContractTest.swift>) 的 26 组模拟传输检查已在 Linux 编译、运行通过，覆盖参数、UUID、脱敏、状态、发送歧义、轮询、取消、身份变更和并发互斥，以及 POST 挂起期间的取消/清除/会话变化、迟到回执不回填历史、完整会话就绪条件、仅遥测令牌会话、真实 requestSerial 轮询及字段映射、VIN/objective 冲突拦截和排队遥测取消/恢复。授权回归覆盖校时、二维码、扫码状态和 token 请求挂起时取消后晚到成功／失败，以及静默刷新时同 ID token 替换、会话删除和 token 保存后立即被外部替换／清除。此路径编译生产 Authorizer/Types/请求适配器，并注入透明测试加密与会话读写器，不执行 Apple Crypto、Keychain 或真实网络。macOS 工作流已配置原生 codec + crypto 的同一测试，尚待运行。结果见 [云控测试记录](<../tools/official-cloud-control-contract-results.json>)。

授权与静默刷新在网络等待后检查取消、任务代数与完整已存会话快照；token 保存成功后固定使用本次实际保存的 revision 快照作为后续材料刷新基线。默认生产实例共享 `OfficialCloudSessionStore`，同步锁内完成完整值／store 身份／revision 比较与保存；清除空会话或删除失败也推进 revision，使旧任务失效。通知在解锁后发送。新增回归覆盖两个 actor 的 token／材料竞争、nil→clear→nil ABA、失败 CAS 零保存／零通知、32 个并发 CAS 仅一次成功、通知重入与 backend 保存失败中止。此保证限于同一进程和共享 store：旧 loader/saver 注入各有独立包装，多实例自定义 backend 应显式共享 `sessionStore`；跨进程或 extension 直接写 Keychain 不受此锁协调。材料入队与共享会话之间仍无原子关联保证，Apple Keychain 行为待原生验证。

HUD 未接入真实导航或音乐，改为缺失提示；云动态车况、Android 全部路由与 Legacy/KA、自动控车、完整 UI 逐屏比对、iOS 原生构建/安装及实车闭环仍待完成。当前 dist 中旧包不代表本轮源码构建结果。

## 钥匙诊断查看与分享

用户页「运行日志」现读取已有 `VehicleKeyModel.diagnosticText`，展示当前钥匙状态、GATT 清单及内存脱敏事件，支持文本选择和系统分享。「导出诊断日志」也接入同一文本分享；分享入口复用设置行的非按钮标签，避免嵌套按钮。诊断标题从安装 bundle 读取版本和 build。此入口没有新增蓝牙连接或命令，也未接入 MQTT 收发历史或持久日志；重启后的事件重新记录。Swift 语法解析通过，系统分享面板、事件刷新与 Objective-C/UIKit 路径尚待 Apple SDK 和设备验证。

## 设置页状态真实性

用户页 MQTT 行复用传输层 `Status.text`，分别呈现未连接、连接中、已连接并订阅、错误和断开原因。关于入口读取当前 bundle 版本。安卓后台常驻在此 iOS 工程尚无执行后端，原本仅保存本地开关却显示「守护中」的入口改为「待接入」说明页；历史 `dm.keepAlive` 偏好不再用于运行状态判断。通知托管也标为待接入，示例应用开关和全选禁用，页面明确尚未读取或转发其他应用通知。保留对应页面布局；这些修正不等于已移植后台服务或通知转发。SwiftUI 实际显示仍待 Apple SDK 与设备验证。

## 当前源码的构建状态（2026-12-14）

本轮最新运行 `bash tools/build_ios_review.sh`，于 preflight 阶段停止：当前 Windows/WSL 缺少 `xcrun` 与 `xcodebuild`，因此没有进入契约测试、Xcode 编译、archive 或 IPA 打包。失败记录见 [build-failure.json](<build-review/20261214T040919Z-5214/build-failure.json>)，其中 `failed_stage=preflight`、`exit_code=2`；对应当前输入哈希见 [source-manifest.json](<build-review/20261214T040919Z-5214/source-manifest.json>)。构建脚本先记录输入哈希，再检查工具，因此预检失败也可追溯本轮源码。三项模拟失败路径与 19 项 IPA 校验器测试通过；这些测试不构成 Apple 编译或可安装二进制。远程 Host 发现仍返回 `REMOTE_DISCOVERY_FAILED`，没有获得可用的 Apple 构建节点。

在已选定 Xcode 的 Mac 上，从工程根目录运行 `bash tools/build_ios_review.sh`，成功后输出原生契约、模拟器构建、设备归档及未签名 IPA 校验记录。未签名 IPA 后续仍需签名和安装验证。当前未交付本轮源码生成的 IPA；Apple SDK 编译、签名、安装、后台行为与实车验证均待完成。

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
| Swift 车况展示 | 122 checks | 生产 Models + DmSnapshot 的字段合并、来源标识、告警灯、Android 四窗/天窗文字回退及独立 locked 布尔门锁摘要 |
| Swift MQTT | 204 assertions | Foundation 提取版解析合同；未运行 Combine 网络客户端 |
| Swift 车机配对 | 106 assertions | 生产配对逻辑与 Foundation 支持代码 |
| Swift LocalFrames | 12 groups | 生产局域网帧边界与输入校验 |
| Swift WatchCloud | 20 checks | Linux C codec + Swift 适配器；非 Apple Crypto 路径 |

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
