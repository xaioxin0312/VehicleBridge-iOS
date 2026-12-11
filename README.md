# iOS 迪联管家 + 精简车机端（开发中）

目标是两个配套应用：**装在 iPhone 上的 iOS 版迪联管家，以及从 1111.apk 相关业务重建、装在 Android 车机上的精简 APK**。目标车辆：2021 款宋 PLUS DM-i，原厂蓝牙钥匙已开通且可离线使用。

完整职责、证据、原始协议差异和后续验收以 [双端架构](<DUAL-APP-ARCHITECTURE.md>) 与 [功能状态](<FEATURE-STATUS.md>) 为准。现有工程含早期 MQTT 查看器和本地 DK 实验模块，正在按双端目标整合；云打包尚未启动。

## 官方扫码已查明

**手机迪联管家显示二维码，由比亚迪官方 App 扫描并确认。** 原手机 [扫码 UI](<../vehicle-app-review-20261208/phone-key-recovery/phone-binding-ui-disassembly.txt:1318>) 和 [二维码构造](<../vehicle-app-review-20261208/phone-key-recovery/phone-cloud-disassembly.txt:9733>) 均有直接证据。

同次扫码取得的会话用于官方云车况、云远控和蓝牙钥匙材料获取。车机显示、手机扫描导入的 MQTT 配置码属于另一条配对流程；两种扫码应各自展示完成状态。

```text
                         比亚迪官方云服务
                         ↑ 授权、云车况、云远控、蓝牙材料
                         │
Android 精简车机端 ← MQTT / 局域网 → iOS 迪联管家
       │                                  │
       ↓ BYDAutoManager                   ↓ CoreBluetooth
       车辆取数、必要车机执行               车辆本地蓝牙钥匙模块
```

## 当前源码与定位

| 模块 | 定位 | 当前状态 |
| --- | --- | --- |
| [Android app](<app/build.gradle>) | 精简车机端的基础，当前 1.1.0 / code 2 | 只读 OEM 采集、概览、MQTT 发布；原样本双向配对与车机命令继续接入 |
| [iOS 工程](<ios/VehicleBridge.xcodeproj/project.pbxproj>) | 最终手机产品，当前源码 0.2.0 / build 2 | 概览、MQTT、本地 DK 实验；原始四类车况兼容正在修正，官方扫码/云服务待完整移植 |
| [Android 手机诊断模块](<phone-diagnostics/build.gradle>) | 分析及车辆联调工具 | Gradle 声明仍为 0.1.0 / code 1；部分钥匙集成尚待修复与最终构建 |
| [网页查看端](<web-viewer/index.html>) | 早期 MQTT 调试入口 | 辅助检查收包与解析；iOS 手机产品另行实现 |
| [协议实验](<protocol-lab/java/README.md>) | 离线协议及状态机验证 | 向量/回环结果与实车互通分别记录 |

正式应用需承接截图功能：车况与远控、车机互通、本地蓝牙钥匙、接近/离开设置、临时下车、事件记录及后台行为。现有自动策略为预览，自动车辆命令尚未接通。

## 已恢复的核心路径

- 车机：`getSystemService("auto")` → `BYDAutoManager` / 运行时 Feature IDs → 车辆缓存 → 能量、车辆、车速、空调四类消息。
- 手机互通：MQTT 收发主题有方向转换，原 `sendTopic` 是手机接收、`mqttTopic` 是手机发布；另有 UDP 与 HUD 专用 TCP 路径。
- 官方授权：`createQrCode` → 官方 App 扫码确认 → 轮询 → `getToken` → `getVehicleInfo/getWatchBlueInfo` → 保存云会话与材料。
- 本地钥匙：按返回的 DK/legacy 材料识别协议；iOS CoreBluetooth 目标身份和后台行为需单独适配。

原 APK 加固恢复、内层 AES/HMAC、自定义外层包装与 BLE 协议已有静态及有限离线证据。完整移植、账号/车型权限、OEM 权限、真实云会话、iPhone 和目标车辆互操作仍需分别核验，见 [双端架构的验收章节](<DUAL-APP-ARCHITECTURE.md>)。

## 构建与验证

Android 采用 JDK 17、Android SDK Platform 36、Gradle 8.8。当前车机模块的开发检查：

```powershell
.\gradlew.bat :app:assembleDebug :app:lintDebug
```

iOS 使用 Mac/Xcode 打开 [工程](<ios/VehicleBridge.xcodeproj/project.pbxproj>)，配置 Bundle Identifier 和签名 Team；具体命令见 [iOS 开发说明](<ios/README.md>)。Windows 的源码/工程结构检查与 Python 对照分别记录，Swift、Objective-C 编译及 iPhone 安装仍待执行。当前没有签名 IPA 或 TestFlight 结果。

早期手工 MQTT 和材料导入步骤保留在 [联调说明](<PHONE-CONNECTION.md>)。历史 1.0.0、手机诊断 0.1.0 交付保持原件，历史检查见 [原验证记录](<VALIDATION.md>) 与 [MQTT 检查](<MQTT-REMOTE-VALIDATION.md>)；这些记录有各自时间和范围。

用户要求的顺序保持为：**相关业务提取与双端实现 → 功能和设备验收 → 云签名及打包**。
