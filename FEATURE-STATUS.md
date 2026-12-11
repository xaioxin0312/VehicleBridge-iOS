# 双端功能状态与云打包前验收

更新：2026-12-11。目标为 iOS 版迪联管家与精简车机 APK。目标车辆：2021 款宋 PLUS DM-i，原厂离线蓝牙钥匙已开通。架构及原始证据见 [双端架构](<DUAL-APP-ARCHITECTURE.md>)。

## 关键事实

- 官方授权二维码由**手机迪联管家显示，比亚迪官方 App 扫描并确认**。同次会话用于官方云车况、云远控和蓝牙材料获取。
- 车机 MQTT 配置二维码由车机显示、手机导入，与官方授权分别处理。
- 最终手机产品为原生 iOS；现有 Android 手机诊断模块用于分析和车辆联调。
- 车机模块当前为 1.1.0 / code 2；iOS 源码为 0.2.0 / build 2；Android 诊断 Gradle 仍为 0.1.0 / code 1。版本声明、历史 APK 与当前源码分别核对。

## 2026-12-11 接续修复记录

- iOS 工程补齐 13 个源文件引用（云服务基础、局域网、Legacy/KA、官方 BLE 材料），`check_structure` 由「missing 13」转为 30 个源成员全通过；局域网页面接入概览入口。
- 修复 `OfficialCloudTypes.swift` 中 `utsname.machine` 的闭包内重叠读写隐患。
- 收紧车机 `HeadUnitSnapshot` envelope：source 仅接受 `byd|demo`，timestamp 上限 253402300799999，metrics/raw/diagnostics 类型错误拒绝。
- `tools/headunit-pairing/run.ps1 -CompileAndroid` 补入 `LocalTcpFrames`/`LocalHeadUnitLink`，窄 Android 编译恢复为当前源码证据。
- 本机离线基线：LAN 25/25；MQTT 配对 155/136 断言；OEM fixture 537/573 断言；全部通过。全量 `assembleDebug lintDebug` 已成功：debug APK `app/build/outputs/apk/debug/app-debug.apk`，lint 0 error。构建链修正：zxing 改本地 jar、`MainActivity` 两个硬编码 `setId` 改 `View.generateViewId()`。

## 功能清单

| 功能 | 已恢复或已实现 | 当前验证范围 | 后续完成项 |
| --- | --- | --- | --- |
| 官方 App 扫码授权 | 手机出码、轮询、Token、材料与会话保存的原路径已恢复 | DEX 字节码与 UI 文案；加密有限离线向量 | 可移植完整外层包装、iOS 授权页面与状态机、真实会话 |
| 官方云车况 | 共享会话恢复、查询与结果接口已恢复 | 静态调用路径 | iOS 请求与轮询、会话失效、账号/车型实测 |
| 官方云远控 | 唤醒、控制密码、请求序列、命令和结果轮询已恢复 | 原动作映射与调用路径；权限尚待真实核实 | iOS 端实现和车辆结果验证 |
| 精简车机 OEM 采集 | BYDAutoManager 反射读取；补齐 SOC、门窗、轮胎与空调字段 | 生产 adapter 的 fixture 与车机模块构建分别记录 | 实际车机 OEM 权限、运行时 ID/车型、单位校准 |
| 原四类车况兼容 | 能量、车辆、车速、空调的原始标题/JSON 已恢复；iOS 解析与聚合修正中 | 原 builder、parser 与样例对照；Swift 原生测试待执行 | Xcode 编译、真实双端消息 |
| 车机配对二维码 | 加密导入器、字段与主题方向已恢复；精简端 PairingConfig/PairingQr 已实现 | 静态手机导入与运行配置；生产配对/QR 2900 字节解码回环通过 | 精简端生成、iOS 扫描/导入与连接状态 |
| 手机与车机双向 MQTT | 原收发主题反转、订阅和目标命令格式已确认；精简端双向订阅/回执已实现 | 生产发布器回环 155 断言通过，实际双端尚待验证 | SUBSCRIBE/PUBLISH 两端接通、目标路由、命令响应 |
| 局域网通信 | UDP 端口和 TCP 方向已确认；手机 TCP 监听 5366、车机主动连接，UDP 手机收 19321/车机收 19323 | JVM loopback 25/25 通过；iOS Network 实现已入工程并接入概览入口 | iOS 原生编译、局域网权限、休眠与重连、真实手机收包 |
| BLE 诊断 | 手选设备、只读 GATT 结构、JSON 导出 | 既有 Android 构建与 iOS 源码/工程检查 | iPhone/Android 真机、实际车辆目标确认 |
| DK 本地钥匙 | 严格 DK 核心、写前 counter/pending、手动认证/单次控制的软件路径 | 历史离线向量与状态机；实际 iOS runtime 待测 | 接通官方材料来源、真实认证、计数同步和实际门锁 |
| Legacy/KA 钥匙 | 原材料字段和协议识别路径已恢复 | 静态证据 | 完整平台实现与车辆验证 |
| 靠近/离开设置 | 双阈值、稳定窗口、冷却、暂停/恢复和预览 | 历史合成场景与当前源码检查 | 真实锁态/门盖/停车条件、后台与自动执行接入 |
| 事件与执行记录 | 协议 ACK、未知结果、计数记录与现场核对分别表示 | 既有状态机和源码审查 | 与云/车机/BLE 的新车况关联、真实操作验收 |
| iOS 编译与安装 | Xcode 源码工程 | Windows 仅作源码和工程结构检查 | Mac/Xcode 编译、签名、iPhone 安装 |
| 云打包 | 尚未启动 | 无云构建记录 | 用户要求的功能和设备验收完成后执行 |

## 完成标准

1. 每项截图功能落实到手机端、车机端、官方云或本地 BLE 的具体实现，并记录相互依赖。
2. 新双端完成配对、收发、按车聚合、查询与必要命令；原样本 `/carInfo` 与手机主订阅之间尚缺的运行配置证据保留说明。
3. 官方扫码完成真实 Token 换取和会话验证；云查询、云命令及 BLE 材料各有独立成功状态。
4. 目标车机确认 OEM 权限、原始 ID、字段值和单位；iPhone 完成 CoreBluetooth、Keychain 与前后台联调。
5. 认证、协议回包、车况变化和车辆实际动作分别核实。自动策略接入真实条件并完成设备验收。
6. 最后开展云签名、打包和安装分发。离线测试、APK 构建和源码 ZIP 各自有明确的证明范围。

早期验证原件保留在 [原验证记录](<VALIDATION.md>)、[MQTT 检查](<MQTT-REMOTE-VALIDATION.md>) 与 [手机诊断 0.1.0 验证](<VALIDATION-PHONE-0.1.0.md>)。这些历史记录按当时源码和执行范围阅读。
