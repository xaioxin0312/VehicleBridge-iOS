import SwiftUI

// MARK: - 智能场景列表（SceneListActivity）
@MainActor
struct DmSceneListView: View {
    @Environment(\.dm) private var t
    @Environment(\.dismiss) private var dismiss
    @State private var scenes: [DmScene] = []

    var body: some View {
        VStack(spacing: 0) {
            DmTopBar(title: "智能场景", onBack: { dismiss() }) {
                Button("新建") { scenes.append(DmScene(name: "新场景 \(scenes.count + 1)")) }
                    .font(.system(size: 13)).foregroundColor(t.accentText)
                    .padding(.horizontal, 8)
            }
            ScrollView {
                VStack(spacing: 10) {
                    Text("用来编辑车上智能场景，非本应用的自动化")
                        .font(DmFont.micro()).foregroundColor(t.textTertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if scenes.isEmpty {
                        Text("暂无场景")
                            .font(DmFont.caption()).foregroundColor(t.textTertiary)
                            .frame(maxWidth: .infinity).padding(.vertical, 60)
                    } else {
                        ForEach($scenes) { $scene in
                            NavigationLink { DmSceneEditView(scene: $scene) } label: {
                                HStack {
                                    Image(systemName: "sparkles").foregroundColor(t.accent)
                                        .frame(width: 24)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(scene.name).font(DmFont.body(.bold)).foregroundColor(t.textPrimary)
                                        Text(scene.enabled ? "已启用" : "已停用")
                                            .font(DmFont.micro()).foregroundColor(t.textTertiary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 13, weight: .semibold)).foregroundColor(t.textTertiary)
                                }
                                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                                .background(LinearGradient(colors: [t.cardTop, t.cardBottom], startPoint: .top, endPoint: .bottom))
                                .clipShape(RoundedRectangle(cornerRadius: DmRadius.lg))
                                .overlay(RoundedRectangle(cornerRadius: DmRadius.lg).strokeBorder(t.border, lineWidth: 0.75))
                            }.buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 24)
            }
        }
        .background(t.bg).navigationBarHidden(true)
    }
}

struct DmScene: Identifiable {
    let id = UUID()
    var name: String
    var enabled = true
    var condition = "车辆启动时"
    var action = "执行空调"
}

// MARK: - 场景编辑（SceneEditActivity）
@MainActor
struct DmSceneEditView: View {
    @Environment(\.dm) private var t
    @Environment(\.dismiss) private var dismiss
    @Binding var scene: DmScene

    var body: some View {
        VStack(spacing: 0) {
            DmTopBar(title: "编辑场景", onBack: { dismiss() }) {
                Button("保存") { dismiss() }
                    .font(.system(size: 13, weight: .bold)).foregroundColor(t.accentText)
                    .padding(.horizontal, 8)
            }
            ScrollView {
                VStack(spacing: 12) {
                    DmCardBox(padding: 14) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("场景名称").font(DmFont.micro()).foregroundColor(t.textTertiary)
                            TextField("", text: $scene.name)
                                .font(DmFont.body()).foregroundColor(t.textPrimary)
                                .padding(.horizontal, 12).frame(height: 44)
                                .background(t.surfaceSunken)
                                .clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    DmCardBox(padding: 0) {
                        VStack(spacing: 0) {
                            DmSettingRow(icon: "bolt", title: "触发条件", detail: scene.condition)
                            Divider().overlay(t.divider).padding(.leading, 36)
                            DmSettingRow(icon: "play.circle", title: "执行动作", detail: scene.action)
                            Divider().overlay(t.divider).padding(.leading, 36)
                            HStack(spacing: 12) {
                                Image(systemName: "power").font(.system(size: 16))
                                    .foregroundColor(t.textSecondary).frame(width: 24)
                                Text("启用").font(DmFont.body()).foregroundColor(t.textPrimary)
                                Spacer()
                                Toggle("", isOn: $scene.enabled).labelsHidden().tint(t.accent)
                            }.frame(minHeight: 52).padding(.horizontal, 14)
                        }
                    }
                }
                .padding(16)
            }
        }
        .background(t.bg).navigationBarHidden(true)
    }
}

// MARK: - 消息分类详情（MsgCategoryActivity）
@MainActor
struct DmMsgCategoryView: View {
    @Environment(\.dm) private var t
    @Environment(\.dismiss) private var dismiss
    let title: String
    var items: [String] = []

    var body: some View {
        VStack(spacing: 0) {
            DmTopBar(title: title, onBack: { dismiss() })
            ScrollView {
                VStack(spacing: 8) {
                    if items.isEmpty {
                        Text("暂无记录")
                            .font(DmFont.caption()).foregroundColor(t.textTertiary)
                            .frame(maxWidth: .infinity).padding(.vertical, 60)
                    } else {
                        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                            Text(item)
                                .font(DmFont.caption()).foregroundColor(t.textPrimary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12).dmCard(padding: 0)
                        }
                    }
                }.padding(.horizontal, 16).padding(.top, 8)
            }
        }
        .background(t.bg).navigationBarHidden(true)
    }
}

// MARK: - 转发应用（NoticeAppsActivity）
@MainActor
struct DmNoticeAppsView: View {
    @Environment(\.dm) private var t
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var selected: Set<String> = []

