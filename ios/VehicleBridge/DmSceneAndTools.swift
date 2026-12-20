import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

// MARK: - 通知转发应用（NoticeAppsActivity）
@MainActor
struct DmNoticeAppsView: View {
    @Environment(\.dm) private var t
    @Environment(\.dismiss) private var dismiss
    @StateObject private var settings = DmAndroidSettingsStore.shared
    @State private var search = ""
    private let appList: [String] = ["微信", "QQ", "支付宝", "短信"]

    var body: some View {
        VStack(spacing: 0) {
            DmTopBar(title: "转发应用", onBack: { dismiss() }) {
                Button("清空") { settings.notificationApps.removeAll() }
                    .font(.system(size: 13)).foregroundColor(t.accentText).padding(.horizontal, 10)
            }
            TextField("搜索应用名", text: $search)
                .font(DmFont.caption()).foregroundColor(t.textPrimary)
                .padding(.horizontal, 12).frame(height: 42)
                .background(t.surfaceSunken).clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))
                .padding(.horizontal, 16)
            HStack {
                Text("已选 \(settings.notificationApps.count) 个应用").font(.system(size: 12)).foregroundColor(t.textTertiary)
                Spacer()
                Button("开启系统通知") {
                    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
                }.font(.system(size: 12)).foregroundColor(t.accentText)
            }.padding(.horizontal, 16).padding(.top, 10)
            Text("这里仅保存应用选择偏好。本应用的通知权限只用于自身消息；当前版本没有跨应用通知读取或转发入口，键盘扩展也不具备此能力。")
                .font(DmFont.micro()).foregroundColor(t.textTertiary)
                .padding(.horizontal, 16).padding(.top, 8)
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(appList.filter { search.isEmpty || $0.localizedCaseInsensitiveContains(search) }, id: \.self) { name in
                        HStack {
                            Image(systemName: "app.fill").foregroundColor(t.textSecondary).frame(width: 24)
                            Text(name).font(DmFont.body()).foregroundColor(t.textPrimary)
                            Spacer()
                            Toggle("", isOn: binding(for: name)).labelsHidden().tint(t.accent)
                        }.padding(12).dmCard(padding: 0)
                    }
                }.padding(.horizontal, 16).padding(.top, 8)
            }
        }
        .background(t.bg).navigationBarHidden(true)
    }

    private func binding(for name: String) -> Binding<Bool> {
        Binding(get: { settings.notificationApps.contains(name) },
                set: { settings.setNotificationApp(name, enabled: $0) })
    }
}

// MARK: - 蓝牙参数（BleTuneActivity）
@MainActor
struct DmBleTuneView: View {
    @Environment(\.dm) private var t
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var key: VehicleKeyModel
    @State private var nearThreshold = -70.0
    @State private var farThreshold = -82.0
    @State private var smoothingAlpha = 0.2
    @State private var unsaved = false
    @State private var smoothingUnsaved = false
    @State private var result = ""
    @AppStorage("vehiclebridge.ble.feedbackSound") private var feedbackSound = true
    @AppStorage("vehiclebridge.ble.feedbackHaptic") private var feedbackHaptic = true

