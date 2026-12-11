# iOS 迪联管家与精简车机端：架构与证据

更新：2026-12-11。目标车辆为 2021 款宋 PLUS DM-i，原厂蓝牙钥匙已开通且可离线使用。本文定义当前产品目标；早期 MQTT 查看器和手工 DK 导入属于已有实验模块。

## 1. 产品就是两个配套应用

| 应用 | 安装位置 | 应承担的功能 |
| --- | --- | --- |
| iOS 版迪联管家 | iPhone | 车辆概览、车机配对与双向通信、官方 App 扫码授权、官方云车况与远控、本地蓝牙钥匙、截图中的设置与记录 |
| 精简车机 APK | Android 车机 | 从 1111 恢复的 OEM 取数、必要车机命令执行、手机通信、配对配置、最小设置与诊断 |

精简车机端以已恢复的业务和协议重建独立应用。原应用的完整桌面、媒体界面和与目标功能无关的插件不属于精简端的必需依赖。iOS 按相同业务与协议重写平台实现；Android DEX/JNI 与 Android 服务调用需分别移植。

参考样本：

- 手机端 `com.miktone.dmqtt`，迪联管家 1.26.1208 / code 28；见 [手机 APK 清单](<../vehicle-app-review-20261208/android-analysis/AndroidManifest.xml:1>)。
- 车机端 `com.miktone.dilauncher`，2.6.1205.126.66 / code 11；见 [车机报告](<../vehicle-app-review-20261208/remote-path-review/report.md:11>)。

## 2. 官方扫码发生在手机端

**手机迪联管家显示二维码，由比亚迪官方 App 扫描并确认。**

代码证据同时包含 UI 文案和二维码构造：

- [QrAuthUi.show](<../vehicle-app-review-20261208/phone-key-recovery/phone-binding-ui-disassembly.txt:1318>)：`请用「厂家官方 App」扫描下方二维码，并在手机上点「确认授权」`。
- [WatchQrService.flow](<../vehicle-app-review-20261208/phone-key-recovery/phone-cloud-disassembly.txt:9733>)：二维码为 `watchQRCode://yangwang=SEC_PRE<uuid>`。
- [同方法状态推进](<../vehicle-app-review-20261208/phone-key-recovery/phone-cloud-disassembly.txt:9832>)：手机轮询后检查 `appChannel`，再换取 Token。

```text
手机端请求 createQrCode
  → 手机显示授权二维码
  → 官方 App 扫码、确认
  → 手机轮询 getQRCodeStatus
  → appChannel 就绪
  → getToken
  → getVehicleInfo + getWatchBlueInfo
  → 保存厂家云会话、车辆信息及蓝牙材料
```

现有调用路径每轮约 110 秒、轮询间隔 2500 ms、最多 6 轮；Token 与材料获取各有有限重试。`codeStatus` 是日志字段，单看某个状态码不足以替代 `appChannel` 检查。新应用应分别记录云会话成功与蓝牙材料成功，保留原流程在材料识别失败时提前退出的差异。

扫码取得的会话同时服务于官方云车况、云远控和蓝牙材料获取：[saveKey](<../vehicle-app-review-20261208/phone-key-recovery/phone-cloud-disassembly.txt:11141>) 保存 `ble_watch_session`，[WatchCloud.client](<../vehicle-app-review-20261208/phone-key-recovery/phone-cloud-disassembly.txt:7385>) 从同一项恢复客户端；`brief` 与 `command` 使用该客户端。

## 3. 车机配对二维码是另一条链

车机出示 MQTT 配置二维码，手机扫描导入。它携带 Broker、账号、主题等设置，与官方 App 扫码会话各自独立。

手机 [MQTT 导入器](<../vehicle-app-review-20261208/pair-transport-audit/com_miktone_dmqtt_ui_settings_a.dexasm.txt:11>) 的结构为：Base64 → AES/ECB/PKCS5Padding → UTF-8 JSON → 检查 `app=difzm` → 导入 `mqtt_cfg` 或 `mqtt_crt`。兼容旧版 `type` 为空且带 `ip` 的配置。