    private let appList: [String] = ["微信", "QQ", "支付宝", "短信"]

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            searchField
            summaryBar
            hintText
            appListScroll
                .disabled(true)
        }
        .background(t.bg).navigationBarHidden(true)
    }

    private var headerBar: some View {
        DmTopBar(title: "转发应用", onBack: { dismiss() }) {
            Button("清空") { selected.removeAll() }
                .font(.system(size: 13)).foregroundColor(t.accentText).padding(.horizontal, 10)
        }
    }

    private var searchField: some View {
        TextField("搜索应用名或包名", text: $search)
            .font(DmFont.caption()).foregroundColor(t.textPrimary)
            .padding(.horizontal, 12).frame(height: 42)
            .background(t.surfaceSunken)
            .clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))
            .padding(.horizontal, 16)
    }

    private var summaryBar: some View {
        HStack {
            Text("已选 \(selected.count) 个应用")
                .font(.system(size: 12)).foregroundColor(t.textTertiary)
            Spacer()
            Button("全选当前结果") { selected = Set(appList) }
                .disabled(true)
                .font(.system(size: 12)).foregroundColor(t.accentText)
        }.padding(.horizontal, 16).padding(.top, 10)
    }

    private var hintText: some View {
        Text("通知转发尚未接入。下方为安卓原版布局的示例应用列表，当前不读取其他应用通知，也不向车机转发。")
            .font(DmFont.micro()).foregroundColor(t.textTertiary)
            .padding(.horizontal, 16).padding(.top, 8)
    }

    private var appListScroll: some View {
        ScrollView {
            VStack(spacing: 8) {
                ForEach(appList, id: \.self) { name in
                    appRow(name)
                }
            }.padding(.horizontal, 16).padding(.top, 8)
        }
    }

    private func appRow(_ name: String) -> some View {
        HStack {
            Image(systemName: "app.fill").foregroundColor(t.textSecondary).frame(width: 24)
            Text(name).font(DmFont.body()).foregroundColor(t.textPrimary)
            Spacer()
            Toggle("", isOn: binding(for: name)).labelsHidden().tint(t.accent)
        }
        .padding(12).dmCard(padding: 0)
    }

    private func binding(for name: String) -> Binding<Bool> {
        Binding(
            get: { selected.contains(name) },
            set: { newValue in
                if newValue { selected.insert(name) } else { selected.remove(name) }
            }
        )
    }
}

