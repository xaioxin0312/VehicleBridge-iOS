# VehicleBridge 离线接近策略核心（Java 8）

针对 2021 宋 PLUS DM-i 的**离线策略原型**。模块只产生 `UNLOCK` / `LOCK` 候选动作，不包含 BLE 适配器、报文发送、密钥、联网、用户凭据或平台服务。车辆认证和手动控车尚未真车验证；本模块未接入手机、后台或真车，测试通过仅表示这里的状态机行为符合离线约束，不代表无感控车已经可用。

## 文件与复现

- `src/main/java/com/vehiclebridge/proximity/ProximityPolicy.java`：唯一生产源文件，零第三方依赖。
- `src/test/java/com/vehiclebridge/proximity/ProximityPolicyTest.java`：纯本地确定性测试，不 sleep、不接服务、不模拟真实车辆协议。
- `run.ps1`：使用本地 JDK 17 编译 Java 8、执行测试并打包生产类。
- `build/`：全部生成物；源包、交付归档应排除此目录。`.gitignore` 已列出该目录。

在模块目录执行：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\run.ps1
# 可选，仅替换本机 JDK 路径：
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\run.ps1 -JdkHome 'D:\RJ\AI\AIII\lx-car\toolchain\jdk\jdk-17.0.21+9'
```

默认 JDK 就是上面的指定路径。脚本对生产与测试分别执行：

```text
javac --release 8 -Xlint:all -Werror -encoding UTF-8 ...
```

生成 `build/selftest.log`、`build/toolchain.log`、`build/bytecode.txt`、`build/jar-entries.txt`、`build/SHA256SUMS.txt` 和 `build/proximity-policy-java8.jar`。JAR 仅含生产类，不含测试、观测记录、源文件或 build 目录；固定 ZIP 时间戳便于同一 JDK 重建比较。字节码必须为 major version 52。

## 最小 API 与调用约定

所有状态仅在一个 `ProximityPolicy` 实例内，默认禁用，供单线程或外部串行调度使用。配置、输入与候选均不可变。核心没有线程、定时器、系统时钟或任何 IO。

```java
ProximityPolicy policy = new ProximityPolicy(ProximityPolicy.Config.defaults());
policy.setEnabled(true, 0L); // 用户明确启用；用同一个 monotonic clock 的 elapsed ms
policy.onSession(new ProximityPolicy.SessionStatus(
        1L, 0L, "selected-vehicle-id", "selected-vehicle-id", true, true), 0L);
policy.onRssi(new ProximityPolicy.RssiObservation(1L, 0L, -65), 0L);
policy.onVehicle(new ProximityPolicy.VehicleObservation(1L, 0L, 0L,
        ProximityPolicy.LockState.LOCKED,
        ProximityPolicy.Motion.UNKNOWN,
        ProximityPolicy.Closures.UNKNOWN), 0L);