| 二维码字段 | 原持久化设置 | 手机运行时方向 |
| --- | --- | --- |
| `ip` / `port` | `mqttIp` / `mqttPort` | Broker，端口默认 1883 |
| `user` / `pwd` | `mqttUser` / `mqttPwd` | 连接凭据 |
| `topic` | `mqttTopic` | 手机发布，车机接收 |
| `send` | `sendTopic` | 手机接收，车机发布 |
| `ssl` | `mqttMode` | 连接模式 |

手机 [运行配置](<../vehicle-app-review-20261208/pair-transport-audit/y1_r.dexasm.txt:555>) 对收发方向做了反转。普通模式的订阅还包括接收主题加 `C` 的变体及 `/carChet`；相同或空主题存在回退逻辑。新应用的内部字段应显式命名为 `fromHeadUnitTopic` 与 `toHeadUnitTopic`，导入时转换原字段。

手机命令包含目标标识，格式为 `<currentCarFull>联动=<cmd>`，并按连接状态选择 MQTT 或 UDP。UDP 发送端口 19323、接收端口 19321；收到任意数据报后 25 秒内的在线标志并非逐车辆认证。TCP 路径中，[手机是监听 5366 的服务器](<../vehicle-app-review-20261208/pair-transport-audit/y1_c.dexasm.txt:14>)，[1111 是主动连接手机 IP:5366 的客户端](<../vehicle-app-review-20261208/decrypted-mqtt-review/mqtt-full-methods.txt:10536>)。手机 TCP 处理器会把 `★★★` 消息送入相同车况聚合器，同时处理设备上线与 HUD 消息；这条路径需纳入 iOS 局域网及后台设计。

TCP 启动受组合设置影响：初始化先按 `tcpConnectMode`（默认 true）启动或停止，再处理 HUD 设置；`hudSwitch` 默认 false 的分支会停止 TCP/Classic BT，开启后按 `hudRecvMode=tcp/bt/all` 选择通道。`udpSwitch` 未保存时继承 `tcpConnectMode`。原设置并不保证 TCP 常驻；具体 socket 状态还需运行核验，见 [启动门控审计](<../vehicle-app-review-20261208/pair-transport-audit/report.md:144>)。普通目标命令已证 MQTT/UDP 分支，文本推送另有 TCP→MQTT→UDP 顺序，两者分别处理。

`<carFull>联动=车辆状态` 是已恢复的目标包装与车机命令分发组合；当前尚未发现旧手机 UI 显式发出该字面命令的证据。手机常规刷新还包含本地重读和厂家云刷新，应与车机查询区分。

1111 的四类主动车况发布到固定 `/carInfo`；目前手机主订阅与主 parser 的证据没有闭合这条固定主题。主 parser 已证能量、车辆和空调类别，车速类别的旧手机消费路径仍需核实。**新双端将显式约定订阅与发布主题，并支持四类数据，保留这项原样本差异。**

## 4. 三条业务链与职责

```text
                          比亚迪官方云服务
                          ↑ 授权、云车况、云远控、蓝牙材料
                          │
Android 精简车机端 ← MQTT / 局域网 → iOS 迪联管家
       │                                   │
       ↓ OEM BYDAutoManager                 ↓ CoreBluetooth
       车辆取数与必要车机执行                车辆本地蓝牙钥匙模块
```

MQTT 互通需要可达 Broker。现有静态代码没有证明另建 Web/API 网关是基本双端通信的必需条件。后台推送如纳入产品，需要单独实现和验证；iOS MQTT 长连接与 Android 前台服务的后台行为各自设计。

官方云功能与车机在线状态分别判断。车机休眠导致 MQTT 车况停止时，官方云状态是否可取取决于实际云会话、车辆和服务行为。

## 5. 精简车机端的提取边界

