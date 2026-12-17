import SwiftUI

/// Shared presentation of the saved cloud session; reading it sends no network request.
@MainActor
final class DmCloudSessionModel: ObservableObject {
    @Published private(set) var summary: OfficialCloudSessionSummary?
    @Published private(set) var errorText = ""
    private let client = OfficialCloudAuthorizer(transport: OfficialURLSessionTransport(session: .shared))
    private var generation: UInt64 = 0

    var hasAuthorization: Bool { summary?.hasToken == true }
    var vehicleTitle: String? {
        guard let summary, summary.hasToken else { return nil }
        for value in [summary.alias, summary.model] where !value.isEmpty { return value }
        return summary.association == nil ? "云端车辆资料待补全" : "云端车辆 \(summary.maskedVIN)"
    }

    func reload() async {
        generation &+= 1
        let current = generation
        do {
            let value = try await client.storedSessionSummary()
            guard !Task.isCancelled, generation == current else { return }
            summary = value
            errorText = ""
        } catch {
            guard !Task.isCancelled, generation == current else { return }
            summary = nil
            errorText = "会话读取失败：\(OfficialCloudIssue.sanitized(error, stage: "summary").category)"
        }
    }
}

@MainActor
struct DmCloudSessionRefresh: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var model: DmCloudSessionModel
    var refreshID = ""
    @State private var revision: UInt64 = 0

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .officialCloudSessionDidChange)
                .receive(on: RunLoop.main)) { _ in revision &+= 1 }
            .task(id: "\(scenePhase == .active)-\(revision)-\(refreshID)") {
                guard scenePhase == .active else { return }
                await model.reload()
            }
    }
}

// MARK: - HUD（1:1 复刻 activity_hud.xml：黑底全屏，左侧车速+胎压，右侧导航/音乐/限速）
@MainActor
struct DmHudView: View {
    @Environment(\.dm) private var t
    @ObservedObject var mqtt: VehicleViewModel
    @ObservedObject var local: LocalVehicleModel
    @Environment(\.dismiss) private var dismiss

    private var snapshot: DmVehicleSnapshot {
        DmVehiclePresentation.resolve(mqtt: mqtt.state, mqttReceivedAt: mqtt.receivedAt,
                                      local: local.state, localReceivedAt: local.receivedAt).snapshot
    }
    private let hudText = Color(hex: 0xf2f5f7)
    private let hudAccent = Color(hex: 0x3fc3ff)
    private let hudGreen = Color(hex: 0x6fe39a)
    private let hudBg = Color(hex: 0x0a0c0e)

    var body: some View {
        ZStack {
            hudBg.ignoresSafeArea()
            HStack(spacing: 0) {
                // 左：车速 + 胎压
                VStack(spacing: 8) {
                    ZStack {
                        Circle().strokeBorder(hudAccent.opacity(0.25), lineWidth: 2)
                            .frame(width: 220, height: 220)
                        VStack(spacing: -8) {
                            Text(DmFormat.value(snapshot.speedKph, decimals: 0))
                                .font(.system(size: 68, weight: .bold)).foregroundColor(hudText)
                            Text("km/h").font(.system(size: 17)).foregroundColor(hudAccent)
                        }
                    }
                    .frame(maxHeight: .infinity)

                    // 四轮胎压
                    VStack(spacing: 6) {
                        HStack {
                            tyreHud("左前", snapshot.tyreLf); Spacer(); tyreHud("右前", snapshot.tyreRf)
                        }
                        HStack {
                            tyreHud("左后", snapshot.tyreLb); Spacer(); tyreHud("右后", snapshot.tyreRb)
                        }
                    }
                    .frame(width: 210)
                    .padding(.bottom, 20)
                }
                .frame(maxWidth: .infinity)

                // 右：导航区
                VStack(spacing: 0) {
                    Spacer()
                    Text("--")  // 音乐信息
                        .font(.system(size: 24)).foregroundColor(Color(hex: 0x55ff1d))
                        .frame(height: 60)
                    Spacer()
                    HStack(spacing: 12) {
                        VStack(spacing: 2) {
                            Text("--").font(.system(size: 25, weight: .bold)).foregroundColor(.black)
                                .frame(width: 55, height: 55)
                                .background(Circle().fill(Color(hex: 0xffffff)))
                            Text("限速").font(.system(size: 17)).foregroundColor(hudAccent)
                        }
                        VStack(spacing: 6) {
                            Text("--").font(.system(size: 20)).foregroundColor(hudText)
                            Text("导航未接入").font(.system(size: 14)).foregroundColor(hudAccent.opacity(0.8))
                        }.frame(maxWidth: .infinity)
                        VStack(spacing: 2) {
                            Text("--").font(.system(size: 18, weight: .bold)).foregroundColor(.black)
                                .frame(width: 55, height: 55)
                                .background(Circle().fill(Color(hex: 0xffd35c)))
                            Text("米").font(.system(size: 17)).foregroundColor(hudAccent)
                        }
                    }
                    .padding(.horizontal, 12)
                    Spacer()
                    HStack(spacing: 16) {
                        Label(DmFormat.value(snapshot.soc, unit: "%"), systemImage: "battery.100")
                            .foregroundColor(hudGreen)
                        Spacer()
                        Text(mqtt.status == .connected ? "MQTT" : (local.tcpConnected ? "TCP" : "--"))
                            .font(.system(size: 14)).foregroundColor(hudAccent)
                    }
                    .font(.system(size: 22))
                    .padding(.horizontal, 20).padding(.bottom, 20)
                }
                .frame(maxWidth: .infinity)
            }
            VStack {
                HStack {
                    Spacer()
                    Button("退出") { dismiss() }
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(hudText)
                        .padding(.horizontal, 14).frame(height: 36)
                        .background(Color.white.opacity(0.12))
                        .clipShape(Capsule())
                }
                Spacer()
            }.padding(16)
        }
        .navigationBarHidden(true)
        .statusBarHidden(true)
    }

