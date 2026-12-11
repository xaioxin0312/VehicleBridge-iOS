# VehicleBridge DK auth 离线协议实验模块

已实现从恢复后的手机 DEX 核对的 **DK auth 认证帧构造**。这是纯 Java/JCE 离线核心，尚未接入手机 BLE。构建和测试不联网、不调用 BLE/JNI、不读取或导入车辆/个人凭据；测试只包含固定公开的合成材料。离线结果不构成宋PLUS 或任何车辆的兼容性结论。

本目录独立于现有 Android/iOS/诊断应用。生产 API 只有认证帧构造及严格 hex 解码适配；JNI handshake、唤醒、随机数交换、响应解析、commands 均未实现。本模块与独立 native 分析没有运行或构建依赖。

## API 和参数契约

```java
package com.vehiclebridge.protocol;

public final class DkAuthFrames {
    public static byte[] build(byte[] dk, byte[] carRandom, byte[] appRandom);
    public static byte[] decodeDkHex(String dkHex); // 可选的严格文本适配
}
```

- `dk` 是 **16 个原始字节**，即 32 个 hex 字符解码后的值；不是 32 字节的 ASCII hex 文本。
- `carRandom`、`appRandom` 各为 **8 字节**，保持这个先后顺序。
- 三个 byte[] 参数均校验非 null 和精确长度。格式/长度错误抛 `IllegalArgumentException`，诊断文本不回显输入内容。
- `decodeDkHex` 只接受恰好 32 个 `[0-9A-Fa-f]` ASCII 字符。空白、奇数长度、`0x` 前缀、分隔符、非 hex、Unicode 数字均报参数错误，不做 trim 或截断。
- 输入在计算前防御复制，调用方数组保持原值；每次返回新的 20 字节数组。类无会话字段、无缓存、无日志、无 I/O。
- 方法退出时尽力清零其自行分配的 DK 副本、随机数副本、派生材料和工作缓冲，并 reset digest。JVM/JCE provider 内部副本和不可变 String 的生命周期由运行时管理，这不是可证明的全内存擦除承诺。调用方仍拥有其输入及可选解码返回值。
- JCE 异常封装为 `IllegalStateException`。Java 端只依赖 SHA-256、AES/ECB/NoPadding。

计算步骤：

```text
H       = SHA256(dk || carRandom8 || appRandom8)
EK      = H[0:16]
CK      = H[16:32]
DATA12  = D8 || FF FF FF FF FF FF FF FF FF FF FF
M16     = DATA12 || AES-CMAC(CK, DATA12)[0:4]
X       = M16 XOR (carRandom8 || appRandom8)
frame20 = 5B B5 || AES-128-ECB(EK, X) || F5 FA
```

AES 为单个 16 字节块且无 padding；CMAC 按 RFC 4493 生成完整 16 字节标签，拼帧仅截取前 4 字节。包私有 CMAC 实现支持多块输入，以便完整验证 RFC 4493 的 4 个标准向量；这没有扩展协议帧种类。

## DEX 证据与长度依据

先读外部工作区的恢复报告 `vehicle-app-review-20261208/phone-key-recovery/report.md`，再逐段读取同目录的 `phone-focus-disassembly.txt`。这两个证据文件及恢复 DEX **未随模块/发布包附带**；下表和本节摘要保留核对依据，无需外部文件即可理解协议与参数约束。表中 `code_off` 是 DEX code_item 起点，`+0xNN` 是指令区内字节偏移；导出行号不是 Java 源码行号。普通 code_item 的原文件位置为 `code_off + 0x10 + 相对偏移`。

