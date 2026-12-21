# BYD Rebuild

独立的 SwiftUI 参考重建工程，目标为 iOS 16+。页面按静态分析中观察到的首页、控车、车况、我的等入口组织；界面细节属于近似重建，不包含 BYDUI 原二进制，也不会修改原始 IPA。

## 当前功能

- 首页车辆卡片、快捷控车入口、签到与能耗占位卡片
- 控车页：门锁、座椅通风、车窗、空调等操作入口
- 车辆状态与账号页面
- `VehicleService` 协议及演示服务，后续可接入独立实现的认证服务或车端服务
- 演示服务不发送 HTTP、BLE 或车辆指令；默认状态明确显示尚未接入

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

未签名 archive 用于构建检查，不能直接安装。生成可安装 IPA 需要 Apple Distribution 证书以及匹配 `com.example.bydrebuild` 的 Ad Hoc profile。

## GitHub Actions 签名

工作流：`.github/workflows/ios-build.yml`

仓库需要设置以下 Actions secrets 才会导出 Ad Hoc IPA：

- `APPLE_P12_BASE64`：Distribution `.p12` 文件的 base64 内容
- `APPLE_P12_PASSWORD`：该 `.p12` 的密码
- `APPLE_PROFILE_BASE64`：匹配 `com.example.bydrebuild` 的 Ad Hoc provisioning profile 的 base64 内容
- `APPLE_TEAM_ID`：Apple Developer Team ID

未设置这些 secrets 时，工作流仍会生成未签名 `.xcarchive`。签名时使用的 profile 必须包含对应 bundle ID 与分发证书。

## 车辆服务接口

实现 `VehicleService` 的 `refreshSnapshot()` 和 `submit(_:)`，再将 `BYDRebuildApp` 中的 `DemoVehicleService()` 替换为真实 adapter。当前无 BYDUI 源码、协议定义、凭证或车端联调证据，因而服务仍保持演示状态。
