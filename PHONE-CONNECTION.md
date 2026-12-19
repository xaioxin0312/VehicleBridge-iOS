# 开发联调说明：早期 MQTT 与本地钥匙模块

当前产品目标已明确为 **iOS 版迪联管家 + 从 1111 相关业务重建的精简车机 APK**，以 [双端架构](<DUAL-APP-ARCHITECTURE.md>) 和 [功能状态](<FEATURE-STATUS.md>) 为准。下文是已有实验模块的手工联调步骤；原版配对二维码、官方授权、云车况/远控和完整双向车机通信继续移植。

车机 collector 当前 1.1.0 / code 2；iOS 源码 0.2.0 / build 2；Android 手机诊断 Gradle 仍为 0.1.0 / code 1，部分钥匙集成待最终修复和构建。目标车辆已确认：**2021 款宋 PLUS DM-i，原厂蓝牙钥匙已开通且离线可用**。

现有本地 DK 软件通道与目标车辆互通尚待验证，靠近/离开目前为预览。历史执行范围见 [MQTT 检查](<MQTT-REMOTE-VALIDATION.md>) 与 [手机诊断验证](<VALIDATION-PHONE-0.1.0.md>)。

## 1. 下载后分别安装在哪里

| 内容 | 位置 | 用途 |
| --- | --- | --- |
| collector 1.1.0 APK | Android 车机，Android 5.0+ | 概览、OEM 车况读取、MQTT 发布和诊断 |
| Android 手机诊断开发模块 | Android 8.0+ 手机 | 诊断与钥匙联调工具；当前 Gradle 0.1.0 / code 1，最终集成构建待完成 |
| 网页查看端 | 手机浏览器访问部署后的 HTTPS 网站 | 通过 WSS 只读查看车况 |
| iOS 源码工程 | 在 Mac/Xcode 编译签名后装到 iOS 16+ iPhone | 概览、MQTT、钥匙、设置与高级诊断；本轮尚无签名 IPA |

Android 手机模块当前仍声明为“VehicleBridge 蓝牙诊断”，包名 `com.vehiclebridge.diagnostics`。新增钥匙集成的最终构建与版本更新待完成；它用于分析及联调。最终手机产品是 iOS 版迪联管家，Android 车机应用使用独立包名。

## 2. 手机远程看车况

```text
Android 车机 ── MQTT/TLS ──> 实际 MQTT Broker <── WSS ── 手机网页
                                            <── WSS/MQTTS ── 原生 iOS
```

安装 APK 不会创建服务器。界面中的 `BROKER_HOST` 是占位符，本轮没有部署公网 Broker、网页站点或可用账号。

车机与手机需要访问同一 Broker；可以分别使用各自的移动网络。网页还需要 Broker 的 WSS 监听器和 HTTPS 托管。

| 字段 | 示例（替换为实际配置） |
| --- | --- |
| 车机 Broker URL | `mqtts://broker.example.com:8883` |
| 手机网页 WSS URL | `wss://broker.example.com:8084/mqtt` |
| 车辆 ID | `BYD-001` |
| Topic | `vehiclebridge/BYD-001/state` |
| 发布账号 | `car-BYD-001` |
| 查看账号 | `viewer-BYD-001` |
| 采集间隔 | `2000` 毫秒 |

1. 车机打开 MQTT 设置，填写实际发布配置，点击保存并启动。
2. 将源码内的 [网页目录](<web-viewer/index.html>) 部署到 HTTPS，手机访问后填写 WSS、Topic 和查看账号；原生 iOS 从概览打开“MQTT 连接与完整状态”。
3. 检查车机发布序号、最近 PUBACK、错误时间，以及手机收到的序号、更新时间和诊断。
4. `source=byd` 只代表读取路径，继续核对指标是否有值及单位；缺少 OEM 服务/权限时可出现空指标。

消息 QoS 1、`retain=false`。PUBACK 证明 Broker 接收，手机收包和真实车况分别验证。重连需等待下一条新消息；休眠、断网或采集服务停止后数据停止更新。车机重启后需重新打开并启动采集。

## 3. Android 手机：先保留所选设备的 GATT 报告

1. 在车辆旁停车，退出原厂 App 的蓝牙钥匙页，减少连接占用；原厂钥匙保持现状。
2. 打开手机蓝牙、系统位置服务，按提示授予附近设备和精确位置。手机钥匙包没有 `INTERNET` 权限，也不读取位置坐标。
3. 在启动页点击“扫描附近蓝牙（15 秒）”，手动选择候选设备并等待服务发现结束。名称、信号强度和参考 UUID 只作线索。
4. 点击“导出所选设备诊断 JSON”，看到保存完成后再退出。报告含所选设备蓝牙地址、服务/特征/描述符及事件，不含 dkey、账号、验证码或周边扫描列表。
5. 保留这份 JSON，用于确定实际 GATT 通道及协议分支。参考上游只报告韩国 ATTO3，不能由参考形状推断国区宋 PLUS 的兼容性。