| 已核对内容 | 方法、code_off、指令位置 | 导出行号 |
|---|---|---|
| AES ECB / NoPadding | `BydBleCrypto.aesEcbEncryptBlock` `0x230320` | 26192 |
| 随机数均 8 字节、DATA12 12 字节；MAC 截4、XOR、帧头尾 | `build5bb5` `0x230368` `+0x00..+0xbe` | 26207 |
| 原始 hex 解码器会按 length/2 分配，且未检查 Character.digit 返回负数 | `hexToBytes` `0x2304cc` `+0x10..+0x64` | 26300 |
| CMAC 子密钥左移、Rb=0x87、0x80 padding、截前4字节 | `aesCmac4` `0x2305c4` `+0x5c..+0xfa` | 26363 |
| 固定 DATA12 = D8 + 11 FF | `buildAuthFrame` `0x23071c` `+0x1e..+0x42` | 26452 |
| SHA-256 输入顺序、EK/CK 切分 | `deriveKeys` `0x230924` `+0x2a..+0x6e` | 26580 |
| 原 selfTest 输入及实际检查内容 | `selfTest` `0x2309b0` | 26610 |
| 引擎默认 Java 分支及 native 回落 | `BydKeyEngine$startDkHandshake$1.invoke$lambda$8` `0x233658` | 29089 |
| 已恢复业务层的 DK 长度/字符谓词 | `CarKeyStore.hasDk` `0x237c98` `+0x08..+0x98` | 33086 |

**16 字节限制的依据是 `CarKeyStore.hasDk`，不是 AES 密钥长度推测。** 它要求 `getDk().length()==32`，逐字符接受 `Character.isDigit`、A-F、a-f。底层 `deriveKeys`/`hexToBytes` 自身未实施同样的长度与字符校验，原 helper 还存在奇数截断和非法字符松散处理。因此本模块明确将业务层已证实的 32 字符长度映射为 raw DK 的 16 字节，并把文本入口收紧到 ASCII hex；不复刻原 helper 的松散行为，也不声称原 helper 自身拒绝其它长度。

原 `selfTest` 使用 DK=`0123456789ABCDEF0123456789ABCDEF`、car=`0001020304050607`、app=`1011121314151617`。它仅核对 20 字节、头尾和重复调用确定性，**没有硬编码黄金密文**。本模块同输入的预期密文由 Python cryptography 独立计算，没有把 Java 本身输出当期望。

读取时的 SHA-256：

```text
report.md
8210b4b625a4a82544f1a76da1008b43ce91aae1a6b3d123b4ec2f1345542c75
phone-focus-disassembly.txt
b616aa4ce5bc2c0805c93f292ca946df7feee77245b2cabcf034bbde7b7bd114
baiduprotect1.jar.phone.dex
1b6ca1fc76743b372c357d5d2c45ed05637214ccc8648bbc753e9354a98d4d51
```

