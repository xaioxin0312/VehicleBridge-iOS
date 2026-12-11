# VehicleBridge 手机诊断 0.1.0 验证记录

日期：2026-12-11（Asia/Shanghai）。本记录只覆盖本轮手机诊断与离线协议工作；原 1.0.0 验证记录保存在源码压缩包内的 `VehicleBridge/VALIDATION.md`。本轮没有目标 Android 手机、iPhone 或车辆连接，也没有部署 Broker。

## 交付范围

- Android 手机诊断：前台扫描、手选设备、GATT 结构记录、所选设备 JSON 导出。
- iOS：保留 MQTT 车况页，新增前台 BLE 诊断及冻结快照保存/分享源码。
- MQTT 网页/车机采集端：沿用已有实现；本轮不新增服务器或已配置账号。
- 数字钥匙：离线协议复原和自测；本轮 APK/iOS 未接入钥匙绑定、认证或控制命令。

## Android 构建与 APK 核验

本机工具：JDK 17.0.21、Gradle 8.8、Android SDK 36 / build-tools 36.0.0。使用本机已安装的 Gradle 执行，避免 wrapper 首次下载。

```powershell
$env:JAVA_HOME = 'PATH_TO_JDK_17'
$env:PATH = "$env:JAVA_HOME\bin;$env:PATH"
& 'PATH_TO_GRADLE_8_8\bin\gradle.bat' :phone-diagnostics:assembleRelease :phone-diagnostics:lintRelease --offline --console=plain
```

执行结果：`BUILD SUCCESSFUL in 23s`，48 tasks（14 executed、34 up-to-date），exit 0。构建日志有 AGP 8.6.1 对 compileSdk 36 的测试覆盖提示及旧 Android API 提示，未被解释为真机兼容性通过。

| 项目 | 实际结果 |
| --- | --- |
| 包名 | `com.vehiclebridge.diagnostics` |
| versionName / versionCode | `0.1.0` / `1` |
| minSdk / targetSdk / compileSdk | `26` / `35` / `36` |
| APK 大小 | 21,448 bytes |
| APK SHA-256 | `cf4df3cf43ce50ce52c04139a2194cc623d93aaaaf9813d570c3486ebe1046a2` |
| apksigner | `Verifies` / exit 0，v2 签名 |
| 签名证书 | RSA 2048，单签名；CN=VehicleBridge,O=Local,C=CN |
| 证书 SHA-256 | `b4f39bd3246827711b6d25b455eee03ff11dc1737af145197eba88bceb5c1bd5` |
| 权限 | legacy BLUETOOTH/BLUETOOTH_ADMIN（maxSdk30）、BLUETOOTH_SCAN、BLUETOOTH_CONNECT、粗略/精确定位 |
| 网络/后台 | 无 INTERNET 权限、无 service 或后台扫描组件 |

独立核验使用 aapt 与 apksigner 读取实际 APK，并对照 output-metadata.json；APK hash 另经主进程复核。

Lint：**0 errors / 5 warnings**。

| 警告 | 数量 | 状态 |
| --- | --- | --- |
| OldTargetApi | 1 | 目标 API35，设备兼容性仍需实测 |
| DataExtractionRules | 1 | 已有 allowBackup=false；Android12+ 数据迁移配置待后续补充 |
| MissingApplicationIcon | 1 | 当前诊断版未提供专用图标 |
| SetTextI18n | 2 | 当前简体中文诊断文本使用代码字符串 |

源码审查覆盖：API 权限分支、扫描/连接超时、回调代次隔离、主线程状态、迟到回调、切后台断开、Android35 窗口 insets、Android12 精确/粗略定位同时申请、导出冻结快照及 Activity 重建恢复、后台文件写入、旧 Activity 引用释放。未以审查结论替代硬件测试。

## iOS 源码和工程检查

`python -B tools/check_structure.py` 实际运行结果：

```text
Structure checks: PASS (Xcode references, 6 Swift paths, Info.plist, iOS 16 UI, portable Gradle wrapper)
No Swift/Xcode compilation performed.
```

