# 新双端配对与 MQTT 查询合同

更新：2026-12-11。这是 iOS 迪联管家与精简车机 APK 之间的新合同，与原 APK 的加密 `difzm` 配置码及厂家授权码分别处理。旧协议依据见 [传输审计](<../vehicle-app-review-20261208/pair-transport-audit/report.md>)。

## 配对码

二维码内容为 UTF-8 JSON，最多 2900 字节；也可复制同一 JSON 导入。生成和展示由车机用户主动触发，手机导入后展示配置摘要，点击连接后使用。连接密码包含在二维码中，应用日志与普通状态摘要应隐藏密码。

```json
{
  "schema": "vehiclebridge/pairing/1",
  "vehicleId": "BYD-001",
  "displayName": "宋 PLUS",
  "mqtt": {
    "headUnitAddress": "mqtts://BROKER_HOST:8883",
    "phoneAddress": "mqtts://BROKER_HOST:8883",
    "fromHeadUnitTopic": "vehiclebridge/BYD-001/state",
    "toHeadUnitTopic": "vehiclebridge/BYD-001/command",
    "responseTopic": "vehiclebridge/BYD-001/reply",
    "username": "BROKER_USER",
    "password": "BROKER_PASSWORD"
  }
}
```

`headUnitAddress` 支持车机的 mqtt/mqtts，只允许 host/port 与空路径或 `/`，不带 query；`phoneAddress` 使用 iOS 的 mqtts/wss。手机 mqtts 同样只允许空路径或 `/`，wss 保留明确填写的 path/query。两地址须接入同一 Broker 的消息空间。车机为 mqtts 且 phoneAddress 为空时可沿用车机地址；车机为 mqtt 时需明确填写手机可用的 mqtts/wss 入口，端口与路径不猜测。两地址均禁止 URL 内嵌账号与 fragment；凭据只使用独立字段。三个 Topic 须非空、各不相同、不含通配符，UTF-8 最多 65535 字节；vehicleId 为非空单一主题层级。未填 displayName 可用 vehicleId 显示。

方向以手机为参照：手机订阅 `fromHeadUnitTopic` 与 `responseTopic`，向 `toHeadUnitTopic` 发布；车机相反。新配对使用每车独立主题，无需订阅共享 `/carInfo`。兼容原 APK 时需明确填写实际路由，而非靠旧设置名推断。

## 查询

第一项实现动作是 `snapshot`，请求车机重新采样并发布完整 `vehiclebridge/1` 状态。后续动作须落实原分发与 OEM 调用后再增加，不以界面按钮表示实现成功。

```json
{
  "schema": "vehiclebridge/command/1",
  "vehicleId": "BYD-001",
  "requestId": "b71b0ca0-7e40-46d5-a4ab-89c8b3c1ec23",
  "action": "snapshot",
  "issuedAt": 1800000000000,
  "expiresAt": 1800000030000
}
```

发送 QoS 1、retain=false。时钟使用 epoch 毫秒整数，expiresAt 必须大于 issuedAt，间隔最多 30000ms；车机按本机时间核验，issuedAt 最多允许 5000ms 未来偏差，超过到期时间视为过期。请求最多 4096 字节，requestId 使用标准 UUID。车机核对实际命令主题、车辆 ID，跳过 retained 命令；缓存最近请求编号与最终回执，QoS 1 重复投递返回既有回执而不重复执行。断线、重启和时钟误差分别记录，已过期请求不重放。

车机也可识别确切旧文本 `<vehicleId>联动=车辆状态` 作只读兼容查询；旧文本无 requestId，不冒用新合同的业务确认。

## 回执与状态关联

```json
{
  "schema": "vehiclebridge/command-result/1",
  "vehicleId": "BYD-001",
  "requestId": "b71b0ca0-7e40-46d5-a4ab-89c8b3c1ec23",
  "action": "snapshot",
  "timestamp": 1800000001200,
  "status": "succeeded",
  "snapshotSequence": 42,
  "message": "车况已采样并获 Broker 确认"
}
```

回执发 `responseTopic`，QoS 1、retain=false。状态允许 received/succeeded/failed/unsupported/expired；`received` 表示车机已验证并接收请求。`snapshotSequence` 只在成功的 snapshot 最终回执出现，引用已完成采样并得到 PUBACK 的状态 sequence。车辆 OEM 接口缺失时保持 source=demo、metrics 为空与具体诊断，成功查询不代表真实车辆采集成功。

iOS 分开显示：本机已发 → Broker PUBACK → 车机回执 → 对应 sequence 状态已收。终态先于 PUBACK 到达时也按 requestId 记录，后到 PUBACK 不覆盖业务结果。过期、断线、不同车辆或不同 requestId 的回执不当作本次查询成功；8 秒未收终态显示结果待确认，保留后续关联。此流程只验证采样查询；车辆控制的协议回执与实际动作另行核实。

## 实现与验证边界

本合同随双端实现同步验证。合成 Broker 回环、生产解析器测试、Android 编译、iOS 原生编译、手机实际收包和车辆现场数据分别记录；云打包维持在功能完成之后。局域网原 TCP/UDP 与厂家授权各有独立入口及生命周期，不由本 MQTT 配对替代。
