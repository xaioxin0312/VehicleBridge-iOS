# LocalHeadUnitLink freeze / handoff

冻结时间：2026-12-11 21:43 +08:00。负责人：`local-headunit-link`，交接：`lead` / `android-headunit-pair`。生产 API 已冻结；Service/UI 可按 [API.md](<API.md>) 接入。本报告不代表原生 Swift 或真实设备验收通过。

## 本轮完成

1. 从现有磁盘继续，保留已实现双端外壳与 codec、原有 23 项 Java socket 合同，不重新实现。
2. 双端车辆 ID 与现有 `HeadUnitPairing` 单层身份语义对齐：接纳 Unicode、emoji、组合字符；原始首尾空白及 Unicode 编码形式保持；非纯空白、UTF-8 最多 65535 字节；排除 `/ + #`、NUL/noncharacter；Java 另校验 surrogate 对。
3. 补两项 Java 测试：ID/字节边界与真实 UDP 精确查询。Swift Foundation 测试加入同合同边界；可选 native config 测试以 `LOCAL_HEADUNIT_NATIVE_TESTS` 开启。
4. 运行现有 standalone JVM 脚本，原 23 项和新增两项共 **25/25 PASS**；Java Decoder 的 consumer 锁外调用修复包含在本次编译中。
5. Swift query 增加完整 UDP `60000` 字节上限检查，超长查询固定 code 失败，不截断。
6. 完成接入 README、精确 API、验证日志和 SHA256 清单。

## 所有权与产物

仅写入以下授权范围；未编辑共享 Service、Activity、Models、ContentView、项目配置、Info 或根 README。

| 文件 | 用途 |
| --- | --- |
| [LocalHeadUnitLink.java](<../../app/src/main/java/com/vehiclebridge/collector/LocalHeadUnitLink.java>) | 车机显式 peer、TCP client/UDP listener、精确查询与快照发送 |
| [LocalTcpFrames.java](<../../app/src/main/java/com/vehiclebridge/collector/LocalTcpFrames.java>) | 标准库 AA55 codec、组包、发送、ACK/watchdog/lifecycle |
| [LocalHeadUnitLink.swift](<../../ios/VehicleBridge/LocalHeadUnitLink.swift>) | MainActor 手机 API、Network/Darwin 外壳、后台停止 |
| [LocalTCPFrames.swift](<../../ios/VehicleBridge/LocalTCPFrames.swift>) | Foundation codec、组包、deadline、共用 ID 校验 |
| [LocalHeadUnitLinkSocketTest.java](<LocalHeadUnitLinkSocketTest.java>) | 25 项真实 loopback/socket 合同 |
| [LocalHeadUnitLinkTest.swift](<../LocalHeadUnitLinkTest.swift>) | Foundation 测试与可选 native configuration 测试 |
| [run-tests.ps1](<run-tests.ps1>) | 指定 JDK 的独立编译/测试入口 |
| [README.md](<README.md>) | 路径、wire、严格行为、生命周期、原生命令 |
| [API.md](<API.md>) | Java/Swift 精确签名、worker 与 aggregator 接入示例 |
| [jvm-test-output.txt](<jvm-test-output.txt>) | 本轮 25/25 的实际 stdout，UTF-8 |
| [source-manifest.json](<source-manifest.json>) | 上述生产/测试/说明文件字节数及 SHA256 |

本目录 `out` 为脚本生成的 class 文件，可从源码再现，不作为源码合同。当前工作区不含可用 Git 元数据，本报告以明确文件所有权和 SHA256 代替 Git diff；没有执行 commit/push。

四份生产源码 SHA256：

| 文件 | SHA256 |
| --- | --- |
| [Java Link](<../../app/src/main/java/com/vehiclebridge/collector/LocalHeadUnitLink.java>) | `37517c44f3f554119c896d24b15233078e25a66b5acaa50e38457ab5dcd37fba` |
| [Java Frames](<../../app/src/main/java/com/vehiclebridge/collector/LocalTcpFrames.java>) | `300b7c686dc59339ea46079ee0761d235d6ec23393b69d8bf70da3b5abf178b5` |
| [Swift Link](<../../ios/VehicleBridge/LocalHeadUnitLink.swift>) | `87811b265180a8a473aeaa42bd0bf46764b8fbfddd948b22aa5006c6d18fef7a` |
| [Swift Frames](<../../ios/VehicleBridge/LocalTCPFrames.swift>) | `464b83246d1c4a6bde6c3bd7cef37fbcd02380afbeb9cb925eefa10762d01a44` |