另外完成独立完整 OpenStep PBX/plist/源码契约检查：39/39 静态断言通过；28 个唯一 PBX 对象，无悬空引用；6 个 Swift 源文件各入 Sources 一次；4 个构建配置为 iOS16 / Swift5。专门复读了蓝牙 resetting/unknown、旧连接退役、迟到连接取消及 poweredOn 前置条件。

冻结候选文件：

下列路径均相对源码压缩包内的 `VehicleBridge/`，单独下载本记录时请先解压源码：

| 包内路径 | SHA-256 |
| --- | --- |
| `ios/VehicleBridge/BLEDiagnosticsManager.swift` | `71edf9a056d644a3ac6be442081d5464e3c9767685f0ce513cbf7f9f9f69ac95` |
| `ios/VehicleBridge/BLEDiagnosticsView.swift` | `c25750a04a32021de79b36122eac39bf42b0dc9b3e48cac8d260226ccdbc5008` |
| `ios/VehicleBridge/ContentView.swift` | `b44963c76c6f146721caa7adc3b23897305080c4f8f9345bd0af1e29e3b2b8e6` |
| `ios/VehicleBridge/Info.plist` | `52cce8e723e43ecf2d8a630e5305806c9322a415cf7f72e8b79acd4d358b4420` |
| `ios/VehicleBridge.xcodeproj/project.pbxproj` | `82d834de1d0154b3642fae51c842fa79bbb78e2e177a92913ad0fe842b91f35f` |

扫描限 15 秒，连接限 20 秒，GATT 发现限 30 秒；扫描80设备、32服务、128特征、256描述符、64错误、4个待结束旧会话上限。报告只含所选设备，不读/写特征或描述符值，不订阅通知，不调用 readRSSI，不含后台 BLE 模式或状态恢复。进入后台/离开 BLE 页结束本轮操作。JSON 在主 actor 冻结后由后台任务编码、原子保存，通过系统分享已保存文件；有限 UIApplication background task 仅覆盖导出。

本机 Windows/WSL 未提供 Swift/swiftc/xcodebuild。**尚未执行 Swift/Xcode 编译、签名、安装或 iPhone/车辆测试。**

## 离线协议证据

手机样本为 `com.miktone.dmqtt` 1.26.1208 / code28。主业务 DEX 3,569,436 bytes / 2,463 classes，长度、SHA-1 与 Adler-32 一致；辅助 DEX 保留原恢复字节，头 SHA-1 不匹配问题保留记录。

已复核国区 WatchApiClient 的扫码→token→vehicleInfo/blueInfo 链路、材料字段与协议分支。内层 AES/HMAC/MD5 的 5 个 APK 固定期望及 5 个边界核对合计 **10/10**。没有运行云端登录、二维码绑定或获取用户钥匙。

外层 WatchChan 的有界 ARM64 静态指令模型已经结合 PRE/CBC/padding 封装匹配 APK 内置固定期望：`hello` 为16字节/1个CBC块，`appVersion` 为224字节/14个CBC块，两项均逐字节一致；外层字段封装/checkcode也匹配。8/8固定核心用例正常返回，双向各16项初始化映射和36组轮索引集合检查通过。主进程完整复读模型与封装脚本，另写封装实现、使用同一指令模型且改变寄存器初始化种子复核，三项比较均通过；这不是第二套独立指令模型。纯DEX Wbsk translation仍与该模型有具体差异。没有执行原生so/JNI，未证明全输入域等价，也未验证完整解密封装或云端互通；该通道尚未接入手机云客户端。白盒模型及原样本位于独立研究工作区，本次源码包不包含它们。

手机 libJniBtLib 的受保护字节段已在离线工作区静态展开用于反汇编，308/308个导出区可解码；原APK entry逐字节核对。CRC256项表与poly07/MSB/init0完整一致。未执行原生so/JNI。