    var body: some View {
        VStack(spacing: 0) {
            DmTopBar(title: "蓝牙设置", titleFont: DmFont.h2(.bold), onBack: { dismiss() }) {
                if unsaved || smoothingUnsaved { Text("• 未保存").font(DmFont.micro()).foregroundColor(t.warning) }
            }
            ScrollView {
                VStack(spacing: 12) {
                    DmCardBox(padding: 14) {
                        VStack(alignment: .leading, spacing: 14) {
                            Text("RSSI 阈值 · 当前 \(key.nearRSSI) / \(key.farRSSI) dBm")
                                .font(DmFont.micro()).foregroundColor(t.textTertiary)
                            sliderRow("走近阈值（进入）", value: $nearThreshold, range: -110 ... -20)
                            sliderRow("离开阈值（退出）", value: $farThreshold, range: -110 ... -20)
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text("RSSI 指数平滑系数 α").font(DmFont.caption()).foregroundColor(t.textSecondary)
                                    Spacer()
                                    Text(String(format: "%.2f", smoothingAlpha)).font(DmFont.caption(.bold)).foregroundColor(t.textPrimary)
                                }
                                Slider(value: Binding(get: { smoothingAlpha }, set: { smoothingAlpha = $0; smoothingUnsaved = true }),
                                       in: 0.05 ... 1.0, step: 0.05).tint(t.accent)
                                Text("Android 默认 0.20。系数较小更平滑但响应更慢；保存后重新累计靠近/离开持续时间。")
                                    .font(DmFont.micro()).foregroundColor(t.textTertiary)
                                Button("保存平滑系数") {
                                    key.setRSSISmoothingAlpha(smoothingAlpha)
                                    smoothingUnsaved = !key.message.hasPrefix("RSSI 平滑系数已保存")
                                    result = key.message
                                }.buttonStyle(DmSecondaryButtonStyle(height: 40))
                            }
                            Text("走近与离开阈值至少相差 5 dB。自动执行还需蓝牙已认证、新鲜车辆状态帧和稳定前缀确认。")
                                .font(DmFont.micro()).foregroundColor(t.textTertiary)
                        }
                    }
                    if !key.message.isEmpty {
                        Text(key.message).font(DmFont.micro()).foregroundColor(t.warning)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if !key.automationStatus.isEmpty {
                        Text(key.automationStatus).font(DmFont.micro()).foregroundColor(t.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Button("保存参数") {
                        let near = Int(nearThreshold.rounded())
                        let far = Int(farThreshold.rounded())
                        key.setThresholds(near: near, far: far)
                        unsaved = false
                        result = key.message.isEmpty ? "已保存" : key.message
                    }
                    .buttonStyle(DmPrimaryButtonStyle(height: 48))
                    DmCardBox(padding: 14) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("自动动作").font(DmFont.body(.bold)).foregroundColor(t.textPrimary)
                            Toggle("走近自动解锁", isOn: Binding(get: { key.automaticUnlock }, set: { key.setAutomation(unlock: $0, lock: key.automaticLock) })).tint(t.accent)
                            Toggle("离开自动锁车", isOn: Binding(get: { key.automaticLock }, set: { key.setAutomation(unlock: key.automaticUnlock, lock: $0) })).tint(t.accent)
                            Text("自动发送状态：\(key.automationSendEnabled ? "已就绪" : "未就绪")").font(DmFont.micro()).foregroundColor(t.textTertiary)
                        }
                    }
                    DmCardBox(padding: 14) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("操作反馈").font(DmFont.body(.bold)).foregroundColor(t.textPrimary)
                            Toggle("提示音", isOn: $feedbackSound).tint(t.accent)
                            Toggle("震动", isOn: $feedbackHaptic).tint(t.accent)
                            Text("仅在应用前台收到协议回包时触发；提示音受硬件静音开关影响，不代表车辆已实际动作。")
                                .font(DmFont.micro()).foregroundColor(t.textTertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if !result.isEmpty { Text(result).font(DmFont.micro()).foregroundColor(t.textTertiary) }
                }.padding(16)
            }
        }
        .background(t.bg).navigationBarHidden(true)
        .onAppear {
            nearThreshold = Double(key.nearRSSI)
            farThreshold = Double(key.farRSSI)
            smoothingAlpha = key.rssiSmoothingAlpha
            smoothingUnsaved = false
        }
        .onChange(of: nearThreshold) { _ in unsaved = true }
        .onChange(of: farThreshold) { _ in unsaved = true }
    }

    private func sliderRow(_ title: String, value: Binding<Double>,
                           range: ClosedRange<Double>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(DmFont.caption()).foregroundColor(t.textSecondary)
                Spacer()
                Text("\(Int(value.wrappedValue)) dBm").font(DmFont.caption(.bold)).foregroundColor(t.textPrimary)
            }
            Slider(value: value, in: range, step: 1).tint(t.accent)
        }
    }
}

// MARK: - 数据备份（导出 / 导入）
@MainActor
struct DmBackupView: View {
    @Environment(\.dm) private var t
    @Environment(\.dismiss) private var dismiss
    @StateObject private var settings = DmAndroidSettingsStore.shared
    @State private var exportDocument = DmJSONDocument(text: "")
    @State private var showExporter = false
    @State private var showImporter = false
    @State private var status = ""

    var body: some View {
        VStack(spacing: 0) {
            DmTopBar(title: "数据备份", onBack: { dismiss() })
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("导出当前场景、自定义指令、蓝牙/卡片设置和云端车况缓存到 JSON 文件；导入时只接受本应用生成的备份格式。")
                        .font(DmFont.caption()).foregroundColor(t.textSecondary)
                    Button("导出数据") {
                        let data = DmBackupCodec.export(settings: settings)
                        exportDocument = DmJSONDocument(data: data)
                        showExporter = true
                    }.buttonStyle(DmPrimaryButtonStyle(height: 46))
                    Button("导入数据") { showImporter = true }
                        .buttonStyle(DmSecondaryButtonStyle(height: 46))
                    if !status.isEmpty { Text(status).font(DmFont.micro()).foregroundColor(t.textTertiary) }
                    Text("当前版本使用 JSON 备份；Android 的 ZIP 格式不做直接兼容。")
                        .font(DmFont.micro()).foregroundColor(t.textTertiary)
                }.padding(16)
            }
        }
        .background(t.bg).navigationBarHidden(true)
        .fileExporter(isPresented: $showExporter, document: exportDocument, contentType: .json,
                      defaultFilename: "vehiclebridge-backup") { result in
            Task { @MainActor in
                switch result {
                case .success: status = "已导出备份"
                case .failure(let error): status = "导出失败：\(error.localizedDescription)"
                }
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { result in
            Task { @MainActor in
                switch result {
                case .success(let url):
                    do {
                        let data = try Data(contentsOf: url)
                        status = DmBackupCodec.restore(data) ? "已导入备份" : "备份格式不兼容"
                    } catch { status = "读取失败：\(error.localizedDescription)" }
                case .failure(let error): status = "导入失败：\(error.localizedDescription)"
                }
            }
        }
    }
}