ProximityPolicy.Candidate initial = policy.poll(0L);    // null: 开始 near dwell
ProximityPolicy.Candidate proposed = policy.poll(1000L); // UNLOCK 候选；不发送
```

时钟从任意非负原点开始，所有 `nowMillis` 与 `observationTimeMillis` 都使用**同一个单调时钟域**。示例使用零只为展示，可从 `System.nanoTime()` 的进程基线计算 elapsed milliseconds；不要使用日期时间、车辆远端钟或回拨后的新原点。必须持续提交实际新采样，并定期调用 `poll(now)` 才会推进候选判定和 timeout。任何输入方法也会检查超时与观测过期；只读 `pendingCommandId()` 不推进时间。

- `setEnabled` / `setPaused` 是本地显式控制，不携带会话 ID。暂停、禁用及恢复清除已有 RSSI、EMA、车辆观测和 dwell；恢复后需重新观测、重新完整计时。重复设置同一值是幂等操作。
- `onSession(SessionStatus, now)`：`sessionId` 为正且每次连接代次或身份绑定更换严格递增。选定身份非空、与绑定身份完全匹配、已连接、认证有效且 heartbeat 新鲜才算有效。断线后该 ID 永久退役；同 ID 的“重连”被忽略，更高 ID 才建立新会话。任何同 ID 身份变化也使该 ID 退役。实例重建时，集成方应分配新的会话 ID 并丢弃旧实例事件，避免旧事件注入新实例。
- `onRssi(RssiObservation, now)`：原始 dBm 范围 `[-127, 0]`。EMA 以首个新鲜样本初始化，之后 `alpha * rssi + (1-alpha) * previous`。仅依赖信号强弱，不将 RSSI 换算米数。过期后 EMA 重新初始化。
- `onVehicle(VehicleObservation, now)`：必须是真正观测到的车辆锁态，不是期望状态、预测结果或从 ACK 推导的状态。`commandId=0` 是无命令关联的实际基线；正数仅用于已知关联的实际命令后观测。`Closures.ALL_CLOSED` 表示所有门、尾门与机盖均已确认关闭；任一未知应映射 `UNKNOWN`，任一打开应映射 `SOME_OPEN`。本 API 的一个车辆观测是同一采样时间的完整快照；集成方若聚合分散传感器，必须先逐项验证 freshness，整体时间取最旧依据，避免把新锁态时间冒充旧静止/门盖数据的新时间。
- `onAck(Ack, now)`：成功 ACK 单独不代表锁态。仅接受当前会话、当前 pending `commandId`、候选发出时或之后且非未来的 ACK；失败 ACK 保持 pending 至超时。
- `poll(now)`：返回 `null` 或**一次性**候选，携带 `sessionId`、`commandId`、绑定身份、动作与发出时间。输出当下就进入 pending；本模块没有发送调用。即使消费者丢弃候选也保留屏障，直至双确认或 timeout，避免快速重复发出同一意图。暂停/禁用不会撤回消费者已经取得的对象；消费者执行前仍应检查自身控制状态。

- `lastOutcome()`：初始为 `null`，最近一次结算为不可变 `Outcome`，包含 `commandId`、`sessionId`、`action`、`status`（`CONFIRMED` / `TIMED_OUT`）及本地处理时刻 `atMillis`。`pendingCommandId()==0` 仅表示没有待结算请求，不用它猜测成功或超时；读取这两个查询和 `isTimeoutLatched()` 不推进时间。新请求发出不覆盖上一次结果，下一次结算才替换；持有的旧结果对象保持不变。
- `isTimeoutLatched()` / `resumeAfterTimeout(now)`：任一请求超时都会清空 RSSI、EMA、车辆快照及 dwell，并锁住全部候选（包括反向动作）。只有调用方显式执行 `resumeAfterTimeout` 才解除此闩锁；该操作再次清观测并要求恢复后的新鲜采样和完整 dwell，仍遵守 cooldown。它不启用模块，也不解除普通暂停；`setEnabled(true)`、`setPaused(false)`、重连及旧 ACK/state 均不会解除超时闩锁。显式恢复应由上层用户操作或独立决策触发，不要在轮询回调中自动调用。

`commandId` 仅在一个策略实例内单调递增，新实例从 `1` 开始，它不是持久化全局编号。外层 session owner 必须在实例/进程重建时分配与旧实例区分的新代次，丢弃旧 owner 的异步事件队列，并把外部可复用连接编号重映射到新的策略 `sessionId`；以 `(sessionId, commandId)` 共同关联。不要把旧 ACK/state 直接转交到新实例，也不要靠重建实例自动绕过未解决的 timeout。

同一会话内，session heartbeat、RSSI 与车辆快照分别使用严格递增的观测时间。相同或更早时间的重复/乱序观测不会覆盖最新值，也不会刷新 freshness；不同流可同毫秒。已退役代次的所有数据被忽略。未来/过期观测不被采纳，并清除 dwell。使用毫秒时间时，同一流同毫秒内的第一个样本胜出，调用方应保证关键状态变化有递增时间标签，或将采样节奏统一至毫秒后再串行提交。

## 候选与 pending 规则

所有候选同时要求：用户明确启用、未暂停、身份已选定/绑定、连接/认证有效、新鲜 RSSI 和最近新鲜的已知实际锁态，无 pending 且 cooldown 完成。

| 候选 | 实际锁态 | EMA 条件 | 连续 dwell | 额外前提 |
| --- | --- | --- | --- | --- |
| `UNLOCK` | `LOCKED` | `>= nearDbm` | near dwell | 无 |
| `LOCK` | `UNLOCKED` | `<= farDbm` | far dwell | 新鲜车辆快照中已确认 `STATIONARY` 和 `ALL_CLOSED` |

双阈值中间地带等待；`UNKNOWN` 锁态等待；锁车的静止/门盖任一未知也等待。阈值短暂离开、移动、打开、未知、观测过期都会立即清除已累计 dwell，即使相邻事件之间没有调用 poll。新 dwell 从下次满足条件的 poll 开始，向输出倾向更保守。断线不构成远离依据，更不产生锁车动作。

已输出候选进入 pending 后，只有以下之一释放屏障：

1. 同一个 `sessionId` 和 `commandId` 的成功 ACK，**以及**严格晚于候选发出时间、匹配目标锁态、同一命令关联的实际车辆观测；两者到达先后均可。ACK 后到时，最新车辆观测仍须新鲜且符合目标，较新的矛盾/未知状态会阻止完成。
2. 从候选发出时间起达到 `pendingTimeoutMillis`，记录 `TIMED_OUT` 并进入超时闩锁。恰好到超时时间才抵达的确认也按迟到处理。旧数据不再复用；显式 `resumeAfterTimeout` 后仍需新观测、cooldown 和新的完整 dwell。

ACK 不改变实际车辆锁态。重复/迟到 ACK、重复锁态和旧命令 ID 均不确认新请求。重连会清除旧会话观测与确认，但已输出旧请求仍占用 pending 至 timeout；新会话任何消息都不确认旧请求。暂停、禁用、认证失效和回拨也清除 dwell 与观测，但不会将既有 pending 提前解锁。普通暂停/禁用期间，同一尚有效会话的真实匹配双确认仍可结算已发出的请求，不会产生新候选。

时钟回退时，保留既有高水位、清空观测/EMA/dwell 并忽略本次输入；必须等时钟追上并重新观测。pending 与 cooldown 用非负时间差判断，回退不提前释放。即使停止指令带回退时间，暂停/禁用仍生效。

## 默认配置

| 参数 | 默认值 |
| --- | --- |
| near / far | `-70 / -82 dBm` |
| EMA alpha | `0.25` |
| near / far dwell | `1000 / 5000 ms` |
| cooldown | `15000 ms`，从最近候选输出时起算；冷却期间不累计下一次 dwell |
| RSSI 最大年龄 | `1500 ms` |
| 车辆完整快照最大年龄 | `2000 ms` |
| 会话 heartbeat 最大年龄 | `5000 ms` |
| pending timeout | `10000 ms` |

freshness 采用包含边界的 `0 <= now - observed <= maxAge`。参数构造验证有限阈值、`-127 <= far < near <= 0`、`0 < alpha <= 1`、正 dwell/freshness/timeout 和非负 cooldown。默认 RSSI/车辆 freshness 短于 far dwell，所以锁车需要连续刷新真实观测；单个远离样本不会在 5 秒后直接锁车。

## 测试证据与边界

实测结果：**56 个测试场景、418 次断言全部通过**；指定 Temurin `17.0.21+9` 执行，生产与测试均以 `--release 8 -Xlint:all -Werror` 编译，生产字节码 major version `52`。脚本每次先校验并清理本模块的 `build/` 再重建，避免旧类或旧日志混入；`-ExecutionPolicy Bypass` 只作用于本次子进程，不修改本机持久策略。

测试覆盖显式启用、绑定/认证/连接门控、EMA 瞬时尖峰、near/far 抖动、双阈值和精确 dwell 边界；freshness 包含边界、过期、未来、乱序/重复；实际锁态和静止/门盖未知；暂停/禁用、时钟倒退、重连代次和旧流量；pending 单次输出、ACK 与 state 双条件及先后交换、严格晚于 issue、错误 ID、失败 ACK、重复/迟到、精确超时、冷却、较新矛盾状态与大时间戳。新增覆盖默认短 freshness 下持续刷新才满 far dwell、单个 far 样本过期不锁车；不可变成功/超时结果、超时显式恢复、新观测门槛、旧确认及普通控制/重连不解闩锁、回拨清 ACK、session 重放不续期。

测试为固定数据的策略验证，不是 BLE 适配器、认证流程、真实服务或真车测试。真实信号噪声、人体遮挡、手机后台限制、射频距离、门/盖信号真实性和协议命令关联能力均未在本模块验证。若上层没有真实命令关联的实际锁态，不应把“最近的状态”强行标记为 pending 命令，保持 pending 等待 timeout 即可。