只读诊断不读取特征值、不订阅、不发认证或控制帧。进入钥匙页时旧诊断会话结束；切后台停止 BLE。导出使用冻结快照，系统结束整个进程仍可能中断保存。

## 4. Android 手机：本地绑定与单次手动会话

钥匙页需要本机已持有的有效材料，以及现场核对的设备地址、完整 GATT UUID 和起始 counter。本轮没有执行云端登录、扫码兑换或真实钥匙获取，交付包没有车辆密钥。

绑定格式如下。方括号值都是占位符，示例本身不是可导入的有效绑定：

```json
{
  "schema": "vehiclebridge/local-dk-binding/1",
  "label": "我的车辆",
  "dkey": "[32_ASCII_HEX]",
  "keyNumber": 0,
  "deviceAddress": "[AA:BB:CC:DD:EE:FF]",
  "initialCounter": 0,
  "gatt": {
    "serviceUuid": "[FULL_SERVICE_UUID]",
    "writeUuid": "[FULL_WRITE_UUID]",
    "notifyUuid": "[FULL_NOTIFY_UUID]"
  }
}
```

`dkey` 必须为严格 16 字节（32 位 ASCII hex），`keyNumber` 为 0…255 整数；`initialCounter` 为已经确认的 0…65535 整数。示例中的 0 仅展示类型，不是车型默认计数。字段缺失时保留相应功能未就绪状态，不猜地址、UUID 或 counter。

1. 手机设置屏幕锁并保持解锁，在独立钥匙页粘贴 JSON，点击“校验并加密保存”。材料进入 AndroidKeyStore AES-GCM 保护的本机非备份文件，不进入诊断导出和事件。
2. 扫描并选择与绑定地址一致的设备。只读发现确认精确服务、带响应写特征、通知特征与 CCCD。
3. 依次显式执行“按绑定配置连接并订阅通知”→“发送 DK 唤醒”→“发送新随机数并进行 DK 认证”。每次连接使用新随机数。
4. 认证成功后手动选择解锁或锁车，只发送一次。平台写入前先持久化消费 counter 和未决记录；每个认证会话只接受一条控制。
5. 严格小于 8 秒内的匹配控制回执单独显示为协议 ACK。随后现场核对实际门锁；BLE 写完成、CRC 正确或 ACK 都不等于物理成功。
6. 超时、断连、后台或结果未确认时保留未知记录。现场核实后使用显式恢复入口；恢复不重发、不退回 counter。再次操作需新连接、新认证。

删除绑定或切换钥匙不降低相同钥匙槽已经消费的计数。计数耗尽后停止；卸载/清数据属于整个本机存储删除，不作为计数恢复方法。不要用猜测的 counter 试发。

“临时下车”会暂停扫描、连接、发送和预览，保留计数与未知结果；“显式恢复”只解除暂停，不自动扫描、重连或认证。Android 本轮会话上限为 90 秒，离开前台即结束。

## 5. 靠近 / 离开设置

| 参数 | 初始参考值 | 当前作用 |
| --- | --- | --- |
| 靠近阈值 | -70 dBm，持续 1 秒 | 双阈值预览 |
| 离开阈值 | -82 dBm，持续 5 秒 | 双阈值预览 |
| 抖动处理 | 滤波、稳定窗口、冷却 | 离线策略验证 |
| 临时下车 | 暂停，显式恢复 | 清本次预览、结束连接 |

Android 提供三个合成场景，参数只在页面有效，默认关闭。iOS 使用所选设备新鲜信号作阈值预览；两端预览都不发送车辆命令。

RSSI 不是距离。真实自动执行还需已验证身份、新鲜认证、真实锁态和命令之后的新锁态；锁车还需已知静止、六门盖关闭及可用链路。0x3D 电源字段不直接推断驻车；已有缓存状态不代替新观测。后台无感与实车自动动作仍待接入和验收，云打包保持未启动。

## 6. iPhone 安装与绑定

本轮交付是 [Xcode 工程](<ios/VehicleBridge.xcodeproj/project.pbxproj>)，需要 Mac、Xcode、自己的签名 Team 和 iOS 16+ iPhone。当前没有 IPA、TestFlight 或 Swift/Xcode 编译成功记录。完整命令见 [iOS 说明](<ios/README.md>)。

