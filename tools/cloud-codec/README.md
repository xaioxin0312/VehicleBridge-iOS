# WatchCloud portable F codec

已实现冻结 APK 的 WatchChan F 外层字节流程，供 Swift 通过 C ABI 调用。运行时只需 C99 标准库：固定受限 IR、只读表、四个 176 字节 key body；不读取 APK/ELF、不依赖 Python/Android/JNI、不调用平台加密或网络。该实现依据冻结静态字节模型，属于表驱动模型重建，时序不是常量时间。

## 交付与接口

- [WatchCloudCodec.h](../../ios/VehicleBridge/WatchCloudCodec.h)：公共 ABI、状态码、缓冲区契约。
- [WatchCloudCodec.c](../../ios/VehicleBridge/WatchCloudCodec.c)：受限 IR 运算、CBC、PRE、严格 base64 与填充。
- [WatchCloudProgram.inc](../../ios/VehicleBridge/WatchCloudProgram.inc)：固定 ENC/DEC 程序。ENC `[0x1a00,0x5744)` 共 3921 条，DEC `[0x5744,0x942c)` 共 3898 条。
- [WatchCloudTables.inc](../../ios/VehicleBridge/WatchCloudTables.inc)：只读常量、PRE 六张表及四个 key body。
- [generated-manifest.json](generated-manifest.json)：10 份来源的 SHA256、2 个生成 include 的 SHA256 和数据跨度。
- [model-fixtures.json](model-fixtures.json)：独立冻结 Python 模型计算的块/CBC/F 封装向量及解密证据。
- [test-results.json](test-results.json)：C 与模型交叉验证的实际结果。
- [verification-results.json](verification-results.json)：编译/检测命令、退出码、冻结来源及生成表哈希检查结果。

```c
WatchCloudStatus watch_cloud_encoded_capacity(size_t wrapped_length, size_t *capacity);
WatchCloudStatus watch_cloud_encode_f(const uint8_t *wrapped_utf8, size_t length,
                                     char *output, size_t capacity, size_t *output_length);
WatchCloudStatus watch_cloud_decode_f(const char *envelope, size_t length,
                                     uint8_t *output, size_t capacity, size_t *output_length);
```

`encode_f` 接收已完成 wrapDevice/checkcode 的字节，输出完整 `F` 前缀加 base64。capacity 包括终止 NUL；成功返回的 output_length 不包括 NUL。可先用 capacity 函数查询；也可用 NULL output/capacity=0 得到 BUFFER_TOO_SMALL 和字符数。

`decode_f` 接收完整 F 封装，返回解密后原始字节；不附加 NUL，也不做 UTF-8 替换解码或 JSON 反序列化。output=NULL/capacity=0 对非空明文返回 BUFFER_TOO_SMALL 和精确字节数，对空明文返回 OK/0。所有解码错误均保留调用方输出；BUFFER_TOO_SMALL 返回明文长度，其余错误返回长度 0。非零 capacity 配 NULL output 是 INVALID_ARGUMENT。

两种封装接口都先计算到临时缓冲区，再复制输出，支持原地别名。低层 `watch_cloud_map`、`watch_cloud_cbc` 接受完全原地或分离缓冲区，部分重叠报 INVALID_ARGUMENT。单块接口始终先复制输入。CBC 在 MODEL_FAULT 时可能已写出此前完整块；封装接口通过临时缓冲区保证事务性输出。

`watch_cloud_block` 和 `watch_cloud_cbc` 暴露 ENC0/ENC1/DEC0/DEC1，便于复核；map 接口仅做字节代换，不包含 DEX in1 的补 256 字节或 out1 的去尾。ENC1/DEC1 只有块与 CBC 模型证据。高层实现仅接受 F，S 前缀返回 INVALID_PREFIX，当前没有 S 封装 API 或内置 S expected。

C 接口进行 size_t 溢出检查，但业务消息长度上限由调用层施加。每块局部模型约 17 KiB，固定一百万步上限；已测 ENC 每块 11421 步，DEC 每块 11438 步，均 262 次 dispatcher、176 字节 key 读取、栈恢复成功。独立调用只使用局部状态，可并行调用；移动端应把较大消息计算放到非 UI 执行队列。

## 已恢复的双向顺序

F encode：

```text
already_wrapped_bytes
  -> T_PRE_DATA_IN0
  -> pad = 16 - (length % 16)
     append pad copies of native padding_table[pad] at source address 0xb250
  -> CBC ENC0, IV = T_PRE_IV0(16 zero bytes)
  -> T_PRE_DATA_OUT0
  -> canonical base64, then prefix "F"
```

F decode 独立恢复为：

```text
"F" + strict canonical base64
  -> T_PRE_DATA_IN1
  -> CBC DEC0, IV = T_PRE_IV1(16 zero bytes)
  -> T_PRE_DATA_OUT1
  -> validate/remove repeated decoded pad bytes (1..16)
  -> original bytes
```

