# 双端功能状态与云打包前验收

更新：2026-12-19。目标为 iOS 版迪联管家与精简车机 APK。目标车辆：2021 款宋 PLUS DM-i，原厂离线蓝牙钥匙已开通。架构及原始证据见 [双端架构](<DUAL-APP-ARCHITECTURE.md>)。

## 关键事实

- 官方授权二维码由**手机迪联管家显示，比亚迪官方 App 扫描并确认**。同次会话用于官方云车况、云远控和蓝牙材料获取。
- 车机 MQTT 配置二维码由车机显示、手机导入，与官方授权分别处理。
- 最终手机产品为原生 iOS；现有 Android 手机诊断模块用于分析和车辆联调。
- 车机模块当前为 1.1.0 / code 2；iOS 应用版本为 0.3.2 / build 18；Android 诊断 Gradle 仍为 0.1.0 / code 1。

## 2026-12-18 接续修复记录

- iOS 新增 `VehicleLegacyCodec`，复用 `LegacyKeyCore`/`LegacyKeyProtocol.c` 接入 Legacy/KA 的唤醒、版本、KA、用户/密码、认证与控制回执状态机。
- Legacy KA 参数改为每次会话安全随机生成两个不同 16 位素数和指数，不再使用离线测试常量 101/307/19。
- Keychain 增加 `SKL1` Legacy 凭据记录，保存 11 位 UID 与 14 字节派生密码；与原有 `SKB1` DK 记录分开，连接时校验钥匙族与目标协议一致。
- Legacy 控制序号使用独立持久事务记录，写前消费并保留待现场核对状态；不混用 DK counter。
- 数字钥匙页增加云端 DK 的 keyNumber 输入和绑定按钮、云端 Legacy 绑定按钮；钥匙页增加 Legacy 目标配置自动生成入口。
- `Info.plist` 增加 `bluetooth-central` 后台模式；BLE central 使用恢复标识并在启动时按历史使用情况创建；实现 `willRestoreState` 并撤销恢复连接，不沿用认证；进入后台仅保留已认证且空闲的连接接收通知，不扫描、不认证、不发命令。
- DK `0x3D` 状态帧现在从 `VehicleVerifiedCodec` 完整传经 `SKBLEManager.vehicleStatusObservation`/`onVehicleStatus` 到模型和界面，显示门盖、门锁、原始档位值和观测年龄；Legacy/KA 不再复用 DK 的 `0x3D` 解析器。`SKCoordinator` 增加新鲜状态门禁辅助函数，但 `automationSendEnabled` 仍为 `NO`，自动发送未启用。
- 新增 CN 账号密码登录链源码：`BydWbsk`（白盒分块/CBC/信封）、`BydHash`/`BydAES`/`BydLoginCrypto`（MD5/SHA1 混合签名、双 MD5 密码密钥、AES-256-CBC）、`BydAccountLogin`（与原版同顺序构造登录内层/外层 JSON、签名、checkcode、解析响应）以及 `BydAccountLoginClient`（单次 `/app/auth/login` POST 与签名 token 请求外壳）。用户页新增 `DmAccountLoginView`，只在点击时提交，不保存账号密码。
- 云端空调继续采用已恢复的 `WatchCloud.remoteControl` 契约（`timeSpan=1`）；`BydCar.acParams` 的 20 分钟默认/循环模式/预约属于账号密码 SDK 的另一条路径，暂未合并进现有扫码云控制界面。
- 2026-12-18 雷电模拟器实测 Android 迪联管家 `1.26.1208`：当前页面显示“宋PLUS DM-i”、车牌、纯电/油量/续航、总里程、HEV 里程、总能耗及门锁/车窗/车门状态；当实例处于离线缓存时，顶部明确标记“仅可查看最后上报数据”，报表近 30 天的耗电量、用油量、行驶里程、HEV 里程、综合电耗和综合油耗均显示 `--`。Android `EnergyCardView` 的主卡绑定字段为 `totalMile`、`hevMile`、`costInfo`，详情页另支持 `energyConsumption`/`totalConsumption` 等原始键；没有有效原始回包时，iOS 保持 `--`，不把缓存或 0 推断成实时值。
- iOS 现按 Android `WatchCloud.brief` 的顺序，在车型/车牌缺失时补查 `vehicleInfo`，再回退 `watchBlueInfo`，覆盖 `autoPlate`、`plateNo`、`vehicleName`、`seriesName`、`autoType`、`vehicleBrand`、`brandName` 等候选键，并通过会话 CAS 保存；能量卡增加已知门锁、车窗、天窗摘要。
- iOS 继续同步 Android `dmqtt_live_last_v2` 的合并状态字段：云端车况可解析 `engineOn`、`locked`、`windowsOpen`、`doorOpen`、`charging` 和 `consumption`/`totalConsumption`；能量主卡展示总能耗、发动机/充电状态、门锁、车窗和车门摘要，车况详情同步显示这些字段。缓存编解码兼容新增字段。
- 2026-12-19 本轮离线回归：Swift 全量语法解析通过；官方云端契约 46 组、快照契约 125 项断言、车辆字段回归 22 项通过。
- 2026-12-19 对照 Android `WatchCloud.brief` 和 `getStatusNow`：iOS 在实时车况结果后追加同源状态详情补查，接入四轮胎压、四轮胎温、车内/车外温度、车内湿度、ABS/EPS/ESP/SRS/SVS 和 warnings；Android 轮胎、环境与健康字段回归通过。
- 2026-12-19 车辆控制卡片新增蓝牙/云端通道选择：解锁、上锁、车窗、尾箱按所选通道路由；空调、闪灯、寻车等云端动作保留云控回执链路。
- 2026-12-19 官方 App 登录导致 9001 会话失效时，iOS 保留最后一次按 VIN 的只读快照，显示明确的“云会话已失效/仅可查看”状态并关闭云控；重新扫码后恢复实时读取。
- 2026-12-19 对照雷电模拟器 Android 1.26.1208 的车辆页与源码布局，iOS 车辆页按安卓实机调整为：更新时间行、双列电量/油量进度能量卡、临时下车开关、2×5 车辆控制网格（解锁/锁车/关车窗/车窗透气/开后备箱/关后备箱/闪灯/寻车/熄火锁车/熄火）、蓝牙优先/仅云端通道选择、报表入口、远程空调时长条，以及环境与健康（车外温/车内温/车内湿度/坡度/电池健康/近 50 km/自检）和四轮胎压大数字卡片布局。
- 2026-12-19 iOS 更多控制页按安卓实机重排为温度（16–30°C）、风量（1–7 档）、模式（制冷/制热/通风）、循环（内循环/外循环）四块；蓝牙页新增蓝牙信号波形卡、进入/离开阈值线和当前 RSSI，消息页改为安卓单字图标与五类卡片，用户页改为在线车辆头卡、车辆数量、已授权、车牌和车辆名称布局。
- 2026-12-19 远程构建 run `50499091713`：macOS 15 / Xcode 编译、模拟器构建、设备归档、未签名 IPA 结构校验全部通过；IPA SHA-256 `744a84829754663954e3392dca64bfde5d25d374a17a1f2198bc40b853a49bf4`。
- 2026-12-20 对模拟器内加固版 Android `com.miktone.dmqtt` 做运行时内存扫描，导出 56 个 DEX 候选；主业务 DEX 含 2463 个类、15372 个方法、19337 条字符串，并用 androguard 反编译 `MoreControlActivity`、回调、`BydKeyCodes`、`y1.g` 命令分发器、MQTT/UDP 发送实现。完整盘点见 [Android 逆向与功能对齐报告](<ANDROID-FEATURE-ALIGNMENT.md>)。
- 2026-12-20 iOS 按 Android 原版 `车辆ID联动=命令` 局域网 UDP 协议新增命令通道：`LocalHeadUnitTextCommand` 负责格式和 60000 字节/换行边界，`LocalHeadUnitLink.sendCommand()` 和 `LocalVehicleModel.sendCommand()` 负责发送与状态记录。更多控制新增空调（温度/风量/模式/循环/前后除霜/主驾副驾座椅）、四窗俯视图与单窗开半开合、天窗、遮阳帘、一键全开/半开/全关与通风组合、媒体播放/音量、屏控上一页/截图/下一页和自定义指令新建/保存/删除/执行。
- 2026-12-20 新增 `tools/LocalHeadUnitCommandContractTest.swift`，验证 Android 文本命令字节、CRLF 拒绝、长度限制、车辆 ID、空调摘要、车窗/音量/媒体/座椅命令和组合 wire 命令，共 18 项通过。
- 2026-12-20 修复 UI 重排导致车辆身份信息退化为能量卡副标题、无实时车况时仅显示“云端车辆 / 云端已授权”的问题：首页新增独立车辆身份卡，无论是否有车况都明确显示车型、车牌、VIN、关联身份、能源类型、品牌和授权状态；数据仍来自 `getVehicleInfo` 缺项时 `getWatchBlueInfo` 补查及 CAS 会话保存。
- 2026-12-20 修复截图车况数值回归：Android 模拟器真实快照为电量 26%、纯电续航 22 km、油量 42%、燃油续航 474 km、总里程 55194 km、HEV 里程 24937 km；iOS 因优先读取归一化字段的 0 占位，导致电量/油量/续航/总里程显示 0，仅 HEV 正常。现对电量、续航、油量、总里程、HEV 使用“优先有效非零、全零才保留 0”的解析，并在 `getStatusNow` 合并时避免 0 占位压住补充详情真实值；原有通用数值解析保留合法 0（空调、胎压、门窗）。新增两组真实回包/嵌套 0 占位回归，云端契约 48 组通过。
- 2026-12-20 Android 场景功能已接入 iOS：新增 `DmSceneModel.swift` 与 `DmSceneView.swift`，按 Android `dmqtt_scenes/items` 保存 `name/group/state/delayTime/runDelayTime/runTask/runNotTask/conditions`，支持新增/编辑/删除、79 种条件类型与 6 种比较符、条件满足/不满足动作、运行间隔规则；同步使用 Android 原版 `车辆ID同步=<Base64(AES-ECB(场景JSON))>`、密钥 `MDizc0l1p5wyumv=`，并通过局域网 UDP 命令通道提交。`BydAES` 新增 ECB 加密解密。
- 2026-12-20 新增 `tools/SceneSyncContractTest.swift`，验证 Android 场景 JSON 结构、AES-ECB 往返、同步命令前缀和任务/比较枚举序号，共 4 项通过。
- 2026-12-20 车况数值修复后最终远程构建 run `50568595910`：场景契约 4 项、本地命令契约 18 项、官方云端契约 48 组、快照契约 125 项、模拟器构建、设备归档和 IPA 结构全部通过；IPA SHA-256 `2b836a7a001ff58086e20ccd841fcb6e753bd93ff8f61c06fcb7154d4f6b64f6`。
- 2026-12-20 车辆信息卡修复后最终远程构建 run `50563986397`：场景契约 4 项、本地命令契约 18 项、官方云端契约 46 组、快照契约 125 项、模拟器构建、设备归档和 IPA 结构全部通过；IPA SHA-256 `a2cdd4478e659c68cc962a0d7b4c9cfb892d8e3235c08857e46b9fff4fb51872`。
- 2026-12-20 最终远程构建 run `50562570812`：场景契约 4 项、本地命令契约 18 项、官方云端契约 46 组、快照契约 125 项、模拟器构建、设备归档和 IPA 结构全部通过；IPA SHA-256 `845e31c27e3a8234a33601a3f33cc597b8f172eb4191366c008bad77fc058295`。
- 2026-12-20 最终远程构建 run `50516441392`：本地命令契约 18 项、官方云端契约 46 组、快照契约 125 项、模拟器构建、设备归档和 IPA 结构全部通过；IPA SHA-256 `35ecfaf8dd804e84ca52793f66a0bbc8c71cb65131017cae5cda855e5ecd0a62`。
- 2026-12-19 UI 对齐后远程构建 run `50507249876`：macOS 15 / Xcode 编译、模拟器构建、设备归档、未签名 IPA 结构校验全部通过；官方云端契约 46 组、快照契约 125 项、车辆字段回归 22 项全部通过；IPA SHA-256 `d71b3be047f7cc87333023ebebff33e035df8e402dea4ee1cbc2aa91d7e1f7e3`。
- 2026-12-19 核对 `business:9001`：服务端说明“已在其他手表设备登录”表示当前云会话被其他手表设备顶替。Android `WatchQrService.clearSession()` 会清除本地会话；iOS 新增同一处理，`OfficialCloudIssue.isCloudSessionSuperseded` 触发会话清除，车辆页丢弃旧读数并显示“重新扫码授权”入口，授权页显示明确的会话失效提示。9001 回归测试已加入。
- 2026-12-19 进一步定位：模拟器内 Android `CoreService` 每 5 分钟仍用旧会话请求云端并持续返回 9001，根因是应用“后台守护运行”开关开启。模拟器中已关闭该开关，确认 `CoreService` 不再运行且旧会话不再定时请求；iOS 将 9001 清理统一到通用 `request`、`refreshVehicleIdentity`、`refreshSilently`、`refreshMaterials`、控制请求与回执路径，避免旧任务把旧会话/旧资料写回。云端契约测试现为 46 组。

