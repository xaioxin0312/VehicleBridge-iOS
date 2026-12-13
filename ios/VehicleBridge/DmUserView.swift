import SwiftUI

// MARK: - 用户页（1:1 复刻截图 4/5/6：车辆与钥匙 / 应用常驻 / 显示与控制 / 桌面卡片 / 智能场景 / 通知托管 / 连接 / 数据 / 关于）
@MainActor
struct DmUserView: View {
    @Environment(\.dm) private var t
    @ObservedObject var key: VehicleKeyModel
    @ObservedObject var mqtt: VehicleViewModel
    @AppStorage("dm.themeMode") private var themeModeRaw = DmThemeMode.system.rawValue
    @State private var showCarKey = false
    @State private var showConnection = false
    @State private var showReport = false
    @State private var showLogs = false

    private var themeMode: DmThemeMode { DmThemeMode(rawValue: themeModeRaw) ?? .system }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 0) {
                    // 顶部车辆概览卡
                    vehicleHeaderCard

                    DmSectionHeader(title: "车辆与钥匙")
                    DmCardBox(padding: 0) {
                        VStack(spacing: 0) {
                            DmSettingRow(icon: "car.2", title: "车辆管理", detail: "0 辆")
                            divider
                            DmSettingRow(icon: "qrcode", title: "扫码授权钥匙",
                                         detail: key.authenticated ? "已授权" : "未授权",
                                         detailColor: key.authenticated ? t.success : t.textTertiary) { showCarKey = true }
                            divider
                            DmSettingRow(icon: "car", title: "车牌号", detail: "未设置", action: {})
                            divider
                            DmSettingRow(icon: "signature", title: "车辆名称", detail: "未获取", action: {})
                        }
                    }

                    DmSectionHeader(title: "应用常驻")
                    DmCardBox(padding: 0) {
                        DmSettingRow(icon: "bolt.horizontal", title: "应用常驻",
                                     detail: "守护中", detailColor: t.warning, action: {})
                    }

                    DmSectionHeader(title: "显示与控制")
                    DmCardBox(padding: 0) {
                        VStack(spacing: 0) {
                            themeRow
                            divider
                            DmSettingRow(icon: "rectangle.on.rectangle", title: "HUD 设置", detail: "已关闭", action: {})
                            divider
                            HStack {
                                Image(systemName: "lock.shield").font(.system(size: 16))
                                    .foregroundColor(t.textSecondary).frame(width: 24)
                                Text("控车二次确认").font(DmFont.body()).foregroundColor(t.textPrimary)
                                Spacer()
                                Toggle("", isOn: .constant(true)).labelsHidden().tint(t.accent)
                            }.frame(minHeight: 52)
                        }
                    }

                    DmSectionHeader(title: "桌面卡片")
                    DmCardBox(padding: 0) {
                        VStack(spacing: 0) {
                            DmSettingRow(icon: "paintpalette", title: "卡片配色", detail: "跟随主题", action: {})
                            divider
                            DmSettingRow(icon: "square.on.square.dashed", title: "卡片透明度", detail: "90%", action: {})
                            divider
                            DmSettingRow(icon: "plus.rectangle.on.rectangle", title: "添加卡片到桌面", detail: "点击添加", action: {})
                            divider
                            DmSettingRow(icon: "square.grid.2x2", title: "卡片四个按钮", detail: "进入编辑", action: {})
                        }
                    }

                    DmSectionHeader(title: "")
                    DmCardBox(padding: 0) {
                        DmSettingRow(icon: "sparkles", title: "智能场景", detail: "未配置", action: {})
                    }

                    DmSectionHeader(title: "通知托管")
                    DmCardBox(padding: 0) {
                        DmSettingRow(icon: "bell.badge", title: "通知托管", detail: "托管中 · 0 个应用",
                                     detailColor: t.success, action: {})
                    }

                    DmSectionHeader(title: "连接")
                    DmCardBox(padding: 0) {
                        DmSettingRow(icon: "wifi", title: "MQTT 连接状态",
                                     detail: mqtt.status == .connected ? "已连接" : "未配置",
                                     detailColor: mqtt.status == .connected ? t.success : t.textTertiary) { showConnection = true }
                    }

                    DmSectionHeader(title: "数据")
                    DmCardBox(padding: 0) {
                        VStack(spacing: 0) {
                            DmSettingRow(icon: "square.and.arrow.down", title: "导入数据", detail: "备份 .zip", action: {})
                            divider
                            DmSettingRow(icon: "square.and.arrow.up", title: "导出数据", detail: "备份 .zip", action: {})
                            divider
                            DmSettingRow(icon: "chart.bar.doc.horizontal", title: "运行日志", detail: "查看", action: { showLogs = true })
                            divider
                            DmSettingRow(icon: "doc.text", title: "导出诊断日志", detail: "txt", action: {})
                            divider
                            HStack {
                                Image(systemName: "waveform.path.ecg").font(.system(size: 16))
                                    .foregroundColor(t.textSecondary).frame(width: 24)
                                Text("灭屏诊断（每 2 秒记录）").font(DmFont.body()).foregroundColor(t.textPrimary)
                                Spacer()
                                Toggle("", isOn: .constant(false)).labelsHidden().tint(t.accent)
                            }.frame(minHeight: 52)
                        }
                    }

                    DmSectionHeader(title: "关于")
                    DmCardBox(padding: 0) {
                        VStack(spacing: 0) {
                            DmSettingRow(icon: "info.circle", title: "版本 v1.26.1208", showChevron: false, action: {})
                            divider
                            DmSettingRow(icon: "arrow.down.circle", title: "UC 网盘", action: {})
                            divider
                            DmSettingRow(icon: "arrow.down.circle", title: "夸克网盘", action: {})
                            divider
                            DmSettingRow(icon: "arrow.down.circle", title: "迅雷", action: {})
                            divider
                            DmSettingRow(icon: "questionmark.circle", title: "常见问题", action: {})
                            divider
                            DmSettingRow(icon: "doc.plaintext", title: "免责声明", action: {})
                        }
                    }

                    Text("迪联管家 iOS 移植版 · 功能对齐中")
                        .font(DmFont.micro()).foregroundColor(t.textTertiary)
                        .frame(maxWidth: .infinity).padding(.vertical, 20)
                }
                .padding(.horizontal, 16)
            }
            .background(t.bg)
            .navigationBarHidden(true)
            .navigationDestination(isPresented: $showCarKey) { DmCarKeyView(key: key) }
            .navigationDestination(isPresented: $showConnection) { DmConnectionView(mqtt: mqtt) }
            .navigationDestination(isPresented: $showLogs) { DmLogsView() }
        }
    }

    private var divider: some View { Divider().overlay(t.divider).padding(.leading, 36) }

    private var vehicleHeaderCard: some View {
        HStack(spacing: 12) {
            Image(systemName: "car.side.fill").font(.system(size: 22))
                .foregroundColor(t.textSecondary)
                .frame(width: 44, height: 44).background(t.surfaceSunken)
                .clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))
            VStack(alignment: .leading, spacing: 2) {
                Text("未添加车辆").font(DmFont.body(.bold)).foregroundColor(t.textPrimary)
                Text("添加车辆后开始控车").font(DmFont.micro()).foregroundColor(t.textTertiary)
            }
            Spacer()
            Text("切换车辆 ›").font(DmFont.caption()).foregroundColor(t.accentText)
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
        .frame(minHeight: 52)
    }
}

// MARK: - 运行日志
@MainActor
struct DmLogsView: View {
    @Environment(\.dm) private var t
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            DmTopBar(title: "运行日志", onBack: { dismiss() })
            ScrollView {
                Text("日志功能接入中：当前版本记录蓝牙采集事件与 MQTT 收发计数。")
                    .font(DmFont.caption()).foregroundColor(t.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
        }
        .background(t.bg).navigationBarHidden(true)
    }
}