IN1、OUT1、IV1 都直接取自独立表，而非从 *0 表求逆。6 张 PRE 表各为 256 字节排列；IN1 不是 OUT0 的逆，OUT1 不是 IN0 的逆。使用标准 AES 替代本块模型会改变结果。

DEX in1 将 mapped ciphertext 分配为原长 +256，尾部为零；out1 仅使用原始 ciphertext 长度的前缀。本实现跳过后续 16 个块，因为 CBC 解密前缀不依赖后续块。测试额外执行了 hello 的完整 +256 零字节模型，确认前缀完全一致；appVersion 也独立用 DEC0 得到了完整包裹明文。

## 与 DEX 边缘输入行为的明确差异

| 情况 | DEX WatchChan 行为 | C ABI 行为 |
| --- | --- | --- |
| 空 envelope 文本 | 直接返回空字符串 | INVALID_LENGTH |
| F/S 以外前缀 | 存在继续解码的分支 | INVALID_PREFIX；只接受 F |
| base64 空白、宽松拼写 | 交给 WatchPy.b64d | 只接受 canonical base64；拒绝空白、坏等号位置、非零尾位及 URL-safe 字母 |
| out1 末字节为 0 | 当成 256 | INVALID_PADDING |
| out1 非重复尾部 | 不检查重复字节 | 必须为 1..16 个重复 decoded padding 字节 |
| out1 原长不大于 pad | 保留整个 mapped prefix | 按严格规则去除完整 16 字节填充，编码空字节串可解得空字节串 |
| 输出字节的文本解释 | Java UTF-8 String | 返回原始字节，由 Swift 决定 UTF-8/JSON 错误处理 |

具体空明文封装为 `FlpybH7xiohrkjagBOJY5Mg==`。其 OUT1 后是 16 个 `0x10`：DEX 的 `length > pad` 条件为假，会保留该块；C 严格解码返回 0 字节。该差异写入模型向量。严格填充仅是格式校验，不是消息认证。

独立构造并验证了四个异常 pad 封装：末字节 0、17、255，以及末尾 `04 04 03 04`。它们均在模型 DEC0 后精确得到预设 padded-domain 字节，并由 C 返回 INVALID_PADDING。

## Swift wrapDevice/checkcode 契约

C 不生成设备字段，不设置业务时间，不计算 checkcode。Swift 应保留已恢复的字符串追加行为和字段顺序：

```text
ostype -> imei -> mac -> model -> sdk -> serviceTime -> mod -> checkcode
```

合并 DEVICE_DEFAULT 与调用方 override 后，前 5 项按以上顺序取值；serviceTime 是调用方传入的毫秒文本，未传时对应当前毫秒时间；mod 随后追加。冻结测试值为 `and`、`BANGCLE01234`、`00:00:00:00:00:00`、`WATCH`、`35`、`1758800000000`、`Xiaomi`。其中时间仅用于固定测试。

令 `text` 为追加 mod 后、尚未追加 checkcode 的完整原始文本：

```python
h = MD5(text.encode('utf-8')).hexdigest()  # lower-case hex text, 32 characters
checkcode = h[12:16] + h[4:8] + h[8:12] + h[0:4]
```

appendField 是字符串切片，不是通用 JSON 解析/重新序列化：

```python
if text.endswith(']'):
    text = text[:-2] + ',"' + name + '":"' + value + '"}]'
elif text.endswith('}'):
    text = text[:-1] + ',"' + name + '":"' + value + '"}'
# Otherwise unchanged; "hello" stays "hello" throughout wrapDevice.
```

这是冻结证据的观察行为，尤其 array 分支只追加至末尾对象，不是遍历整个数组。调用层应使用已约定的值格式，不额外重排 key、修整空格、改变转义或重做序列化。checkcode 计算和加入后也保留相同字节表示。

appVersion 内置输入：

```json
{"appVersion":"470","softType":"0"}
```

进入 C 前的精确 217 字节测试文本：

```json
{"appVersion":"470","softType":"0","ostype":"and","imei":"BANGCLE01234","mac":"00:00:00:00:00:00","model":"WATCH","sdk":"35","serviceTime":"1758800000000","mod":"Xiaomi","checkcode":"8c9f921072ed65b381a0b3a34906a616"}
```

padding 长 7、编码域 padding byte `0xe3`、ciphertext 为 224 字节 /14 块、F 封装为 301 字符。完整 expected 固定在 [C 已知答案测试](test_contract.c:19) 与 [模型向量](model-fixtures.json) 中。hello 的 padding 长 11、编码域 pad byte `0xef`，封装必须精确为 `FsFbBBn9/qw4cYEF9S1Jk6w==`。

