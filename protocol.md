# 双端车况、配对与查询协议

更新：2026-12-11。iOS 迪联管家与精简车机端是当前产品；网页查看端保留为早期只读调试工具。配对与查询的完整约束以 [配对合同](<PAIRING-CONTRACT.md>) 为准，本文定义车况和兼容语义。

## 1. 传输与主题

精简车机端连接 mqtt/mqtts Broker；iOS 连接同一消息空间的 mqtts/wss 入口，使用系统 TLS 证书校验。地址、端口、WebSocket 路径和账号由用户的 Broker 配置决定。仓库没有可用的公共 Broker 或默认凭据。

| 配置字段 | 手机行为 | 车机行为 |
| --- | --- | --- |
| `fromHeadUnitTopic` | 订阅车况 | 发布车况 |
| `toHeadUnitTopic` | 发布查询 | 订阅查询 |
| `responseTopic` | 订阅业务回执 | 发布业务回执 |

默认主题形态分别为 `vehiclebridge/VEHICLE_ID/state`、`vehiclebridge/VEHICLE_ID/command`、`vehiclebridge/VEHICLE_ID/reply`。三个主题须非空、独立、不含通配符。车辆 ID 是稳定单层标识，显示别名单独保存。

MQTT 使用 3.1.1、clean session。状态、查询和回执使用 QoS 1，retain=false。查询校验时跳过 retained 消息。传输 PUBACK、车机业务结果、对应状态到达和车辆实际动作分别表示。

Web 查看端仅通过 WSS 订阅一个状态主题，不导入新配对码、不发布查询。其早期 parser 与 iOS 当前四类消息聚合的能力分别记录。

## 2. 精简端完整状态 `vehiclebridge/1`

每条状态是 JSON 对象：

```json
{
  "schema": "vehiclebridge/1",
  "vehicleId": "BYD-001",
  "timestamp": 1710000000123,
  "sequence": 42,
  "source": "byd",
  "metrics": {
    "speedKph": 0,
    "socPct": 82.5,
    "batteryRangeKm": 388
  },
  "raw": {},
  "diagnostics": []
}
```

必需字段为 schema、vehicleId、timestamp、sequence、source、metrics、raw、diagnostics。timestamp 是有效 epoch 毫秒整数；sequence 为非负 Int64；source 为 byd 或 demo；metrics/raw 为对象，diagnostics 为数组。有 schema 声明时按该协议严格校验，即使带旧文本前缀也不降级为 legacy。

这是完整快照，缺失字段表示本次未取得，不和上一条完整快照拼成看似完整的新数据。source=byd 表示 OEM 采集路径，并不独立证明每个字段可用。OEM 服务缺失时保留 source=demo、空 metrics 和具体 diagnostics；不填充虚构车辆数据。

常用数值字段包括 speedKph、socPct、batteryRangeKm、fuelPct、fuelRangeKm、insideTempC、outsideTempC、四门窗百分比，以及轮胎压力 kPa/温度 ℃。车机未确认的里程缩放、AC 设定温度与枚举保留 Raw/State，不按字段相近就推断单位。具体映射见 [生产适配器](<app/src/main/java/com/vehiclebridge/collector/BydVehicleSource.java>)。

## 3. 原 1111 的四类消息

原消息的标题与 mqttName 在同一行，下一行是 JSON：

```text
★★★能量更新★★★宋 PLUS
{"carType":1,"bP":80,"bR":300,"bE":18,"fP":60,"fR":500,"fE":-1,"tM":12345,"hevM":1000}

★★★车辆状态★★★宋 PLUS
{"windowLf":0,"windowRf":0,"windowLr":0,"windowRr":0,"doorLock":2}

★★★车速相关★★★宋 PLUS
{"carType":1,"speed":0,"motoSpeed":0,"enginSpeed":0,"wheelAngle":0,"breakDeep":0,"accelerate":0}

★★★空调状态★★★宋 PLUS
{"power":1,"compress":1,"temp":24,"wind":2,"ventilation":0,"cycleMode":0}
```

上例仅为合成格式示例，车辆/空调对象按展示需要省略部分字段。原 builder 完整字段数依次为 9、20、7、15；字段名与顺序证据见 [原消息方法](<../vehicle-app-review-20261208/decrypted-mqtt-review/mqtt-full-methods.txt:7467>)，iOS 分类表见 [Models.swift](<ios/VehicleBridge/Models.swift:63>)。

