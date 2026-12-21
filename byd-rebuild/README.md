# BYD Rebuild

独立 SwiftUI 参考重建工程，目标 iOS 16+。主页、主题、胎压/车门、签到、账户和控车页面按参考截图组织；原始 BYDUI IPA 不在本工程中，也不会被修改。

## 当前页面

- 首页：续航、电量/油量、车辆主视觉、解锁/寻车/后备箱、空调、地图、胎压与车门入口
- 控车：车门解锁/上锁、后备箱、闪灯寻车、座椅通风/加热、方向盘加热、车窗、远程空调
- 胎压与车门：四轮压力、四门/车窗/前后舱盖、12V 蓄电池和里程信息
- 车控皮肤主题：主题卡片和车辆视觉预览
- 签到：积分、每日签到、自动签到、推送状态
- 账户配置：账号模式、VIN、品牌网别、PIN 和本地配置入口

- BYD 云扫码授权页：调用 `OfficialCloudAuthorizer` 生成二维码、轮询扫码状态并保存本机 Keychain 会话
- 云控 adapter：门锁、后备箱、闪灯/寻车、车窗、远程空调及车况/胎压
- 座椅通风/加热：通过账户配置页填写车机 `vehicleId` 和 IP，使用已恢复的局域网命令传输
- 当前已恢复协议没有方向盘加热命令；该按钮会报告未支持，不映射到其他车辆动作

## 控车命令模型

`VehicleService.swift` 已将 UI 动作拆分为独立的 `VehicleAction`，包括门锁、后备箱、闪灯、空调、车窗、座椅和方向盘加热等命令。当前默认仍使用 `DemoVehicleService`，它不会发送 HTTP、BLE 或车辆指令。

要启用真实车辆控制，需要实现 `VehicleService` adapter，并提供：

- BYD 登录/会话获取方式
- 车辆列表及 VIN 获取方式
- 车辆状态与胎压接口
- 各远程命令的请求格式、参数和回执格式
- 会话刷新、错误码和超时处理

拿到这些接口后，把 `BYDRebuildApp` 中的 `DemoVehicleService()` 替换为实际 adapter 即可，UI 命令模型已预留。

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

当前 Actions 产物是 unsigned IPA；真机侧载还需要 Apple Distribution 证书和匹配 provisioning profile。