| 模块 | 恢复依据 | 实现要求 |
| --- | --- | --- |
| OEM 服务适配 | `getSystemService("auto")`、`BYDAutoManager`、运行时 Feature IDs | 兼容固件分支，逐字段保留缺失和权限诊断 |
| 能量与里程 | `v3/k` → `p3/m` → `i4/b.a` | SOC 分清直接百分比和 remaining×0.1；里程缩放依赖 SDK/车型 |
| 门窗与轮胎 | `i4/b.b` | 门窗、门锁、胎压 kPa、胎温 ℃；未知值保留缺失 |
| 车速及踏板 | `i4/b.c` | 单位与状态对应原读取链 |
| 空调与环境 | `i4/b.d` | 温度、风量、循环、除霜等逐项映射 |
| 通信与配对 | MQTT 配置、发布、订阅和入站分发 | 明确方向、目标车辆、连接与消息时间 |
| 必要车机命令 | 原入站命令 → 分发 → OEM/系统调用 | 按目标 UI 逐项提取，区分收到命令、执行回执和新车况 |
| 生命周期 | 原后台与重连行为、Android 版本约束 | 最小前台服务、断线恢复、启动策略、可见诊断 |

字段证据见 [113 个 getters 与单位复核](<../vehicle-app-review-20261208/decrypted-vehicle-review/followup-v3k-report.md:13>)；四个消息 builder 见 [原方法导出](<../vehicle-app-review-20261208/decrypted-mqtt-review/mqtt-full-methods.txt:7467>)。

## 6. iOS 模块与数据接口

分别持久化以下对象，关联同一辆车，但各自有就绪状态和验证时间：

- `OfficialAuthorizationSession`：设备描述、云 Token、账号/车辆标识、控制密码、有效状态。
- `BleCredentialSet`：DK/legacy、协议状态、钥匙编号、VIN、材料来源和本机 BLE 目标。
- `HeadUnitTransportConfig`：Broker、双向主题、凭据、证书和局域网配置。
- `LocalVehicleMapping`：云车辆、车机名称/ID 与本机 CoreBluetooth UUID 的关联。
- `CapabilityReadiness`：已配置、已连接、已收数据、已认证、已执行、已观察实际状态等分项证据。

对外接口分为：`prepareQr/pollOfficialConfirmation/exchangeSession`、`fetchVehicleInfo/fetchBleCredentials`、`queryCloudTelemetry/executeCloudCommand`、`importTransportConfig/connectHeadUnit/sendHeadUnitCommand`、`provisionBleCredentials/verifyBleSession`。

官方云基址为 `https://dilinkwatchapp-cn.byd.auto/`。现有端点涵盖二维码、Token、车辆/蓝牙材料、`vehicleRealTimeRequest/Result`、`getStatusNow`、`remoteAwakeRequest`、`remoteControl/Result`。远控使用独立 `passWord`，应与 BLE 密码和签名 Token 分开处理。

## 7. 当前实现与实际验收

当前工程有车机采集、MQTT 只读传输、iOS 展示与本地 DK 实验模块；官方扫码与云端调用尚在移植阶段，完整双向命令和精简端配对仍待接通。Android 手机诊断模块只作分析和联调工具，最终手机产品为 iOS。

官方外层加密已恢复有界 ARM64 静态模型，并匹配 APK 的 `hello` 和 `appVersion` 内置包装向量。内层 AES/HMAC 已有离线自检。其当前证据范围见 [白盒恢复说明](<../vehicle-app-review-20261208/phone-key-recovery/whitebox-offline/core-recovery/README.md:45>)；可移植实现、完整解密包装和真实服务器会话还需完成。

验收按真实功能逐项推进：原消息解析与聚合 → 新双端配对和查询 → 官方扫码换会话 → 云车况与远控 → BLE 实车认证/操作 → 截图设置和后台行为 → iPhone 编译、签名安装与设备联调。云打包在功能完成之后安排。APK 构建、离线向量、Broker ACK、手机实际收包和车辆实际动作分别记录。