// MARK: - 蓝牙调参（BleTuneActivity）
@MainActor
struct DmBleTuneView: View {
    @Environment(\.dm) private var t
    @Environment(\.dismiss) private var dismiss
    @State private var nearThreshold = -70.0
    @State private var farThreshold = -82.0
    @State private var stableSec = 1.0
    @State private var unsaved = false

    var body: some View {
        VStack(spacing: 0) {
            DmTopBar(title: "蓝牙设置", titleFont: DmFont.h2(.bold), onBack: { dismiss() }) {
                if unsaved {
                    Text("• 未保存").font(DmFont.micro()).foregroundColor(t.warning)
                }
            }
            ScrollView {
                VStack(spacing: 12) {
                    DmCardBox(padding: 14) {
                        VStack(alignment: .leading, spacing: 14) {
                            Text("波形调整 · 走近解锁 · 离开锁车 · 抑制")
                                .font(DmFont.micro()).foregroundColor(t.textTertiary)
                            sliderRow("走近阈值", value: $nearThreshold, range: -110 ... -20)
                            sliderRow("离开阈值", value: $farThreshold, range: -110 ... -20)
                            sliderRow("稳定时间", value: $stableSec, range: 0.5 ... 5, unit: " 秒", decimals: 1)
                        }
                    }
                    Button("保存参数") { unsaved = false }
                        .buttonStyle(DmPrimaryButtonStyle(height: 48))
                }.padding(16)
            }
        }
        .background(t.bg).navigationBarHidden(true)
        .onChange(of: nearThreshold) { _ in unsaved = true }
        .onChange(of: farThreshold) { _ in unsaved = true }
        .onChange(of: stableSec) { _ in unsaved = true }
    }

    private func sliderRow(_ title: String, value: Binding<Double>,
                           range: ClosedRange<Double>, unit: String = " dBm",
                           decimals: Int = 0) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(DmFont.caption()).foregroundColor(t.textSecondary)
                Spacer()
                Text(decimals == 0 ? "\(Int(value.wrappedValue))\(unit)"
                                   : String(format: "%.1f", value.wrappedValue) + unit)
                    .font(DmFont.caption(.bold)).foregroundColor(t.textPrimary)
            }
            Slider(value: value, in: range).tint(t.accent)
        }
    }
}

// MARK: - 扫码（MqttQrScanActivity）——用相册/相机扫码入口
@MainActor
struct DmQrScanView: View {
    @Environment(\.dm) private var t
    @Environment(\.dismiss) private var dismiss
    var onImport: (String) -> Void = { _ in }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack {
                VStack(spacing: 4) {
                    Text("扫描车机 MQTT 配置二维码")
                        .font(.system(size: 17, weight: .bold)).foregroundColor(.white)
                    Text("在车机的「插件扩展 › MQTT设置」点击「显示配置二维码」")
                        .font(.system(size: 12)).foregroundColor(Color(hex: 0xbbd3c9))
                }
                .frame(maxWidth: .infinity).padding(.top, 40)
                Spacer()
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color(hex: 0xbbd3c9), lineWidth: 2)
                    .frame(width: 240, height: 240)
                Spacer()
                VStack(spacing: 12) {
                    Text("扫「配置码」即完成导入；SSL 证书可再扫证书码或点「从相册选图」")
                        .font(.system(size: 13)).foregroundColor(.white)
                        .multilineTextAlignment(.center).frame(minHeight: 40)
                    Button("从相册选图识别") { dismiss() }
                        .font(.system(size: 15)).foregroundColor(Color(hex: 0xbbd3c9))
                        .frame(height: 44).padding(.horizontal, 28)
                        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Color(hex: 0xbbd3c9), lineWidth: 1))
                    Button("取消") { dismiss() }
                        .font(.system(size: 15)).foregroundColor(.white)
                        .frame(height: 44).padding(.horizontal, 28)
                        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(Color(hex: 0xbbd3c9), lineWidth: 1))
                }.padding(.bottom, 40)
            }
        }
        .navigationBarHidden(true)
    }
}