清单不包含自身与本报告，以避免循环散列；冻结后的源码、测试和说明散列均可独立复核。

## 验证证据

| 项目 | 结果 | 说明 |
| --- | --- | --- |
| JDK17 standalone 编译 | PASS | `javac --release 8 -encoding UTF-8 -Xlint:all -Werror` |
| 真实 loopback TCP/UDP 合同 | **25/25 PASS** | 退出码 `0`，见实际 stdout 日志 |
| Unicode ID 配置与真实 UDP 精确字节匹配 | PASS | 新增测试，包括 65535/65536 UTF-8 边界 |
| 原 23 项已有合同 | PASS | CRC/粘半包/重复/跳号/限制/ACK/NACK/断连/三写/deadline/UTF8/UDP源目标/旧run/端口线程释放 |
| Swift Foundation | NOT RUN | 当前主机 `SwiftAvailable=False` |
| Swift Network/Darwin / iOS SDK typecheck | NOT RUN | 当前主机 `XcodebuildAvailable=False` |
| Android Service worker/UI 集成 | 由 owner 验证 | API 已同步 Android agent；本模块测试不加载 Service |
| Gradle / Xcode 整项目 | NOT RUN | 按分工由 root 集成后执行 |
| 真实手机、车机、车辆/OEM | NOT RUN | 本阶段无设备/车辆调用 |

实际命令：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File '.\tools\local-headunit-link\run-tests.ps1'
```

本次通过 `Tee-Object` 保存 stdout 后转成 UTF-8；测试进程完成并已收取结果，无遗留背景测试任务。脚本使用 JDK `17.0.21+9`。

## 接入不可省略的语义

- Java 默认端口：手机 TCP `5366`，手机 UDP `19321`，车机 UDP `19323`；只使用传入 host/原始 vehicleId。
- Java Listener 回调只排队到现有 sole collector worker；worker 核对 owner/current request，再采样完整 v1 快照并 `reply`，显式选择响应通道。
- 生产 Java 当前兼容 **TCP 完整精确只读请求 + UDP 精确只读请求**；内置 Swift 只发显式 UDP 查询。若 owner 选择 UDP-only 采样，在 listener 根据 `request.channel` 过滤即可。本次未隐式删去兼容入口。
- `SnapshotRequest.generation` 是 run 隔离；Java TCP reconnect 不改变 run。`isCurrent` 加私有 owner 身份用于丢弃停启/换对象后的迟到采样回调。
- Swift `Context` 提供实际 channel/sourcePeer/runID/connectionID/configuredVehicleId；聚合时传 `Context.aggregationKey` 为 topic。stop/换车/生命周期结束应重置已有 aggregator。
- Swift 背景通知实际触发 stop；恢复前台需明确 start；查询也需明确调用，不随连接自动发送。
- UDP/TCP 在线、UDP submitted、DATA ACK/END written 与“手机已经解析业务快照”分别显示。状态/错误为固定 code，不打印原始 peer/车辆 ID/payload/底层 OS 异常。

## 剩余原生验收与协议局限

[README.md](<README.md>) 已给 macOS Foundation 测试、带 Network 外壳配置测试、iOS simulator typecheck 的完整命令。root 仍需注册两个 Swift 源文件、本地网络用途说明并执行项目原生构建；随后在设备验证前台只读双通道、生命周期关闭、真实 peer 筛选和聚合隔离。Swift 5/6 编译、SDK 可用性与并发诊断在当前平台没有执行证据。

旧 wire 没有 message ID、总片数、消息总 CRC、END ACK 或业务确认；同一连接复用序号时延迟同 seq ACK 仍有歧义。严格本地状态机只保证已观测的连续片段，传输 receipt 不代表上层业务成功。固定 peer 是路由筛选，未加入认证/加密。DNS 系统调用完成时间由 OS 决定；停止关闭已注册资源且旧 run 结果被过滤。应用自己的阻塞回调需遵守非阻塞约定。