struct DmJSONDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var data: Data
    init(data: Data = Data()) { self.data = data }
    init(text: String) { self.data = Data(text.utf8) }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

// MARK: - 桌面卡片配置
@MainActor
struct DmWidgetConfigView: View {
    @Environment(\.dm) private var t
    @Environment(\.dismiss) private var dismiss
    @StateObject private var settings = DmAndroidSettingsStore.shared

    var body: some View {
        VStack(spacing: 0) {
            DmTopBar(title: "桌面卡片", onBack: { dismiss() })
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("以下为卡片配置偏好。当前工程尚未包含 WidgetKit 扩展，暂时没有可添加的主屏幕小组件。")
                        .font(DmFont.micro()).foregroundColor(t.textTertiary)
                    DmCardBox(padding: 14) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("卡片配色：跟随主题").font(DmFont.body()).foregroundColor(t.textPrimary)
                            HStack {
                                Text("卡片透明度").font(DmFont.caption()).foregroundColor(t.textSecondary)
                                Spacer()
                                Text("\(Int(settings.widgetConfig.opacity * 100))%").font(DmFont.caption(.bold)).foregroundColor(t.textPrimary)
                            }
                            Slider(value: Binding(get: { settings.widgetConfig.opacity }, set: { settings.widgetConfig.opacity = $0 }), in: 0.3...1.0, step: 0.05).tint(t.accent)
                            Text("四个按钮：\(settings.widgetConfig.buttons.joined(separator: " / "))")
                                .font(DmFont.caption()).foregroundColor(t.textSecondary)
                            Text("按钮列表当前仅保存配置，尚未连接桌面执行入口。车辆动作请在 App 内操作并查看回执。")
                                .font(DmFont.micro()).foregroundColor(t.textTertiary)
                        }
                    }
                    Button("恢复默认按钮") { settings.widgetConfig.buttons = ["解锁", "锁车", "关车窗", "开后备箱"] }
                        .buttonStyle(DmSecondaryButtonStyle(height: 42))
                }.padding(16)
            }
        }.background(t.bg).navigationBarHidden(true)
    }
}

// MARK: - 应用常驻配置
@MainActor
struct DmKeepAliveView: View {
    @Environment(\.dm) private var t
    @Environment(\.dismiss) private var dismiss
    @StateObject private var settings = DmAndroidSettingsStore.shared

    var body: some View {
        VStack(spacing: 0) {
            DmTopBar(title: "应用常驻", onBack: { dismiss() })
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    DmCardBox(padding: 14) {
                        HStack {
                            Text("保持后台蓝牙连接").font(DmFont.body()).foregroundColor(t.textPrimary)
                            Spacer()
                            Toggle("", isOn: $settings.keepAliveEnabled).labelsHidden().tint(t.accent)
                        }
                    }
                    Text("开启时 App 进入后台会尽量保留已认证、空闲的蓝牙通知连接；关闭时后台会主动断开。iOS 仍由系统管理生命周期；此设置不启用后台扫描、重新认证或自动控车，也不等同 Android 常驻服务。")
                        .font(DmFont.micro()).foregroundColor(t.textTertiary)
                }.padding(16)
            }
        }.background(t.bg).navigationBarHidden(true)
    }
}

// MARK: - 扫码（MqttQrScanActivity）
@MainActor
struct DmQrScanView: View {
    @Environment(\.dm) private var t
    @Environment(\.dismiss) private var dismiss
    @State private var payload = ""

    var body: some View {
        VStack(spacing: 0) {
            DmTopBar(title: "导入车机配对", onBack: { dismiss() })
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("车机端配对二维码包含 MQTT/局域网配置。iOS 当前支持粘贴二维码 JSON；扫描相机入口由系统相机识别后复制文本再粘贴。")
                        .font(DmFont.micro()).foregroundColor(t.textTertiary)
                    TextEditor(text: $payload)
                        .frame(minHeight: 160)
                        .font(.system(.caption, design: .monospaced))
                        .overlay(RoundedRectangle(cornerRadius: DmRadius.sm).strokeBorder(t.border))
                    Text("配置内容仅在本地解析，不会发送到任何第三方。")
                        .font(DmFont.micro()).foregroundColor(t.textTertiary)
                }.padding(16)
            }
        }.background(t.bg).navigationBarHidden(true)
    }
}
