# BYD Rebuild

独立 SwiftUI 重建工程，目标 iOS 16+。不包含或修改原始 BYDUI IPA。

## 页面和真实接入

- 首页、主题、胎压/车门、签到、账户配置、控车二级页面
- BYD 扫码授权：生成二维码、轮询授权状态并保存本机 Keychain 云会话
- BYD 官方云 adapter：车况/胎压、门锁、后备箱、闪灯/寻车、车窗、远程空调及命令回执
- BYD 车机局域网 adapter：主驾/副驾座椅通风和加热、关闭座椅、方向盘加热开/关
- 账户配置中需要填入车机 `vehicleId` 和 IP/主机名，手机与车机网络需可互通

云命令的回执状态由服务端协议给出；车机局域网命令的本地 UDP 提交不代表车端执行回执。状态页需重新读取车况核实结果。

## 工程文件

- `BYDCloudVehicleService.swift`：BYD 云会话与云控制 adapter
- `BYDCloudLoginView.swift`：扫码授权界面
- `BYDHeadUnitRelay.swift`：局域网车机命令 adapter
- `VehicleService.swift`：完整车辆命令模型
- `OfficialCloudAuthorizer.swift`、`OfficialCloudCrypto.swift`、`WatchCloudCodec.c`：BYD 官方云协议层
- `LocalHeadUnitLink.swift`、`LocalHeadUnitTextCommand.swift`：车机局域网传输与命令协议

## 本地构建

需要 macOS、Xcode 16+ 和 XcodeGen：

```sh
brew install xcodegen
xcodegen generate --spec project.yml
xcodebuild -project BYDRebuild.xcodeproj -scheme BYDRebuild \
  -destination 'generic/platform=iOS' -configuration Release \
  CODE_SIGNING_ALLOWED=NO archive \
  -archivePath build/BYDRebuild.xcarchive
```

Actions unsigned IPA 供构建检查；真机安装需要 Apple Distribution 证书及匹配 provisioning profile。
