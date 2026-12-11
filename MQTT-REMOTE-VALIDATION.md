# MQTT 远程链路独立审查与验证

本记录属于 `v3-mqtt` 的 MQTT 专项交接，覆盖 Android collector 发布端及 iOS WSS/MQTTS 查看端。MQTT 生产改动已完成；本轮收尾只整理检查证据与并行集成差异，未再次运行 Gradle。历史发布台账与发布归档保持原样。

当前结论：生产 Java MQTT 客户端的回环测试通过 64 项断言；Android `:app:assembleDebug :app:lintDebug` 成功，exit 0，lint 为 0 errors / 13 warnings。iOS 仅完成源码审查及离线合约夹具编写，尚未进行 Swift 编译、Xcode 构建、设备或实际 Broker 验证。最新历史 BLE shell 检查为失败，原因是并行集成已调整页签与生命周期；该断言保持严格，交由 lead 独立审阅集成变化。

## 1. 生产文件与改动归属

| MQTT 专项修改文件 | 结果 |
| --- | --- |
| [Models.swift](ios/VehicleBridge/Models.swift) | 使用 Int64 保留 sequence；严格验证声明为 `vehiclebridge/1` 的字段；显式 legacy 映射；保留原始对象、未知数组及小数；展示 fallback/default 诊断。 |
| [MQTTClient.swift](ios/VehicleBridge/MQTTClient.swift) | 区分传输、CONNACK、SUBACK、PINGRESP 阶段与超时；清理旧连接回调；提供 CONNACK 错误说明；校验 URL、MQTT 字段与报文；接收 QoS1 后回复 PUBACK；保留系统 TLS 与主机名验证。 |
| [ContentView.swift](ios/VehicleBridge/ContentView.swift) | MQTT ViewModel 与状态页展示连接阶段、脱敏 Broker、订阅 filter、实际 Topic、接收时间、解析错误、schema/source/legacy、sequence、diagnostics 与 raw；保留最后有效快照；本地演示与网络接收分别标识。该共享文件随后另有 ios-review 的 BLE/tab shell 集成，见第 4 节。 |
| [SimpleMqttClient.java](app/src/main/java/com/vehiclebridge/collector/SimpleMqttClient.java) | 增补 CONNACK 1–5 的可读错误；验证 clean-session 标志与最短 ACK 长度；保留匹配 PUBACK、12 秒绝对等待预算、关闭取消与 TLS 校验。 |
| [CollectorService.java](app/src/main/java/com/vehiclebridge/collector/CollectorService.java) | 区分配置、连接/TLS/CONNACK、只读采样和 QoS1/PUBACK 阶段；记录实际运行配置；仅在匹配 PUBACK 且 generation 仍有效时持久化成功快照/序号；错误留下时间与下周期重试信息。 |
| [collector/MainActivity.java](app/src/main/java/com/vehiclebridge/collector/MainActivity.java) | 验证 VehicleId、默认 Topic 与发布 Topic；展示运行 Broker/Topic、最后 PUBACK 时间/序号及错误；说明 PUBACK 仅表示 Broker 接收。 |

`v3-mqtt` 未修改 iOS BLE 源文件、Android BLE 源文件或 Android Dashboard；也未回退其他代理的改动。iOS MQTT 修改时保留了历史 ContentView BLE tab/lifecycle 原文，当前共享文件中的后续 shell 变化另行记录。

新增检查工具：

- [MqttCollectorLoopbackTest.java](tools/MqttCollectorLoopbackTest.java)：直接调用生产 Java 发布客户端的私有回环 Broker 测试。
- [MqttIOSContractTest.swift](tools/MqttIOSContractTest.swift)：直接调用生产 `LegacyParser`、`JSONValue` 与 `MQTTWire` 的 Mac 离线夹具。
- [check_mqtt_remote.py](tools/check_mqtt_remote.py)：核验归档基线哈希、MQTT 源码约束及历史 BLE shell，并导出六文件差异。源码断言不替代编译或运行测试。

技能目录已检查；现有 iOS tweak、ACL 与 Office 技能均不匹配本次普通 iOS 应用/MQTT 检查，使用宿主文件工具与现有 Java/Gradle 工具链完成。

## 2. 协议及状态显示约定

V1 必须包含八个字段：`schema`、`vehicleId`、`timestamp`、`sequence`、`source`、`metrics`、`raw`、`diagnostics`。`schema` 为 `vehiclebridge/1`；timestamp 为 `0...253402300799999` 的 epoch 毫秒整数；sequence 为非负 Int64；source 为 `byd` 或 `demo`；metrics/raw 为对象，diagnostics 为数组。已声明但未知的 schema 会报错，不回退为 legacy。

Legacy 支持标题/名称前缀、可选 `DiFans=...` 和 JSON 对象；顶层数组报错。仅映射以下旧字段，并让显式 metrics 覆盖同名映射结果：

