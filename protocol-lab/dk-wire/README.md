# DK 传输与控制离线核心

这是从 `com.miktone.dmqtt` 1.26.1208 / code28 的实际手机引擎路径复原的 **离线字节模块**。不含 BLE、JNI、云 API 或凭据获取，不与 Android/iOS 诊断应用连接。测试材料都是固定公开合成输入；测试通过不表示目标宋 PLUS 接受钥匙或控制命令。

复用相邻 [DK 认证核心](<../java/README.md>) 的包私有 AES/CMAC 实现，不改变其三个生产类或 API。编译时将两个源目录一起交给 javac；不通过反射访问内部接口。

## 已实现的字节契约

| 内容 | 实现及核对依据 |
| --- | --- |
| 唤醒 | `5A A5 D5 00 00 F5 FA`；JNI `createWakeUpFrame` VA `0x2a918` |
| AppRnd | `5A A5 D6 || AppRnd8 || keyNo || FF*5 || CRC8(raw[0:17]) || F5 FA`；native helper `0x3f08c` |
| CRC | poly `07`、init `00`、无反射、xorout `00`；公开 API 第三个参数为**长度** |
| 通知 | 20 字节；头 `A5 5A` 或 `B5 5B`，尾 `F5 FA`，前17字节 CRC 与 `raw[17]` 比较 |
| dataInfo | 原 assembler 截取 `raw[2:18]`，长16，**末字节仍是外层CRC**；`payload()` 另返回不含CRC的15字节 |
| 车随机数 | `dataInfo=2A D6 keyState carRandom8 reportedCrcFlag ...`；仅两标志均1时与原引擎前进条件一致 |
| 认证回执 | `2B D8 result ...`；已观察 code1成功、96 CMAC不匹配、97 authId/keyNo不匹配 |
| 控制明文 | `DATA12 = E5 || command || counter_u16_BE || extra8`；UNLOCK=`05`，LOCK=`07` |
| 控制密文 | 与认证同样的 SHA256 派生、CMAC前4、随机数XOR、单块AES、`5B B5 ... F5 FA` |
| 控制回执 | 严格要求 `24 E5 echo result ...`，code1且echo匹配仅表示正回执；实际锁态另行确认 |
| 车辆状态 | `dataInfo[0]=3D`；仅解析 `[3]` 原始电源字段与 `[4..6]` 门盖/门锁两位码；不推断驻车状态 |
| 分片 | 20字节滑窗、最大4096字节单次输入、最多保留19字节，支持噪声、分片、合包与错误后重同步 |

源码 API：

- [DkWireCodec](<src/main/java/com/vehiclebridge/protocol/DkWireCodec.java>)：构造 wake/AppRnd，CRC及不可变通知、随机数与回执解析。
- [DkNotificationStream](<src/main/java/com/vehiclebridge/protocol/DkNotificationStream.java>)：每会话独立分片器；串行调用，断开/重连需 `reset()` 或创建新实例。
- [DkControlFrames](<src/main/java/com/vehiclebridge/protocol/DkControlFrames.java>)：仅离线构造 LOCK/UNLOCK 帧。

控制 counter 由调用方管理，严格0…65535；不静默回绕、不重试、不自行分配。当前引擎原实现先取旧计数再自增，初始计数/跨会话同步还需要目标会话验证。`extra8=null` 使用FF*8，提供时必须恰好8字节；原代码接受短输入而改填FF、长输入截前8，本模块刻意严格。输入由调用方提供，不读取手机、存储或命令行钥匙文本；调用方负责有效绑定、随机数新鲜度和认证会话。JVM/JCE 内部副本不承诺完整擦除。

## 0x3D 车门与门锁状态

`parseVehicleStatus` 仅接受已经过头尾及CRC检查的 `Notification`。实际 JNI `parseCarConditionStatus` 在 VA `0x28d5c` 要求 `dataInfo.length >=15`、`dataInfo[0]==3D`，没有校验 `[1]` 或 `[2]`。本模块由20字节通知取得固定16字节 `dataInfo`，末字节 `[15]` 是外层CRC。

| dataInfo下标 | raw下标 | 位字段 |
| --- | --- | --- |
| 3 | 5 | 整字节 `powerGearRaw`，只保留，不据此判断驻车 |
| 4 | 6 | 左前/右前/左后/右后门，依次占 bits0–1/2–3/4–5/6–7 |
| 5 | 7 | 尾门/机盖/左前锁/右前锁，依次占 bits0–1/2–3/4–5/6–7 |
| 6 | 8 | 左后锁/右后锁/尾门锁，依次占 bits0–1/2–3/4–5 |