mqttName 为空时，原程序在标题后生成 `DiFans=<epoch ms>`。DiFans 是发包生成时间，不是车辆身份、采样时间或 sequence。iOS 保留它为 messageGeneratedAt，并分别显示本机接收时间；原四类消息缺少 timestamp/sequence 时保持缺失。

iOS 对有名消息按「名字 + source + 实际接收主题」隔离；无名消息按「本机配置车辆 + source + 实际主题」隔离，有名/无名空间分别处理。新消息替换其所属类别的整份快照，清除该类别已消失字段；其他类别保持各自内容与接收时间。共享字段按最后到达的类别取值，仍保留每类 raw 与时钟。新连接和本地演示会清空分类缓存。

完整 v1 对象和无类别的兼容对象始终独立解析，不读取或修改四类缓存。未知缩写、数组位置和状态枚举不自行推导含义。

| 原字段 | 展示字段 | 语义 |
| --- | --- | --- |
| speed | speedKph | 保留原数值 |
| bP / bR | socPct / batteryRangeKm | 原能量字段 |
| fP / fR | fuelPct / fuelRangeKm | 原燃油字段 |
| tM / hevM | totalMileageKm / hevMileageKm | 原发送端处理后的值；精简端 OEM 原始里程另行命名 |
| carType | carType | 原值 |
| bE / fE | batteryEnergy / fuelEnergy | 单位不另推断；fE=-1 显示缺失，原值保留 raw |

其余已证分类字段保持原名。除原 builder 明确的 fE=-1 外，负数和枚举不按统一哨兵规则清空。

## 4. 兼容旧无类别对象

iOS 接受无 schema 的 JSON 对象，或其前置标题/名字文本。它保留原始对象并映射已知字段；timestamp/sequence 未提供时保持缺失。JSON 数组不作为车辆状态；未知 schema 报错。

Web 调试端仍采用早期无类别 parser：其 legacy timestamp 可能回退到本机时间，且没有新 iOS 的四类缓存。不要用 Web 的展示回退证明原车机提供了采样时钟，也不把其收包结果当成 iOS 原生测试。

## 5. 配对与 snapshot 查询

车机主动显示 UTF-8 JSON 二维码，手机扫描或粘贴后查看摘要，点击连接。二维码最多 2900 字节，含 Broker 连接凭据，普通日志与摘要隐藏密码。它与手机显示、官方 BYD App 扫描确认的授权码分别处理。

snapshot 请求包含 schema=`vehiclebridge/command/1`、vehicleId、UUID requestId、action、issuedAt、expiresAt；最多 4096 字节，有效期至多 30 秒，issuedAt 最多领先车机时钟 5 秒。车机校验实际主题、车辆、retain 和时钟，缓存最近 UUID 与终态，重复投递不重复采样。确切旧文本 `<vehicleId>联动=车辆状态` 仅作兼容读取，不生成虚构 requestId。

回执 schema=`vehiclebridge/command-result/1`，状态为 received/succeeded/failed/unsupported/expired。成功 snapshot 的 snapshotSequence 必须来自本次采样且已收到 Broker PUBACK 的状态。iOS 单独关联本地发送、PUBACK、终态和同 sequence 的完整状态；8 秒无终态显示待确认，保留迟到结果，不自动重发。

完整 JSON、错误处理与时序见 [配对合同](<PAIRING-CONTRACT.md:30>)。snapshot 成功只说明采样/发布事务，不等同于 OEM 数据就绪或车辆控制成功。

## 6. 本地网络与后台

原局域网路径为车机 TCP client 主动连接手机 server:5366；UDP 为手机接收19321/发送至车机19323。帧、ACK、HUD 与启动门控见 [传输审计](<../vehicle-app-review-20261208/pair-transport-audit/report.md:105>)，不能按普通文本 socket 替代完整合同。

普通 iOS 的前后台生命周期与原 Android 前台服务分别实现。工程尚无 APNs 或离线 Broker 历史补发；retain=false 也不补回断线期间的状态。后台暂停后，连接和当前车辆条件需重新核验。

## 7. 可观测性与验证

显示连接阶段、脱敏地址、实际主题、当前车辆、source、有效收包数、解析错误、本机接收时间和可用的生产时钟/sequence。解析错误保留上一条有效状态但不刷新其时间。演示只在本机内存生成 source=demo，不建立连接，不向 Broker 发布。

合成生产路径测试、Android APK 编译、iOS 工程结构检查、Swift/Xcode 原生编译、手机实际收包、BLE 协议结果与车辆动作分别记录。功能与设备验收先于云打包，当前状态见 [功能状态](<FEATURE-STATUS.md>)。