    private func tyreHud(_ pos: String, _ v: Double?) -> some View {
        VStack(spacing: 0) {
            Text(DmFormat.tyre(v)).font(.system(size: 24)).foregroundColor(hudText)
            Text(pos).font(.system(size: 11)).foregroundColor(hudText.opacity(0.6))
        }
    }
}

// MARK: - 车辆管理
@MainActor
struct DmCarManageView: View {
    @Environment(\.dm) private var t
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var mqtt: VehicleViewModel
    @ObservedObject var key: VehicleKeyModel
    @StateObject private var cloud = DmCloudSessionModel()
    @State private var showCloudAuthorization = false
    @State private var showPairing = false

    var body: some View {
        VStack(spacing: 0) {
            DmTopBar(title: "车辆管理", onBack: { dismiss() })
            ScrollView {
                VStack(spacing: 10) {
                    if !cloud.errorText.isEmpty {
                        Text(cloud.errorText).font(DmFont.caption()).foregroundColor(t.warning)
                    }
                    if cloud.hasAuthorization, let summary = cloud.summary {
                        DmCardBox(padding: 14) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(cloud.vehicleTitle ?? "云端车辆")
                                    .font(DmFont.body(.bold)).foregroundColor(t.textPrimary)
                                vehicleDetail("官方云授权", "已保存")
                                vehicleDetail("车牌", summary.plate.isEmpty ? "未获取" : summary.plate)
                                vehicleDetail("VIN", summary.maskedVIN)
                                vehicleDetail("品牌", summary.vehicleBrand.isEmpty ? "未获取" : summary.vehicleBrand)
                                vehicleDetail("云车况", summary.canReadVehicleData ? "查询条件齐备" : "车辆参数待补全")
                                vehicleDetail("云远控", summary.canControl ? "控制条件齐备" : "控制参数待补全")
                                Button("管理云授权与钥匙") { showCloudAuthorization = true }
                                    .buttonStyle(DmSecondaryButtonStyle(height: 42))
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    if mqtt.pairing == nil && !cloud.hasAuthorization {
                        VStack(spacing: 12) {
                            Image(systemName: "car.side").font(.system(size: 40)).foregroundColor(t.textDisabled)
                            Text("尚未添加车辆").font(DmFont.body()).foregroundColor(t.textSecondary)
                            Text("通过官方 App 扫码授权，或导入车机配对二维码")
                                .font(DmFont.micro()).foregroundColor(t.textTertiary)
                        }.frame(maxWidth: .infinity).padding(.vertical, 60)
                    }
                    if let pairing = mqtt.pairing {
                        DmCardBox(padding: 14) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("已配对车机").font(DmFont.body(.bold)).foregroundColor(t.textPrimary)
                                Text("车辆 ID：\(pairing.vehicleId)")
                                    .font(DmFont.caption()).foregroundColor(t.textSecondary)
                                Text("Broker：\(pairing.displayAddress(pairing.phoneAddress))")
                                    .font(DmFont.caption()).foregroundColor(t.textSecondary)
                                vehicleDetail("连接状态", mqtt.status.text)
                                Button("连接已保存的车机") { mqtt.connectPairing() }
                                    .buttonStyle(DmSecondaryButtonStyle(height: 42))
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    Button(cloud.hasAuthorization ? "重新查看官方云授权" : "官方 App 扫码授权") {
                        showCloudAuthorization = true
                    }.buttonStyle(DmPrimaryButtonStyle(height: 48))
                    Button(mqtt.pairing == nil ? "扫码或导入车机配对" : "更换车机配对") {
                        showPairing = true
                    }.buttonStyle(DmSecondaryButtonStyle(height: 48))
                    Text("云端车辆与车机配对分别显示。请核对车辆身份后连接；此页不自动发送控车指令。")
                        .font(DmFont.micro()).foregroundColor(t.textTertiary)
                }.padding(16)
            }
        }
        .background(t.bg).navigationBarHidden(true)
        .modifier(DmCloudSessionRefresh(model: cloud, refreshID: "\(showCloudAuthorization)"))
        .navigationDestination(isPresented: $showCloudAuthorization) { DmCarKeyView(key: key) }
        .sheet(isPresented: $showPairing) { HeadUnitPairingView(model: mqtt) }
    }

    private func vehicleDetail(_ title: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(title).foregroundColor(t.textTertiary)
            Spacer()
            Text(value).foregroundColor(t.textSecondary).multilineTextAlignment(.trailing)
        }.font(DmFont.caption())
    }
}

// MARK: - 云端数据（CloudDataActivity）
@MainActor
struct DmCloudDataView: View {
    @Environment(\.dm) private var t
    @Environment(\.dismiss) private var dismiss
    @StateObject private var cloud = DmCloudSessionModel()
    private var summary: OfficialCloudSessionSummary? { cloud.summary }