原始两位码0/3保持原值；不把未知或保留码当成已关/已锁。`allClosuresClosed()` 要求六门盖全为1；`allDoorLocksLocked()` 只要求四门锁全为2；`reportsLockedWithClosedClosures()` 要求前两者同时成立，与原 JNI `isDoorLockLocked` VA `0x2bc1c` 的十项合取一致。`allDoorLocksUnlocked()` 只要求四门锁全为1，对应 JNI `0x2ba8c`。原综合locked不包含尾门锁，尾门锁作为独立字段公开。它们都不证明停车、对端身份、状态新鲜度或命令因果，调用层需要另外关联会话和时间。

## 两处明确的原实现差异

1. 原 `BleFrameAssembler.extractOne` `code_off=0x22a058` 调用 native `crc8(raw,0,16)`；native wrapper `0x2678c` → helper `0x39364` 的末参数是**包含的结束下标**，即17字节。catch 后 Java `BydBleCrypto.crc8(raw,0,16)` 把16当长度。本模块固定17字节，不复制回退分支的差一字节错误。合成向量分别保存两种结果。
2. `parseCtrlCmdResult` 实际 JNI `0x28a58` 直接读 `dataInfo[3]`，`parseCmdType` JNI `0x2a5cc` 直接读 `[2]`；手机路由只检查类型24。带 `24 E5` 前缀检查的是另一个 helper `0x3cb8c`，不能把 helper 条件当作实际 JNI 条件。本模块公开解析器**增加**E5检查，文档明确这是独立严格契约。

`reportedCrcFlag` 是车辆随机数报文中直接复制的字段，native parser没有在此重算；它与已校验的外层CRC分别处理。CRC只用于传输完整性，不证明对端身份或报文认证。接收端 assembler 在这条链上不做 TEA/AES 解密；旧 native `parseDataInfoFromRecvFrameWithCheckCrc` 不在此调用链。

## 离线复现

从项目根目录，使用本地 JDK17 编译为 Java8（`--release 8 -Xlint:all -Werror`）：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\protocol-lab\dk-wire\run.ps1 -JdkHome 'PATH_TO_JDK_17'
```

Java 测试读取随包固定 [wire-vectors.properties](<tests/wire-vectors.properties>)；无需 Python 或下载依赖。[独立生成器](<tests/generate_vectors.py>) 使用 Python `cryptography` 的 AES/CMAC：

```powershell
python -B .\protocol-lab\dk-wire\tests\generate_vectors.py --check
```

首次创建固定 fixture 时省略 `--check`；仅重算这些公开合成材料。脚本不接受真实凭据或网络参数。

实际结果：**297项离线检查通过**。覆盖 CRC 标准check值F4、17/16字节分歧、AppRnd三个keyNo、通知头尾/全部20字节单字节破坏、21个分片位置、噪声/合包/错误恢复/限内存、不可变返回值、随机数/认证/控制前缀、echo与result、四个独立Python控制黄金密文、counter/extra参数及解密回查DATA12。新增状态测试覆盖四个Python合成报文、每个门盖/门锁的0…3码值、各字段独立性及未建模字段变化。Java与Python独立fixture检查均实际通过。

## 证据来源

原APK SHA256：`729060738fea8575528392108589f769e2f8abdfeaaccdb658b29d940ff634b8`。

arm64 `libJniBtLib.so`：680160 bytes，SHA256 `8323b692f20ca88dd62e8d3ac9e4d03dec9debb9b0f04890e53584bd13bf79d9`，分析者已与APK ZIP entry逐字节核对。受保护段仅静态展开用于反汇编，未运行so。

native CRC helper VA `0x39364` 使用的256字节表经 GOT `0xb3ce0` 指向 VA `0xb400c`（文件偏移 `0xa400c`）。已逐项核对它与本模块 poly07、MSB-first、init0 的表完全相同；表 SHA256 为 `ee0310f0dcb9c2e67967aad1aca2694f9248514a58c19b4a7142010eb1631da5`。状态解析 JNI VA `0x28d5c`、综合锁态 VA `0x2bc1c` 与解锁谓词 VA `0x2ba8c` 均依据实际导出路径核对。

主DEX SHA256：`1b6ca1fc76743b372c357d5d2c45ed05637214ccc8648bbc753e9354a98d4d51`。

| 方法 | DEX code_off |
| --- | --- |
| BleFrameAssembler.extractOne / feed | `0x22a058` / `0x22a16c` |
| BydBleCrypto.buildCtrlFrame | `0x230778` |
| BydKeyEngine.buildCtrl | `0x234494` |
| BydKeyEngine.onCtrlReply / onNotify | `0x23549c` / `0x235664` |

原DEX、APK、so及完整反汇编位于独立分析工作区，未随源码包分发。以上偏移用于回溯静态依据；随包合成fixture独立于该工作区即可运行。没有 native 执行 oracle、云端互通或实车结果。
