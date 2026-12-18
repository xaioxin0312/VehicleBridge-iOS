import SwiftUI

// MARK: - 用户页（保留安卓布局，未接入能力明确标记）
@MainActor
struct DmUserView: View {
    @Environment(\.dm) private var t
    @StateObject private var cloud = DmCloudSessionModel()
    @ObservedObject var key: VehicleKeyModel
    @ObservedObject var mqtt: VehicleViewModel
    @ObservedObject var local: LocalVehicleModel
    @AppStorage("dm.themeMode") private var themeModeRaw = DmThemeMode.system.rawValue
    @AppStorage("dm.confirmControl") private var confirmControl = false
    @AppStorage("dm.cardOpacity") private var cardOpacity = 90.0

    @State private var route: DmRoute?
    @State private var showCarKey = false
    @State private var showAccountLogin = false

    private var themeMode: DmThemeMode { DmThemeMode(rawValue: themeModeRaw) ?? .system }
    private var vehicleTitle: String { cloud.vehicleTitle ?? mqtt.pairing?.vehicleId ?? "未添加车辆" }
    private var vehicleSummary: String {
        var parts: [String] = []
        if cloud.hasAuthorization { parts.append("云授权已保存") }
        if let vin = cloud.summary?.maskedVIN, !vin.isEmpty { parts.append("VIN \(vin)") }
        if mqtt.pairing != nil { parts.append("已配对车机") }
        if !cloud.errorText.isEmpty { parts.append("云会话读取失败") }
        return parts.isEmpty ? "添加车辆后开始控车" : parts.joined(separator: " · ")
    }
    private var authorizationText: String {
        if !cloud.errorText.isEmpty { return "读取失败" }
        if cloud.hasAuthorization { return "云授权已保存" }
        return key.authenticated ? "蓝牙已认证" : "未授权"
    }

    enum DmRoute: String, Identifiable {
        case carManage, connection, report, logs, scene, noticeApps, bleTune,
             cloudData, about, releaseNotes, help, disclaimer, hudSettings, widgetButtons, keepAlive, backup
        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    vehicleHeaderCard

                    DmSectionHeader(title: "车辆与钥匙")
                    DmCardBox(padding: 0) {
                        VStack(spacing: 0) {
                            DmSettingRow(icon: "car.2", title: "车辆管理",
                                         detail: cloud.hasAuthorization ? "已保存云授权" : (mqtt.pairing == nil ? "未添加" : "已配对车机")) { route = .carManage }
                            sep
                            DmSettingRow(icon: "qrcode", title: "扫码授权钥匙",
                                         detail: authorizationText,
                                         detailColor: cloud.hasAuthorization || key.authenticated ? t.success : t.textTertiary) { showCarKey = true }
                            sep
                            DmSettingRow(icon: "person.crop.circle.badge.key", title: "账号密码登录",
                                         detail: "原安卓 CN 登录链离线实现") { showAccountLogin = true }
                            sep
                            DmSettingRow(icon: "car", title: "车牌号",
                                         detail: cloud.summary?.plate.isEmpty == false ? cloud.summary?.plate : "未获取") { route = .carManage }
                            sep
                            DmSettingRow(icon: "signature", title: "车辆名称",
                                         detail: vehicleTitle) { route = .carManage }
                        }
                    }

                    DmSectionHeader(title: "应用常驻")
                    DmCardBox(padding: 0) {
                        DmSettingRow(icon: "bolt.horizontal", title: "应用常驻",
                                     detail: "待接入") { route = .keepAlive }
                    }

                    DmSectionHeader(title: "显示与控制")
                    DmCardBox(padding: 0) {
                        VStack(spacing: 0) {
                            themeRow
                            sep
                            DmSettingRow(icon: "rectangle.on.rectangle", title: "HUD 设置",
                                         detail: "打开 HUD") { route = .hudSettings }
                            sep
                            HStack(spacing: 12) {
                                Image(systemName: "lock.shield").font(.system(size: 16))
                                    .foregroundColor(t.textSecondary).frame(width: 24)
                                Text("控车二次确认").font(DmFont.body()).foregroundColor(t.textPrimary)
                                Spacer()
                                Toggle("", isOn: $confirmControl).labelsHidden().tint(t.accent)
                            }.frame(minHeight: 52).padding(.horizontal, 14)
                        }
                    }