| Legacy | 归一化字段 |
| --- | --- |
| speed | speedKph |
| bP | socPct |
| bR | batteryRangeKm |
| fP | fuelPct |
| fR | fuelRangeKm |
| tM | totalMileageKm |
| hevM | hevMileageKm |
| carType | carType |
| bE | batteryEnergy |
| fE | fuelEnergy |

未知字段与数组保留为原始数据，UI 只对已知数值指标附加单位。声明 V1 但带旧文本前缀的消息仍按 V1 校验，并标记 legacy 包装。30 秒接收时效提示只是本机收包状态；source 标签、本地演示和 Broker PUBACK 均不证明车辆数据准确或远端查看器收到消息。

## 3. 已执行检查与实际结果

| 检查 | 结果与证据边界 |
| --- | --- |
| Java 编译 | JDK 17，`javac --release 8 -Xlint:all -Werror -encoding UTF-8`，生产 SimpleMqttClient 与回环夹具编译成功。 |
| Java 回环运行 | exit 0；`collector loopback: PASS (64 assertions; real production Java client, QoS1, CONNACK errors, malformed replies, timeout, cancellation)`。覆盖密码单独配置、keepalive=0、QoS1/retain=false、连续包 ID、匹配/错误 PUBACK、CONNACK 1–5、畸形/非最短 ACK、clean-session 标志、非法 Topic、实际 12 秒超时、close 取消与非法 URL。回环测试未验证真实 TLS Broker。 |
| Android app | 现有 Gradle 8.8 / JDK 17，`--offline --no-daemon :app:assembleDebug :app:lintDebug`；`BUILD SUCCESSFUL in 28s`，42 tasks，exit 0。见 [完整 UTF-8 日志](build/mqtt-checks/gradle-mqtt-current.utf8.log)。 |
| Android lint | [lint 文本报告](app/build/reports/lint-results-debug.txt)：0 errors，13 warnings，分别为 2 个 UnusedResources、1 个 MissingApplicationIcon、9 个 SetTextI18n、1 个 RtlHardcoded。没有通过配置隐藏告警。 |
| Android 工具链提示 | AGP 8.6.1 的已测 compileSdk 上限为 35，而项目使用 36；构建仍成功。日志含 javac deprecated API 提示，其中文在原输出中有编码损失，未当作编译失败。 |
| MQTT 源码审计，集成前 | 六文件归档基线哈希核验、MQTT 源码约束与原始 BLE shell 完整文本比较曾通过；冻结的已审阅差异见第 4 节。 |
| MQTT 源码审计，最新集成 | `python tools/check_mqtt_remote.py --allow-concurrent-ble` 返回 exit 1：`AssertionError: ContentView BLE tab/lifecycle shell changed`，对应审计脚本第 58 行。当前不标记为 PASS。 |
| 原结构/浏览器解析检查 | 早期结构检查及浏览器 parser 测试通过，属于先前快照证据；未据此宣称当前新增数字钥匙集成通过，浏览器与 iOS 的未知 schema 行为也未作统一。 |
| iOS Mac 夹具 | 已逐项人工核对其调用及预期与当前生产 parser/wire 一致；未编译、未运行，故没有 iOS 合约测试 PASS 结论。 |

曾出现的 Android Dashboard `ComponentName` 编译问题在 phone-viewer 后续版本中已消除；本次成功构建使用该并行更新后的 Dashboard。Dashboard 与 Manifest 继续由 phone-viewer 负责。

复现 Java 检查（从工作区根目录执行，`JDK_BIN` 指向 JDK 17 的 bin）：

```powershell
& "$JDK_BIN\javac.exe" --release 8 -Xlint:all -Werror -encoding UTF-8 -d build\mqtt-checks\java app\src\main\java\com\vehiclebridge\collector\SimpleMqttClient.java tools\MqttCollectorLoopbackTest.java
& "$JDK_BIN\java.exe" -cp build\mqtt-checks\java MqttCollectorLoopbackTest
```

## 4. 历史差异、当前集成与独立审阅项

六个 MQTT 生产文件以 [phone-0.1.0 源码归档](dist/phone-diagnostics-0.1.0/VehicleBridge-source-phone-0.1.0.zip) 为核验基线，每个原始文件均通过预先记录的 SHA256 比较。冻结的 [MQTT 六文件已审阅差异](build/mqtt-checks/mqtt-reviewed-six-files.diff) 共 798 行，SHA256：

```text
4dffa79eed04f88b2ae508c411b3ff153849b5879da5312b61cbb03fc07c7e24
```

该差异中的 MQTT 专项 ContentView SHA256：

```text
a71596bd603b423a8d284733d33cbcd9686d3d4e04233c5e0a11d663a2e5acb7
```

已从归档与冻结差异重建该 ContentView 并核对以上哈希，再与并行集成文件比较，得到 [iOS shell 集成差异](build/mqtt-checks/ios-shell-integration-vs-mqtt-reviewed.diff)，共 88 行。Lead 应独立审阅：