标准测试来源：[RFC 4493 §4](<https://www.rfc-editor.org/rfc/rfc4493#section-4>)、FIPS 197 Appendix C.1 的 AES-128 已知答案。

## 构建及离线测试

工具/技能检查结果：当前技能目录没有普通 Java/密码学实现的匹配技能；采用本地 JDK/CLI。生产代码和测试均用 Java 8 语法，JDK 17 的 `--release 8 -Xlint:all -Werror` 编译；库 class major version 为 52。生产库没有第三方 Java 依赖。

从 VehicleBridge 工作区运行（本机已验证 JDK 17.0.21）：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\protocol-lab\java\run.ps1 `
  -JdkHome 'D:\RJ\AI\AIII\lx-car\toolchain\jdk\jdk-17.0.21+9'
```

脚本也支持通过 `JAVA_HOME` 或 PATH 上的 javac 找本地 JDK 17。上面的进程级执行策略参数用于本机的未签名脚本策略，不修改持久系统策略。脚本所有输出写入本目录的 `build/`，生成测试日志和仅包含 3 个生产 class 的可复现 JAR；固定 entry 时间，无 manifest/测试类/测试材料。

也可从本模块目录直接运行 JDK（避开脚本执行策略）：

```powershell
$jdkBin = 'D:\RJ\AI\AIII\lx-car\toolchain\jdk\jdk-17.0.21+9\bin'
New-Item -ItemType Directory -Force -Path build\classes | Out-Null
$sources = @(Get-ChildItem src\main\java,src\test\java -Recurse -Filter '*.java' |
  Sort-Object FullName | ForEach-Object { $_.FullName })
& "$jdkBin\javac.exe" --release 8 -Xlint:all -Werror -encoding UTF-8 -d build\classes @sources
if ($LASTEXITCODE -ne 0) { throw 'javac failed' }
& "$jdkBin\java.exe" -cp build\classes com.vehiclebridge.protocol.ProtocolSelfTest `
  tests\vectors\golden-frames.properties
if ($LASTEXITCODE -ne 0) { throw 'self-test failed' }
```

[独立黄金帧生成脚本](<tests/generate_golden.py>) 使用本机 Python 3.12 / cryptography 50.0.2；这是测试 fixture 复算工具，Java 编译/运行无需 Python。Java 测试直接读取已固定的 [合成黄金帧](<tests/vectors/golden-frames.properties>)，不会调用生成器或安装依赖。

```powershell
& 'C:\Users\17200\AppData\Local\Programs\Python\Python312\python.exe' -B `
  .\protocol-lab\java\tests\generate_golden.py --check
```

`--check` 只比较；省略该参数会重写本目录内的固定合成 fixture。脚本没有参数可导入真实凭据，也不读取设备或网络。

实测 **118 项离线检查通过**：

- AES-128 FIPS 197 C.1 已知答案，输入不变。
- RFC 4493 全部 4 个完整 CMAC 标签，消息长度 0、16、40、64 字节。
- 4 组 Python cryptography 独立合成黄金帧：原 DEX 自检输入集、全零、高位字节、非对称输入。
- 精确 20 字节、5BB5/F5FA 头尾、解密回查 D8+11FF、CMAC 前4、XOR、car/app 顺序及各输入参与。
- raw DK / 随机数的 null、长度错误，严格 hex 的奇数/超长/非 hex/空白/前缀/分隔符/Unicode 输入。
- 参数异常不回显合成 DK；输入不变、返回独立数组、返回后修改输入/输出隔离；无持久敏感字段；4×16 次并发构造。

黄金帧（全部为公开合成输入）：

| 用例 | 20 字节帧 |
|---|---|
| dex_selftest_inputs | `5BB58883571ACB9F221D2B6954423AFC15F8F5FA` |
| all_zero | `5BB5A48B9A3FC8333DA3B32B54D8A1F8D2F5F5FA` |
| high_bits | `5BB54C1541969FC72A0ADD1A27129A000D2EF5FA` |
| asymmetric | `5BB521E17EEBB448F504E2262AF280D97E04F5FA` |

输出 SHA-256：

```text
build/dk-auth-protocol-lab.jar
b799f4140c9132d040b3dceee2ce71bde37a60b276508f51dd08da999f6afd29

tests/vectors/golden-frames.properties
8d685ccb46a155b1db45d7978708473ac5fc2630245c1fd028ec4f1b7a2c8bea

dex_selftest_inputs 的原始 20 字节帧
7f9e0bebb56723c0cef7fc66b325760914f7c5668fcd3405b450a35d1e35d6f5
```

## 改变清单

全部新增文件都在 `protocol-lab/java/`：

- [DkAuthFrames.java](<src/main/java/com/vehiclebridge/protocol/DkAuthFrames.java>)：唯一公开协议类及严格 hex 适配。
- [Aes128.java](<src/main/java/com/vehiclebridge/protocol/Aes128.java>)、[AesCmac.java](<src/main/java/com/vehiclebridge/protocol/AesCmac.java>)：包私有 JCE/AES-CMAC 构件。
- [ProtocolSelfTest.java](<src/test/java/com/vehiclebridge/protocol/ProtocolSelfTest.java>)：自包含测试程序。
- [run.ps1](<run.ps1>)：JDK 17 编译、测试、可复现 JAR。
- [generate_golden.py](<tests/generate_golden.py>) 和 [golden-frames.properties](<tests/vectors/golden-frames.properties>)：独立合成向量。
- 本 README，以及本目录 `build/` 中的日志、class、JAR、验证记录/哈希清单。

本代理的写入仅限本目录，未修改现有 app、phone-diagnostics、ios、dist、tools 或根文档，未进行项目集成。范围对照记录 `excluded-comparison.json` 以文件路径、长度和毫秒级 UTC 修改时间核对 363 个任务开始时的受保护文件，均未变化；协作期间有 1 个根文档新增，已在该记录中单列。元数据对照不是内容哈希基线。上述协议结论的实测范围为离线构造与合成向量一致性；最终验证细节保存在 `VALIDATION.md`。这两个文件仅为本地 `build/` 目录中的验证记录，未随发布包附带；发布包排除所有 `build/` 目录。