                    DmSectionHeader(title: "桌面卡片")
                    DmCardBox(padding: 0) {
                        VStack(spacing: 0) {
                            DmSettingRow(icon: "paintpalette", title: "卡片配色", detail: "待接入") { route = .widgetButtons }
                            sep
                            HStack(spacing: 12) {
                                Image(systemName: "square.on.square.dashed").font(.system(size: 16))
                                    .foregroundColor(t.textSecondary).frame(width: 24)
                                Text("卡片透明度").font(DmFont.body()).foregroundColor(t.textPrimary)
                                Spacer()
                                Text("\(Int(cardOpacity))%").font(DmFont.caption()).foregroundColor(t.textTertiary)
                            }.frame(minHeight: 52).padding(.horizontal, 14)
                            Slider(value: $cardOpacity, in: 20...100, step: 5).tint(t.accent)
                                .disabled(true)
                                .padding(.horizontal, 14).padding(.bottom, 8)
                            sep
                            DmSettingRow(icon: "plus.rectangle.on.rectangle", title: "添加卡片到桌面",
                                         detail: "待接入") { route = .widgetButtons }
                            sep
                            DmSettingRow(icon: "square.grid.2x2", title: "卡片四个按钮",
                                         detail: "待接入") { route = .widgetButtons }
                        }
                    }

                    DmSectionHeader(title: "")
                    DmCardBox(padding: 0) {
                        DmSettingRow(icon: "sparkles", title: "智能场景",
                                     detail: "编辑") { route = .scene }
                    }

                    DmSectionHeader(title: "通知托管")
                    DmCardBox(padding: 0) {
                        DmSettingRow(icon: "bell.badge", title: "通知托管",
                                     detail: "待接入") { route = .noticeApps }
                    }

                    DmSectionHeader(title: "连接")
                    DmCardBox(padding: 0) {
                        DmSettingRow(icon: "wifi", title: "MQTT 连接状态",
                                     detail: mqtt.status.text,
                                     detailColor: mqtt.status == .connected ? t.success : t.textTertiary) { route = .connection }
                    }

                    DmSectionHeader(title: "数据")
                    DmCardBox(padding: 0) {
                        VStack(spacing: 0) {
                            DmSettingRow(icon: "square.and.arrow.down", title: "导入数据", detail: "待接入") { route = .backup }
                            sep
                            DmSettingRow(icon: "square.and.arrow.up", title: "导出数据", detail: "待接入") { route = .backup }
                            sep
                            DmSettingRow(icon: "chart.bar.doc.horizontal", title: "运行日志",
                                         detail: "查看") { route = .logs }
                            sep
                            ShareLink(item: key.diagnosticText) {
                                DmSettingRowLabel(icon: "doc.text", title: "导出诊断日志", detail: "脱敏文本", showChevron: false)
                            }.buttonStyle(.plain)
                        }
                    }

                    DmSectionHeader(title: "关于")
                    DmCardBox(padding: 0) {
                        VStack(spacing: 0) {
                            DmSettingRow(icon: "info.circle", title: "版本 \(DmAppInfo.version)") { route = .about }
                            sep
                            DmSettingRow(icon: "doc.text", title: "更新说明") { route = .releaseNotes }
                            sep
                            DmSettingRow(icon: "questionmark.circle", title: "常见问题") { route = .help }
                            sep
                            DmSettingRow(icon: "doc.plaintext", title: "免责声明") { route = .disclaimer }
                            sep
                            DmSettingRow(icon: "cloud", title: "云端数据") { route = .cloudData }
                        }
                    }