## 功能清单

| 功能 | 已恢复或已实现 | 当前验证范围 | 后续完成项 |
| --- | --- | --- | --- |
| 官方 App 扫码授权 | 手机出码、轮询、Token、材料与会话保存的原路径已恢复；iOS 授权、Token 与材料获取已实现；9001 会话被其他手表顶替时清除失效会话 | DEX 字节码与 UI 文案；离线契约 42 组通过；加密有限离线向量 | 真实会话、真实 App 扫码与账号/车型验收 |
| 账号密码登录（CN） | 登录内层/外层请求、双 MD5 AES、SHA1 混合签名、checkcode、Wbsk 信封、响应 token 解析、单次 POST 客户端与用户页入口已实现 | BydWbsk 12 组离线向量；登录请求/响应向量；客户端 Mock URL/请求头/信封/响应解析 | 接入真实 `/app/auth/login`、后续车辆列表/蓝牙钥匙材料同步与真实服务端兼容性验收 |
| 官方云车况 | 共享会话恢复、查询与结果接口已恢复；iOS 请求与轮询已实现；实时结果后追加 Android 同源 `getStatusNow` 详情补查，补齐轮胎、环境与健康字段；车型/车牌/品牌在摘要缺失时补查 `vehicleInfo`/`watchBlueInfo` 并 CAS 持久化；9001 会话被其他手表顶替时清理会话；电量/续航/油量/里程优先有效非零值，避免 0 占位覆盖 | 官方云端契约 48 组通过；雷电模拟器 Android 1.26.1208 离线缓存 UI 对照 | 真实账号/车型实测，观察实时状态刷新与缓存时效 |
| 官方云远控 | 唤醒、控制密码、请求序列、命令和结果轮询已恢复；iOS 远控实现已接入 | 原动作映射与调用路径；离线契约；9001 会话失效时丢弃旧车况并要求重新扫码；空调参数保持 `WatchCloud` 固定 `timeSpan=1` | 权限与车辆真实结果验证；账号 SDK 的预约/循环参数暂未并入 |
| 精简车机 OEM 采集 | BYDAutoManager 反射读取；补齐 SOC、门窗、轮胎与空调字段 | 生产 adapter 的 fixture 与车机模块构建分别记录 | 实际车机 OEM 权限、运行时 ID/车型、单位校准 |
| 原四类车况兼容 | 能量、车辆、车速、空调的原始标题/JSON 已恢复；iOS 解析与聚合已实现 | 原 builder、parser 与样例对照；Swift 原生测试待执行 | Xcode 编译、真实双端消息 |
| 车机配对二维码 | 加密导入器、字段与主题方向已恢复；精简端 PairingConfig/PairingQr 已实现 | 静态手机导入与运行配置；生产配对/QR 2900 字节解码回环通过 | 精简端生成、iOS 扫描/导入与连接状态 |
| 手机与车机双向 MQTT | 原收发主题反转、订阅和目标命令格式已确认；精简端双向订阅/回执已实现 | 生产发布器回环 155 断言通过，实际双端尚待验证 | SUBSCRIBE/PUBLISH 两端接通、目标路由、命令响应 |
| 局域网通信 | UDP 端口和 TCP 方向已确认；手机 TCP 监听 5366、车机主动连接，UDP 手机收 19321/车机收 19323 | JVM loopback 25/25 通过；iOS Network 实现已入工程并接入概览入口 | iOS 原生编译、局域网权限、休眠与重连、真实手机收包 |
| BLE 诊断 | 手选设备、只读 GATT 结构、JSON 导出 | 既有 Android 构建与 iOS 源码/工程检查 | iPhone/Android 真机、实际车辆目标确认 |
| DK 本地钥匙 | 严格 DK 核心、写前 counter/pending、手动认证/单次控制的软件路径；云端 keyNumber 绑定入口已接通；`0x3D` 状态观测可显示 | 历史离线向量与状态机；C 协议 992851 断言 | Xcode 编译、真实认证、计数同步和实际门锁 |
| Legacy/KA 钥匙 | Swift adapter、Keychain `SKL1`、BLE 状态机、独立序号事务、随机 KA 参数、云材料绑定和目标自动生成均已接入 | 离线 C 核心 2548 断言、Swift 语法解析、云端契约 35 组 | Xcode 编译、iPhone 真机握手、实车控制验证；实车行为待验收 |
| 后台 BLE | `bluetooth-central`、恢复标识、`willRestoreState`、已认证空闲连接通知后台保留 | Swift 语法与 plist 结构检查 | Xcode 真机后台切换、被系统回收/重新拉起验证 |
| 靠近/离开设置 | 双阈值、稳定窗口、冷却、暂停/恢复和预览已实现；车辆状态帧可显示门盖/门锁/原始档位值 | C 自动化 44 测试 236564 检查、策略 97 检查、预览 33 检查 | 真实锁态/门盖/停车条件、命令事务关联与自动执行接入；iOS 自动发送仍关闭 |
| 事件与执行记录 | 协议 ACK、未知结果、计数记录与现场核对分别表示 | 既有状态机和源码审查 | 与云/车机/BLE 的新车况关联、真实操作验收 |
| iOS 编译与安装 | Xcode 模拟器构建与 iOS 设备归档已通过 | GitHub Actions run `50568595910`；build 18 unsigned IPA 结构校验通过 | 签名、iPhone 安装与实车验证 |
| 云打包 | 0.3.2 / build 18 未签名 IPA 已远程生成 | macOS 15 / Xcode 16.4；模拟器构建、设备归档、IPA 结构校验均通过；run `50568595910`；SHA-256 `2b836a7a001ff58086e20ccd841fcb6e753bd93ff8f61c06fcb7154d4f6b64f6` | 配置签名材料后签名、iPhone 安装与车辆验证 |

## 完成标准

1. 每项截图功能落实到手机端、车机端、官方云或本地 BLE 的具体实现，并记录相互依赖。
2. 新双端完成配对、收发、按车聚合、查询与必要命令；原样本 `/carInfo` 与手机主订阅之间尚缺的运行配置证据保留说明。
3. 官方扫码完成真实 Token 换取和会话验证；云查询、云命令及 BLE 材料各有独立成功状态。
4. 目标车机确认 OEM 权限、原始 ID、字段值和单位；iPhone 完成 CoreBluetooth、Keychain 与前后台联调。
5. 认证、协议回包、车况变化和车辆实际动作分别核实。自动策略接入真实条件并完成设备验收。
6. 最后开展云签名、打包和安装分发。离线测试、APK 构建和源码 ZIP 各自有明确的证明范围。

早期验证原件保留在 [原验证记录](<VALIDATION.md>)、[MQTT 检查](<MQTT-REMOTE-VALIDATION.md>) 与 [手机诊断 0.1.0 验证](<VALIDATION-PHONE-0.1.0.md>)。这些历史记录按当时源码和执行范围阅读。