| 新增模块 | 实际运行结果 | 覆盖内容 |
| --- | --- | --- |
| `protocol-lab/java` | 118项通过；Python四组合成fixture一致 | FIPS AES、RFC4493全部四CMAC向量、DK认证帧、严格长度/ASCIIhex、防御副本与并发 |
| `protocol-lab/dk-wire` | 297项通过；Python独立向量一致 | 唤醒/AppRnd、CRC17与原回退16差异、通知分片/合包/噪声恢复、认证/控制回执、四组控制密文、counter/extra边界、0x3D门盖与锁态 |
| `protocol-lab/proximity-java` | 56个场景 / 418项断言通过；主进程另目录独立重编译复跑一致 | 默认关闭、双阈值/EMA/稳定窗口、观测过期与断档、身份/会话代次、即时pending、回执+实际锁态双确认、超时结算与显式恢复、乱序/重放/时钟回拨 |

三个模块实际使用 JDK17.0.21，`javac --release 8 -Xlint:all -Werror`。认证JAR SHA256为 `b799f4140c9132d040b3dceee2ce71bde37a60b276508f51dd08da999f6afd29`；无感策略JAR为 `85df3c8ea0528323bb0dae7a3acad8e2cc698fc59a0efed364b801a62a925115`，策略独立编译另加 `-encoding UTF-8`，字节码major52。协议源码随包，构建输出与原APK/DEX/so/完整反汇编不随包；测试固定公开合成输入和事件，不读取设备、账号或真实钥匙。

无感策略的 `lastOutcome()` 保留不可变命令/会话/动作及 `CONFIRMED` 或 `TIMED_OUT`。超时清空观测并闩锁所有候选；只有显式 `resumeAfterTimeout` 清除闩锁且再次清观测，需新证据及完整稳定窗口；普通启用、取消暂停、重连及迟到回执均不清除闩锁。独立只读审查完整覆盖518行生产源码、971行测试与103行README，当前单线程/同单调时钟契约下未发现实质缺陷。真实命令关联、快照完整性、跨实例session owner代次/队列清理与手机后台仍依赖上层接入；策略只生成候选，不发BLE字节。

0x3D解析仅检查dataInfo首字节3D；原JNI要求长度>=15，当前通知产生16字节且末位是外层CRC。已验证门盖/四门锁/尾门锁位图及十项合取locked，保留0/3原始码；`powerGearRaw`不参与驻车推断。独立只读审查覆盖三个生产类与后续状态扩展，未发现实质问题。原App的`requestStatus`在LIVE状态下安排查询后立即回调缓存`_status`，并非等待新通知；0x24是控制回执路由，0x3D是实际状态路由，CarStates的0x36另有用途。查询封包的版本2加密、主动上报时机和真实命令关联尚未收敛，独立模块未增加查询发送API。离线结果尚无目标车辆接受证据，手机诊断APK未连接这些模块。

## 打包与保留规则

新交付使用 `tools/package_phone_diagnostics.py`，输出独立 `dist/phone-diagnostics-0.1.0/`。仅纳入白名单源码和已审核 APK，排除缓存、构建输出、本机路径配置、签名私钥、证书密钥及个人凭据。ZIP 检查 CRC、重复路径与父目录穿越，发布清单逐项记录大小/hash。打包前后核对原 1.0.0 清单全部六项文件及原清单/hash文件，避免覆盖历史发布。

主进程实际运行 `python -B tools/validate_phone_release.py` 预检通过：源码输入63个文件、客户端输入39个文件、41处可移植Markdown链接、5个冻结iOS文件、8个历史制品及清单。`python -B tools/check_structure.py` 再次通过。发布后使用 `python -B tools/validate_phone_release.py --published` 核对清单数量/范围、5项制品的大小/hash、SHA256SUMS、ZIP精确文件集及每项内容hash、独立说明文档一致性；发布前预检不代替该发布后核验。

## 仍待实际验证

1. Android 手机的扫描、GATT、权限变化、保存界面与进程生命周期。
2. Mac/Xcode 编译及 iPhone 蓝牙、导出、锁屏与生命周期。
3. 目标车机 OEM 取数权限和真实指标单位。
4. 实际 Broker/WSS/HTTPS 部署与手机远程联调。
5. 目标车辆的真实服务结构、绑定材料类别及协议分支。
6. 认证后的手动开锁/锁车、回执与实际锁态反馈。
7. 上述通过后再验证无感阈值、车辆条件、后台恢复及休眠场景。

手机端操作步骤见 [手机连接说明](<PHONE-CONNECTION.md>)。
