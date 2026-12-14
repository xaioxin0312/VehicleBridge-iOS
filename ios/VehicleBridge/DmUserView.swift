import SwiftUI

// MARK: - 用户页（保留安卓布局，未接入能力明确标记）
@MainActor
struct DmUserView: View {
    @Environment(\.dm) private var t
    @ObservedObject var key: VehicleKeyModel
    @ObservedObject var mqtt: VehicleViewModel
    @ObservedObject var local: LocalVehicleModel
    @AppStorage("dm.themeMode") private var themeModeRaw = DmThemeMode.system.rawValue
    @AppStorage("dm.confirmControl") private var confirmControl = false
    @AppStorage("dm.cardOpacity") private var cardOpacity = 90.0

    @State private var route: DmRoute?
    @State private var showCarKey = false

    private var themeMode: DmThemeMode { DmThemeMode(rawValue: themeModeRaw) ?? .system }

    enum DmRoute: String, Identifiable {
        case carManage, connection, report, logs, scene, noticeApps, bleTune,
             cloudData, about, releaseNotes, help, disclaimer, hudSettings, widgetButtons, keepAlive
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
                                         detail: mqtt.pairing == nil ? "0 辆" : "1 辆") { route = .carManage }
                            sep
                            DmSettingRow(icon: "qrcode", title: "扫码授权钥匙",
                                         detail: key.authenticated ? "已授权" : "未授权",
                                         detailColor: key.authenticated ? t.success : t.textTertiary) { showCarKey = true }
                            sep
                            DmSettingRow(icon: "car", title: "车牌号", detail: "未设置") { route = .carManage }
                            sep
                            DmSettingRow(icon: "signature", title: "车辆名称",
                                         detail: mqtt.pairing?.vehicleId ?? "未获取") { route = .carManage }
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
                                         detail: "已关闭") { route = .hudSettings }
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
                            DmSettingRow(icon: "paintpalette", title: "卡片配色", detail: "跟随主题") {}
                            sep
                            HStack(spacing: 12) {
                                Image(systemName: "square.on.square.dashed").font(.system(size: 16))
                                    .foregroundColor(t.textSecondary).frame(width: 24)
                                Text("卡片透明度").font(DmFont.body()).foregroundColor(t.textPrimary)
                                Spacer()
                                Text("\(Int(cardOpacity))%").font(DmFont.caption()).foregroundColor(t.textTertiary)
                            }.frame(minHeight: 52).padding(.horizontal, 14)
                            Slider(value: $cardOpacity, in: 20...100, step: 5).tint(t.accent)
                                .padding(.horizontal, 14).padding(.bottom, 8)
                            sep
                            DmSettingRow(icon: "plus.rectangle.on.rectangle", title: "添加卡片到桌面",
                                         detail: "点击添加") {}
                            sep
                            DmSettingRow(icon: "square.grid.2x2", title: "卡片四个按钮",
                                         detail: "进入编辑") { route = .widgetButtons }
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
                            DmSettingRow(icon: "square.and.arrow.down", title: "导入数据", detail: "备份 .zip") {}
                            sep
                            DmSettingRow(icon: "square.and.arrow.up", title: "导出数据", detail: "备份 .zip") {}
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
            .navigationDestination(isPresented: $showCarKey) { DmCarKeyView(key: key) }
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
        case .carManage:   DmCarManageView(mqtt: mqtt)
        case .connection:  DmConnectionView(mqtt: mqtt)
        case .report:      DmReportView()
        case .logs:        DmLogsView(key: key)
        case .scene:       DmSceneListView()
        case .noticeApps:  DmNoticeAppsView()
        case .bleTune:     DmBleTuneView()
        case .cloudData:   DmCloudDataView()
        case .about:       DmAboutView()
        case .releaseNotes:
            DmTextPageView(title: "更新说明", body_: "版本 \(DmAppInfo.version)\n\n\(DmAppInfo.releaseNotes)")
        case .help:        DmTextPageView(title: "常见问题", body_: helpText)
        case .disclaimer:  DmTextPageView(title: "免责声明", body_: disclaimerText)
        case .hudSettings: DmTextPageView(title: "HUD 设置", body_: "HUD 投屏设置：亮度、镜像、显示项。需车机端支持后启用。")
        case .widgetButtons: DmTextPageView(title: "卡片四个按钮", body_: "选择桌面卡片显示的四个快捷按钮：解锁 / 上锁 / 空调 / 尾箱。")
        case .keepAlive:   DmTextPageView(title: "应用常驻", body_: "安卓原版的后台常驻与电池优化设置尚未接入 iOS。当前没有后台持续运行服务；连接与诊断状态以对应页面的实时显示为准。")
        }
    }

    private var sep: some View { Divider().overlay(t.divider).padding(.leading, 36) }

    private var helpText: String {
        """
        常见问题

        1. 连不上车机？
        确认手机与车机在同一局域网，或在「连接设置」中填写正确的 Broker 地址、端口、用户名与主题。

        2. 没有车况数据？
        车机端采集服务需在运行；本机需已订阅车况主题。顶部显示「数据已过期」时点击刷新。

        2.1 官方云车况提示 business:29？
        本机只接入「扫码/手表通道」，该通道要求车辆在线由车机回传实时快照；车辆离线时车机不推数据，查询会返回 business:29 且无读数。
        安卓版另有独立的「账号通道」（读服务端保存的最后一次上报），本机尚未接入，所以安卓登录后离线可见、本机不行。这是通道差异，重试次数再多也不会变成有数据。
        失败提示里现在会直接显示服务端原文与两步回退结果，便于判断是离线、限流还是参数问题。

        3. 蓝牙钥匙无法认证？
        需先扫码授权取得钥匙材料，并在蓝牙页选择正确设备后连接认证。

        4. 远程空调不可用？
        需先在钥匙页完成官方云授权；车辆页支持空调开关和目标温度，并查询协议回执。运行时长设置待接入，车辆实际执行结果需现场核实。

        5. 控车二次确认？
        默认关闭；开启后主页解锁、上锁及空调开关先弹确认。车窗与尾箱需先选择动作，打开尾箱始终通过确认按钮发送。钥匙专页保留独立确认。
        """
    }
    private var disclaimerText: String {
        """
        免责声明

        本应用为个人学习与技术研究用途的原型移植，非官方发布版本，与比亚迪及迪联管家官方无关联。

        车辆控制存在风险。所有控车操作请在现场确认安全后执行；协议回包不代表车辆已实际执行。

        因使用本应用造成的任何车辆损坏、人身伤害或数据丢失，使用者自行承担。
        """
    }

    private var vehicleHeaderCard: some View {
        HStack(spacing: 12) {
            Image(systemName: "car.side.fill").font(.system(size: 22))
                .foregroundColor(t.textSecondary)
                .frame(width: 44, height: 44).background(t.surfaceSunken)
                .clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))
            VStack(alignment: .leading, spacing: 2) {
                Text(mqtt.pairing?.vehicleId ?? "未添加车辆")
                    .font(DmFont.body(.bold)).foregroundColor(t.textPrimary)
                Text(mqtt.pairing == nil ? "添加车辆后开始控车" : "已配对车机")
                    .font(DmFont.micro()).foregroundColor(t.textTertiary)
            }
            Spacer()
            Button("切换车辆 ›") { route = .carManage }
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