1. 共享 BLEDiagnosticsManager 与 VehicleKeyModel 的初始化及所有权。
2. 由 MQTT/BLE 两页签改为概览/钥匙/设置三页签，MQTT 与诊断改用 sheet。
3. 钥匙扫描停止、后台/前台回调、诊断页打开及关闭的互斥/清理时序。
4. MQTTView 改为观察共享 VehicleViewModel，并增加关闭按钮及钥匙页提示。

[当前受保护 BLE 文件相对历史基线差异](build/mqtt-checks/ble-integration-current.diff) 共 50 行，记录以下已有文件的并行改动：

- [BLEDiagnosticsManager.swift](ios/VehicleBridge/BLEDiagnosticsManager.swift)：新增 outstanding-operations 查询。
- [BLEDiagnosticsView.swift](ios/VehicleBridge/BLEDiagnosticsView.swift)：新增关闭回调/按钮及与钥匙页互斥文案。
- [diagnostics/MainActivity.java](phone-diagnostics/src/main/java/com/vehiclebridge/diagnostics/MainActivity.java)：新增独立数字钥匙入口。

该 BLE 差异仅覆盖审计脚本中三个历史受保护文件，不覆盖并行新增的钥匙模块，不能据此宣称完整钥匙集成通过审阅。早先的 [并行 BLE 差异记录](build/mqtt-checks/ble-concurrent.diff) 只是较早快照，当前应参考上述新导出差异。

[验证快照哈希清单](build/mqtt-checks/mqtt-verification-snapshot.json) 记录六个生产文件、三个历史 BLE 文件、Dashboard 与三个新检查工具的采样哈希。共享工作区后续编辑应另外采样，不将此记录解释为实时状态。

`--allow-concurrent-ble` 只允许将已知并行 BLE 文件哈希变化单独报告；它没有放宽 ContentView 历史 shell 完整文本断言。最新失败发生在该断言处，后续源代码约束并未在该次调用中继续执行；先前冻结的审阅证据也未被失败调用覆盖。

## 5. Mac 合约夹具一致性与未执行验证

[MqttIOSContractTest.swift](tools/MqttIOSContractTest.swift) 没有复制一套 parser。它与生产 Models/MQTTClient 一起编译，直接测试同一套 `LegacyParser`、`JSONValue` 与 `MQTTWire`。人工核对范围包括：

- V1 必填字段与类型、timestamp/Int64 边界、未知 schema、顶层数组、前缀包装与尾随垃圾。
- 全部十个 legacy 映射、显式 metrics 优先级、DiFans、raw/未知数组保留、小数显示与本地 demo 标签。
- CONNECT 凭证标志/keepalive、UTF-8 字段约束、订阅 filter、分片/粘包、畸形 Remaining Length、QoS/包 ID 及 PUBACK。

已修正编写阶段的 Swift 循环类型写法与非抛出 autoclosure 内调用 throwing 函数的问题；这属于源码修正，不构成编译证据。当前 Windows/WSL 环境没有 Swift/Xcode 工具链。可在 Mac 上运行以下命令，之后仍需单独执行完整 iOS target 的 Xcode 构建：

```sh
mkdir -p build/mqtt-checks
MACOSX_DEPLOYMENT_TARGET=13.0 xcrun --sdk macosx swiftc -swift-version 5 \
  ios/VehicleBridge/Models.swift ios/VehicleBridge/MQTTClient.swift \
  tools/MqttIOSContractTest.swift -o build/mqtt-checks/MqttIOSContractTest
build/mqtt-checks/MqttIOSContractTest
```

此夹具只覆盖 parser/wire；MQTTClient 的 WSS/MQTTS 传输、Timer/deadline、回调竞争、UI、iOS 后台恢复及实际 Broker 行为仍需运行验证。没有使用生产 Broker、车辆、手机或真实凭证执行端到端测试。

## 6. 留给集成者的具体事项

1. Lead 审阅第 4 节的 shell/BLE 互斥与生命周期变化；历史 shell 断言维持原样，由集成审查决定后续基线策略。
2. 在 Mac 编译/运行离线夹具，并对完整当前 iOS target 进行 Xcode 构建；通过前继续标记为待验证。
3. 实际 WSS 与 MQTTS Broker 测试应分别确认订阅完成、接收 QoS1、超时/认证失败、前后台恢复及消息解析失败时的保留快照行为。
4. 源码复核发现一个 legacy 边缘情况：若 source 字段存在但不是字符串，当前 parser 仍默认使用 `byd`，但默认诊断仅在字段缺失时添加。此情况未包含在本次 Mac 夹具中；收尾阶段未追加生产修改，交由 lead 决定统一校验或默认诊断策略。

本报告与新增检查工具属于 MQTT 专项交付；并行新增钥匙功能、BLE 集成和 Dashboard 的最终结论由各自负责人及 lead 汇总。