    var body: some View {
        VStack(spacing: 0) {
            DmTopBar(title: "云端数据", onBack: { dismiss() })
            ScrollView {
                VStack(spacing: 10) {
                    Text("官方云会话与车况查询")
                        .font(DmFont.micro()).foregroundColor(t.textTertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    infoRow("授权状态", summary?.hasToken == true ? "本机已保存" : "未授权")
                    infoRow("云 Token", summary?.hasToken == true ? "已保存（隐藏）" : "无")
                    infoRow("控制密码", summary?.hasCloudPassword == true ? "已保存（隐藏）" : "无")
                    infoRow("车辆 VIN", summary?.maskedVIN ?? "--")
                    infoRow("车型", summary?.model.isEmpty == false ? (summary?.model ?? "--") : "--")
                    infoRow("车牌", summary?.plate.isEmpty == false ? (summary?.plate ?? "--") : "--")
                    infoRow("云车况", summary?.canReadVehicleData == true ? "查询条件齐备" : "待授权或补全参数")
                    infoRow("云远控", summary?.canControl == true ? "控制条件齐备" : "待授权或补全参数")
                    Text(cloud.errorText.isEmpty
                         ? (summary == nil ? "请在钥匙页完成官方云扫码授权。" : "仅显示本机保存状态；云端有效性以请求结果为准。")
                         : cloud.errorText)
                        .font(DmFont.micro()).foregroundColor(t.textTertiary)
                        .padding(.top, 8)
                }.padding(16)
            }
        }
        .background(t.bg).navigationBarHidden(true)
        .modifier(DmCloudSessionRefresh(model: cloud))
    }
    private func infoRow(_ k: String, _ v: String) -> some View {
        DmCardBox(padding: 0) {
            DmSettingRow(icon: "circle.fill", title: k, detail: v, showChevron: false)
        }
    }
}

// MARK: - 关于 / 帮助 / 免责
@MainActor
struct DmAboutView: View {
    @Environment(\.dm) private var t
    @Environment(\.dismiss) private var dismiss
    @State private var page: String?

    var body: some View {
        VStack(spacing: 0) {
            DmTopBar(title: "关于", onBack: { dismiss() })
            ScrollView {
                VStack(spacing: 12) {
                    DmCardBox(padding: 16) {
                        VStack(spacing: 8) {
                            Image(systemName: "car.side.fill").font(.system(size: 44)).foregroundColor(t.accent)
                            Text("迪联管家 iOS").font(DmFont.h3(.bold)).foregroundColor(t.textPrimary)
                            Text("版本 \(DmAppInfo.version)")
                                .font(DmFont.micro()).foregroundColor(t.textTertiary)
                        }.frame(maxWidth: .infinity)
                    }
                    DmCardBox(padding: 0) {
                        VStack(spacing: 0) {
                            DmSettingRow(icon: "questionmark.circle", title: "常见问题") { page = "常见问题" }
                            Divider().overlay(t.divider).padding(.leading, 36)
                            DmSettingRow(icon: "doc.plaintext", title: "免责声明") { page = "免责声明" }
                            Divider().overlay(t.divider).padding(.leading, 36)
                            DmSettingRow(icon: "doc.text", title: "开源许可") { page = "开源许可" }
                        }
                    }
                }.padding(16)
            }
        }
        .background(t.bg).navigationBarHidden(true)
        .navigationDestination(isPresented: Binding(
            get: { page != nil }, set: { if !$0 { page = nil } }
        )) {
            if let page {
                if page == "开源许可" { VehicleKeyNoticesView() }
                else {
                    DmTextPageView(title: page, body_: page == "常见问题"
                                   ? DmSupportText.help : DmSupportText.disclaimer)
                }
            }
        }
    }
}

// MARK: - 通用文本页
@MainActor
struct DmTextPageView: View {
    @Environment(\.dm) private var t
    @Environment(\.dismiss) private var dismiss
    let title: String
    let body_: String

    var body: some View {
        VStack(spacing: 0) {
            DmTopBar(title: title, onBack: { dismiss() })
            ScrollView {
                Text(body_)
                    .font(DmFont.caption()).foregroundColor(t.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }
        }
        .background(t.bg).navigationBarHidden(true)
    }
}