1. 在 Mac 打开工程，设置唯一 Bundle Identifier 和自己的 Team，连接 iPhone 后编译安装。
2. “概览”进入 MQTT；“钥匙”扫描并手选设备；“设置”进入高级只读诊断。两个 BLE 模块有连接清理屏障，旧连接结束前保持互斥。
3. iOS 的设备标识是本 App 的 CoreBluetooth UUID，不是 Android MAC，需在该 iPhone 本机取得。
4. 先导入所选设备的目标 JSON，再导入钥匙 JSON。目标配置含 `peripheralIdentifier`、完整 `serviceUUID/writeUUID/notifyUUID`、明确 `nextCounter` 及精确协议规则；不套用车型默认 UUID。完整模板见 iOS 说明。
5. 钥匙 JSON 仅包含 `dkey` 与 `keyNumber`，不超过 4096 字节，保存在绑定本机设备 UUID 的 Keychain 项中。
6. 认证、手动命令和本地现场核对分别发起。counter 与未决事务在写前保存；正 ACK 仍保留现场核对要求。清目标配置、删除钥匙、后台或重导入都不清除事务记录。

iOS 已声明 `bluetooth-central` 后台模式并使用恢复标识；仅已认证且空闲的连接在后台保留接收通知，不扫描、不认证、不发命令。会话空闲最多 60 秒，单会话一条命令后断开。位置和通知权限仅供用户显式配置的可选 iBeacon/本地提醒，不证明车辆身份或实际执行结果。

## 7. 已恢复的材料获取链路

参考手机端为 `com.miktone.dmqtt` 1.26.1208 / code 28。业务路径为：

```text
生成手表授权二维码 → 原厂 App 扫描确认 → 轮询授权状态 → 换取 token
                  → getVehicleInfo + getWatchBlueInfo → DK / legacy 分支
```

已恢复的扫码链属于手机端：**手机显示二维码，由比亚迪官方 App 扫描确认**。扫码取得的 `ble_watch_session` 还由官方云车况和远控客户端恢复使用，远控另需会话中的控制密码。

已有静态证据和有限 AES/HMAC/MD5、白盒封装向量；尚未执行真实云登录、扫码兑换、完整云端互通或真实钥匙交换。iOS 已新增 CN 账号密码登录链源码（`BydAccountLogin`/`BydAccountLoginClient`，含 Wbsk 白盒信封、双 MD5 AES、SHA1 混合签名与 checkcode），目前只有离线向量和 Mock 客户端验证，未接入真实 `/app/auth/login` 或后续车辆列表/蓝牙钥匙材料同步。车型/车牌缺失时，iOS 云车况会按 Android `WatchCloud.brief` 顺序补查 `vehicleInfo` 和 `watchBlueInfo`，通过会话 compare-and-save 保存。云端返回 `business:9001` 表示其他手表设备登录顶替当前会话；iOS 在请求、刷新、车辆身份、材料、控制和回执路径都清除失效会话并要求重新扫码。Android 模拟器的“应用常驻 > 后台守护运行”若开启，会每 5 分钟用旧会话请求云端并持续返回 9001，测试双端会话时应关闭该开关。Android 页面还会把云端、MQTT 和蓝牙状态合并为 `dmqtt_live_last_v2` 快照（`locked`、`engineOn`、`windowsOpen`、`doorOpen`、`charging`、`consumption` 等）；iOS 对这些云端可返回字段按原键保留并在车辆卡展示，不将离线缓存值当作实时值。原厂离线钥匙可用也不足以确定第三方软件采用 DK 还是 Legacy/KA。iOS 源码现已接入 DK 与 Legacy/KA 两套本地协议核心、凭据绑定和独立事务记录；Legacy 的 GATT 服务匹配、随机 KA 参数和后台行为仍需在目标车辆与 iPhone 真机上验收。

## 8. 快速排查

| 现象 | 检查 |
| --- | --- |
| 手机远程页面连不上 | 实际 WSS 域名、端口、路径、TLS 证书和查看账号 |
| 已订阅但无数据 | 车机持续发布、Broker/Topic 一致、等待下一条新消息 |
| `source=byd` 但字段为空 | 目标车机 OEM 服务、权限、读取组和固件接口 |
| 扫描为空 | 手机权限、系统位置、蓝牙、车辆模块唤醒 |
| GATT `status=133` / 超时 | 记录错误码与车辆状态，退出原厂钥匙页后再试 |
| 导入后认证按钮未就绪 | 本机屏幕锁、设备选择、精确 GATT、协议配置与持久未知记录 |
| 收到正 ACK | 仅确认协议回包，继续核对实际锁态 |
| 未知结果/计数耗尽 | 保留日志与计数，现场核实；不以重导入或重连回退 |
| iPhone 仅有 ZIP | Mac/Xcode 编译签名安装，源码 ZIP 不是安装包 |

历史 1.0.0 和 0.1.0 发布包保持原样。本轮版本化目录中的说明、SHA256 和清单用于核对当前交付，不把历史检查当作当前真机或实车结果。