Swift 应将 F encode 的返回文本直接作为外层字段值使用，不再 base64 一次；decode 的输入也包含 F 前缀。checkcode 验证、内层 AES/HMAC、服务器请求/错误处理属于上层。

## 复跑

以下均在 workspace 根目录运行，只使用已有 Python、Capstone 与 WSL GCC。没有安装依赖、登录、帐号、服务器请求或云端构建。

读取资产/映射/已知 decode 检查：

```powershell
& 'C:\Users\17200\AppData\Local\Programs\Python\Python312\python.exe' -B tools/cloud-codec/inspect_evidence.py --evidence 'D:\RJ\AI\AIII\vehicle-app-review-20261208\phone-key-recovery\whitebox-offline\core-recovery'
```

可选重建固定表及 IR（只输出本模块新文件，不修改 evidence；不要执行冻结脚本的 main）：

```powershell
& 'C:\Users\17200\AppData\Local\Programs\Python\Python312\python.exe' -B tools/cloud-codec/generate_tables.py --evidence 'D:\RJ\AI\AIII\vehicle-app-review-20261208\phone-key-recovery\whitebox-offline\core-recovery'
& 'C:\Users\17200\AppData\Local\Programs\Python\Python312\python.exe' -B tools/cloud-codec/make_model_fixtures.py --evidence 'D:\RJ\AI\AIII\vehicle-app-review-20261208\phone-key-recovery\whitebox-offline\core-recovery'
```

一条命令编译和验证（脚本内各外部程序继承 stdio，无捕获子进程管道）：

```powershell
wsl.exe --exec /usr/bin/python3 -B /mnt/d/RJ/AI/AIII/vehicle-bridge/tools/cloud-codec/run_checks.py --cc /usr/bin/gcc --sanitize
```

核心 C 与独立测试也可单独编译，不需要 Python 运行时：

```sh
cc -std=c99 -O2 -Wall -Wextra -Wpedantic -Werror \
  tools/cloud-codec/test_contract.c ios/VehicleBridge/WatchCloudCodec.c \
  -o tools/cloud-codec/test_contract
tools/cloud-codec/test_contract
```

单独模型交叉测试需要先生成动态库，然后：

```sh
cc -std=c99 -O2 -Wall -Wextra -Wpedantic -Werror -shared -fPIC \
  ios/VehicleBridge/WatchCloudCodec.c -o tools/cloud-codec/libwatchcloud.so
python3 -B tools/cloud-codec/test_codec.py
```

macOS 用 `-dynamiclib` 生成 dylib，并给测试传 `--library tools/cloud-codec/libwatchcloud.dylib`；主验证脚本会选择该扩展名。来源哈希完整核对使用保存的绝对 Windows provenance 路径，WSL 脚本将其映射到 `/mnt/d`；搬移冻结证据后应显式重建 manifest。

## 本次实际结果与证据级别

最终 `run_checks.py --cc /usr/bin/gcc --sanitize` exit 0：

- 严格 C99 `-Wall -Wextra -Wpedantic -Werror` 编译，无诊断。
- 纯 C test_contract：228 assertions PASS；hello/appVersion 双向内置 expected、0/1/15/16/17/31/32/33/255/256/257/1024 字节边界、原地、长度查询、溢出、格式错误和四种异常 pad。
- 相同 C 契约启用 AddressSanitizer + UndefinedBehaviorSanitizer：228 assertions PASS，无检测器诊断。
- test_codec：1108 assertions PASS，48 个四 key 块输出及实际步骤统计、12 个四 key 随机 IV CBC、29 个 F 信封（含 0..513 边界、全部 256 字节、UTF-8 与内嵌 NUL），双向及原地输出均匹配。
- 两个内置 encode expected 完全匹配；两个内置 ciphertext 使用独立 DEC0/PRE1 解得原文，不只做自洽往返。
- 模型共评估 482 个块；DEX +256 零后缀前缀一致。
- 10 份冻结来源哈希未变；2 个生成 include 哈希与 manifest 一致。

原始 ELF SHA256：`7b81bdc7ab6a1e7163a2378a7e6ae170dc9f71ecfc3bcc7b7bd375074acf6cd9`。本实现遵循其冻结 ARM64 字节模型；此前 DEX 级翻译在保存的 8 个块案例上全部与该模型不同，因此没有用该翻译代替核心。

这组证据证明所测有限案例与静态字节模型一致。原始 Android native 运行时 oracle、全输入等价证明、Apple Clang/iOS 真机、真实服务器响应和登录流程均尚待对应环境验证。S 高层封装和完整认证链也没有内置 expected，保留为明确缺口。此次未请求帐号或访问服务器，未修改冻结证据、旧 DK、Xcode/Swift 或其它模块；项目注册与 Swift 桥由根代理负责。
