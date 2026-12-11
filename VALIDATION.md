# Vehicle Bridge 1.0.0 验证记录

验证日期：2026-12-10，Asia/Shanghai。此记录区分桌面构建、静态检查与尚待设备联调的项目。

## Android 最终产物

- 文件：`VehicleBridge-collector-1.0.0.apk`
- 大小：24,967 bytes
- SHA-256：`cd24577774da860083ff2a1161d2537da5d8abf6557c0cb2d119fc06d4ece620`
- 包名：`com.vehiclebridge.collector`
- versionName / versionCode：`1.0.0` / `1`
- minSdk / targetSdk / compileSdk：`21` / `29` / `36`
- 启动 Activity：`com.vehiclebridge.collector.MainActivity`
- 签名：RSA 2048-bit，APK v1 与 v2 验证通过，1 个签名者。
- 证书 SHA-256：`b4f39bd3246827711b6d25b455eee03ff11dc1737af145197eba88bceb5c1bd5`
- 证书主体：`CN=VehicleBridge, O=Local, C=CN`。这是本项目的本地签名，不是原应用或 OEM 的签名。

### 实际执行并通过的检查

1. JDK 17 / Gradle 8.8 / Android Gradle Plugin 8.6.1 下运行 `assembleRelease lintRelease`，结果 `BUILD SUCCESSFUL`。
2. `apksigner verify --verbose --print-certs`：结果 `Verifies`，v1/v2 均为 true。
3. `aapt dump badging`：核对包名、版本、SDK、启动入口及权限。
4. 检查最终 APK SHA-256 与文件大小，归档后再次检查复制件一致性。
5. 人工审阅后台 HandlerThread、停止/重启代际判断、连接关闭、CONNACK/PUBACK 检查、TLS 信任链与主机名校验，以及车辆分组异常处理。

Lint 结果为 **0 errors、5 warnings**：2 个未使用资源、1 个缺少独立应用图标、2 个文本国际化提示。`ExpiredTargetSdkVersion` 在此车机侧载项目中显式关闭；比亚迪专用 `getSystemService("auto")` 使用构造函数级 `@SuppressLint("WrongConstant")`，并附 OEM 服务注释，未全局关闭其他错误检查。

构建器提示 AGP 8.6.1 官方测试至 compileSdk 35；本次使用 compileSdk 36 的实际构建已完成。apksigner 对 META-INF 中的构建元数据给出 v1/JAR 条目提示，整体 APK 签名验证通过，v2 覆盖 APK 内容。

## 网页查看端

实际运行：

```sh
node web-viewer/tests/parser.test.js
```

输出：

```text
web-viewer tests: PASS (v1, legacy, DiFans, arrays, framing, QoS 1 PUBACK, protocol errors)
```

覆盖标准 envelope、旧格式字段映射、名称/时间戳、拒收 JSON 数组、MQTT 分帧、四字节 Remaining Length、QoS 1 PUBACK 及协议错误处理。测试在 Node.js 的模拟浏览器/WebSocket 环境运行，不等于 Safari 或公网 WSS 的端到端实测。

## iOS 与可移植构建文件

实际运行：

```sh
python tools/check_structure.py
```

输出：

```text
Structure checks: PASS (Xcode references, 4 Swift paths, Info.plist, iOS 16 UI, portable Gradle wrapper)
No Swift/Xcode compilation performed.
```

静态核对包括 Xcode 对象引用、4 个 Swift 源文件、Info.plist 元数据、iOS 16 界面 API、Gradle wrapper 文件及分发 URL。源码已处理 MQTT SUBACK/PUBACK、连接代际和旧格式解析。Windows 环境尚未执行 Swift 编译、Xcode 构建、Apple 签名或 iPhone 安装；交付物为 Xcode 源码工程，没有已生成的 IPA。工程尚未添加 App Store 发布图标。

## 发布包校验

打包脚本对 ZIP 执行 CRC 检查，生成各交付物的 `SHA256SUMS.txt` 与 `release-manifest.json`。源码包排除本地 SDK 路径、构建缓存、构建输出及签名私钥；签名密钥独立备份。打包后核对源码/客户端归档内容以及最终 APK 与构建输出一致。

## 待完成的实际环境验证

- 目标车机安装、启动、熄火/休眠后网络与系统后台行为。
- OEM 服务和权限可用性；逐字段的实测单位、数值、更新频率。
- 真实 MQTT/TLS Broker 的证书、账号、ACL、WSS 与公网收发。
- Android 运行时的网络超时、错误 PUBACK、TLS 主机名错误及停止/重启压力测试。
- Android/iPhone 浏览器真实访问，以及 Mac/Xcode/iPhone 原生客户端编译和运行。

未提供 Broker 地址和账号，交付中只有配置模板。尚无真实车辆样本或已完成的车机到 iPhone 端到端链路。应用在 BYD 服务缺失时上报空 metrics 与诊断；界面的本地演示数据不证明实车连接成功。