                    Text("迪联管家 iOS 移植版 \(DmAppInfo.version)")
                        .font(DmFont.micro()).foregroundColor(t.textTertiary)
                        .frame(maxWidth: .infinity).padding(.vertical, 20)
                }
                .padding(.horizontal, 16)
            }
            .background(t.bg).navigationBarHidden(true)
            .modifier(DmCloudSessionRefresh(model: cloud, refreshID: "\(showCarKey)-\(route?.rawValue ?? "root")"))
            .navigationDestination(isPresented: $showCarKey) { DmCarKeyView(key: key) }
            .navigationDestination(isPresented: $showAccountLogin) { DmAccountLoginView() }
            .navigationDestination(isPresented: Binding(
                get: { route != nil },
                set: { if !$0 { route = nil } }
            )) {
                if let r = route { destination(r) }
            }
        }
    }

    @ViewBuilder
    private func destination(_ r: DmRoute) -> some View {
        switch r {
        case .carManage:   DmCarManageView(mqtt: mqtt, key: key)
        case .connection:  DmConnectionView(mqtt: mqtt, local: local)
        case .report:      DmReportView()
        case .logs:        DmLogsView(key: key)
        case .scene:       DmSceneListView()
        case .noticeApps:  DmNoticeAppsView()
        case .bleTune:     DmBleTuneView()
        case .cloudData:   DmCloudDataView()
        case .about:       DmAboutView()
        case .releaseNotes:
            DmTextPageView(title: "更新说明", body_: "版本 \(DmAppInfo.version)\n\n\(DmAppInfo.releaseNotes)")
        case .help:        DmTextPageView(title: "常见问题", body_: DmSupportText.help)
        case .disclaimer:  DmTextPageView(title: "免责声明", body_: DmSupportText.disclaimer)
        case .hudSettings: DmHudView(mqtt: mqtt, local: local)
        case .widgetButtons: DmTextPageView(title: "桌面卡片", body_: "桌面组件尚未接入。当前版本无法添加桌面卡片，配色、透明度和快捷按钮设置暂不可用。")
        case .keepAlive:   DmTextPageView(title: "应用常驻", body_: "安卓原版的后台常驻与电池优化设置尚未接入 iOS。当前没有后台持续运行服务；连接与诊断状态以对应页面的实时显示为准。")
        case .backup:      DmTextPageView(title: "数据备份", body_: "安卓 .zip 数据导入导出尚未接入。当前可通过「导出诊断日志」分享脱敏诊断文本。")
        }
    }

    private var sep: some View { Divider().overlay(t.divider).padding(.leading, 36) }

    private var vehicleHeaderCard: some View {
        HStack(spacing: 12) {
            Image(systemName: "car.side.fill").font(.system(size: 22))
                .foregroundColor(t.textSecondary)
                .frame(width: 44, height: 44).background(t.surfaceSunken)
                .clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))
            VStack(alignment: .leading, spacing: 2) {
                Text(vehicleTitle)
                    .font(DmFont.body(.bold)).foregroundColor(t.textPrimary)
                Text(vehicleSummary)
                    .font(DmFont.micro()).foregroundColor(t.textTertiary)
            }
            Spacer()
            Button("管理车辆 ›") { route = .carManage }
                .font(DmFont.caption()).foregroundColor(t.accentText)
        }
        .padding(14)
        .background(LinearGradient(colors: [t.cardTop, t.cardBottom], startPoint: .top, endPoint: .bottom))
        .clipShape(RoundedRectangle(cornerRadius: DmRadius.lg))
        .overlay(RoundedRectangle(cornerRadius: DmRadius.lg).strokeBorder(t.border, lineWidth: 0.75))
        .padding(.top, 8)
    }

    private var themeRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "paintbrush").font(.system(size: 16))
                .foregroundColor(t.textSecondary).frame(width: 24)
            Text("主题").font(DmFont.body()).foregroundColor(t.textPrimary)
            Spacer()
            Menu {
                ForEach(DmThemeMode.allCases) { mode in
                    Button(mode.title) { themeModeRaw = mode.rawValue }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(themeMode.title).font(DmFont.caption()).foregroundColor(t.textTertiary)
                    Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold))
                        .foregroundColor(t.textTertiary)
                }
            }
        }
        .frame(minHeight: 52).padding(.horizontal, 14)
    }
}

enum DmSupportText {
    static let help = """
    1. 如何添加车辆？
    在「用户 → 车辆管理」选择官方 App 扫码授权，或扫码导入车机配对。云端车辆与车机配对分别显示，请核对车辆身份。

    2. 已授权为什么仍显示蓝牙未连接？
    云授权保存、钥匙材料就绪和蓝牙认证是独立状态。取得钥匙材料后，还需在蓝牙页选择正确设备并连接认证。

    3. 官方云车况提示 business:29？
    请查看服务端原文和回退查询结果。该错误本身不能确定车辆离线；也需核对授权、车辆参数及请求通道。已有缓存会保留并显示来源与时间。

    4. 连不上车机或没有车况？
    先确认车机采集服务运行、配对摘要与车辆一致，再点击连接。局域网连接需处于同一网络；MQTT 需正确的 Broker 地址、账号和主题。超过两分钟未更新会提示过期。

    5. 远程空调与控车二次确认？
    云远控需要完整授权和车辆参数。主页支持空调开关与目标温度，时长尚未接入。二次确认默认关闭；开启后解锁、上锁和空调开关先确认。打开尾箱始终需要确认。协议回执需结合车辆实际状态核实。

    6. 桌面卡片与备份在哪里？
    桌面组件、安卓 ZIP 备份、后台常驻和通知托管仍待接入。诊断文本可在用户页直接分享。
    """

    static let disclaimer = """
    本应用为个人学习与技术研究用途的原型移植，非官方发布版本，与比亚迪及迪联管家官方无关联。

    车辆控制存在风险。所有控车操作请在现场确认安全后执行；协议回包不代表车辆已实际执行。

    因使用本应用造成的任何车辆损坏、人身伤害或数据丢失，使用者自行承担。
    """
}

// MARK: - 运行日志
@MainActor
struct DmLogsView: View {
    @Environment(\.dm) private var t
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var key: VehicleKeyModel

    var body: some View {
        VStack(spacing: 0) {
            DmTopBar(title: "运行日志", onBack: { dismiss() })
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("当前钥匙会话的脱敏状态、GATT 清单及内存事件；应用重启后事件重新记录。MQTT 收发历史尚未接入。")
                        .font(DmFont.caption()).foregroundColor(t.textSecondary)
                    ShareLink(item: key.diagnosticText) {
                        Label("导出诊断文本", systemImage: "square.and.arrow.up")
                    }
                    Text(key.diagnosticText)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundColor(t.textPrimary)
                        .textSelection(.enabled)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
            }
        }
        .background(t.bg).navigationBarHidden(true)
    }
}
