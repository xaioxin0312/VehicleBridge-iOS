import CryptoKit
import SwiftUI

struct DmCloudReadOnlyCacheRecord: Codable {
    let authorizationID: UUID
    let association: OfficialCloudVehicleAssociation
    let model: String
    let alias: String
    let plate: String
    let energyType: String
    let vehicleBrand: String
    let telemetry: OfficialCloudTelemetry

    var summary: OfficialCloudSessionSummary {
        OfficialCloudSessionSummary(authorizationID: authorizationID, association: association,
            hasToken: false, hasCloudPassword: false, canReadVehicleData: false, canControl: false,
            maskedVIN: association.vin.count > 8 ? String(association.vin.prefix(3)) + "••••••••" + String(association.vin.suffix(4)) : association.vin,
            model: model, alias: alias, plate: plate, energyType: energyType, vehicleBrand: vehicleBrand)
    }
}

enum DmControlChannel: String, CaseIterable, Identifiable {
    case bluetooth = "蓝牙优先"
    case cloud = "仅云端"
    var id: String { rawValue }
}

// MARK: - 车辆页（1:1 复刻截图 1：品牌栏 + 空态添加车辆 + 能量 + 控制 + 局域网 + 远程空调 + 环境 + 胎压）
@MainActor
struct DmVehicleView: View {
    @Environment(\.dm) private var t
    @Environment(\.scenePhase) private var scenePhase
    var isSelected: Bool = true
    @ObservedObject var mqtt: VehicleViewModel
    @ObservedObject var local: LocalVehicleModel
    @ObservedObject var key: VehicleKeyModel

    @State private var showMoreControl = false
    @State private var showCarKey = false
    @State private var showLamps = false
    @State private var showDetail = false
    @State private var showReport = false
    @AppStorage("dm.confirmControl") private var confirmControl = false
    @State private var confirmCommand: VehicleKeyCommand?
    @State private var acTemp: Double = 24
    @State private var controlChannel: DmControlChannel = .bluetooth
    @State private var showTemporaryExit = false

    @State private var showHud = false
    @State private var cloudClient = OfficialCloudAuthorizer(transport: OfficialURLSessionTransport(session: .shared))
    @State private var cloudSummary: OfficialCloudSessionSummary?
    @State private var retainedCloudSummary: OfficialCloudSessionSummary?
    @State private var cloudSessionExpired = false
    @State private var cloudTelemetry: OfficialCloudTelemetry?
    @State private var reportOrigin = ""
    @State private var cloudDataStatus = ""
    @State private var cloudAction: OfficialCloudAction?
    @State private var cloudMenu: String?
    @State private var cloudBusy = false
    @State private var cloudTelemetryBusy = false
    @State private var cloudTelemetryRequestID: UUID?
    @State private var cloudStatus = ""
    private enum CloudTelemetryReadError: Error { case timedOut }
    @State private var lastCloudResult: OfficialCloudCommandResult?
    @State private var cloudTask: Task<Void, Never>?
    @State private var cloudGeneration: UInt64 = 0
    @State private var cloudSessionRevision: UInt64 = 0
    private var cloudSummaryRefreshID: String {
        "\(isSelected)-\(scenePhase == .active)-\(showCarKey)-\(cloudSessionRevision)"
    }
    private var presentation: DmVehiclePresentation {
        .resolve(mqtt: mqtt.state, mqttReceivedAt: mqtt.receivedAt,
                 local: local.state, localReceivedAt: local.receivedAt,
                 cloud: cloudState, cloudReceivedAt: cloudReceivedAt,
                 selectedVehicleID: (cloudSummary ?? retainedCloudSummary)?.association?.vin)
    }
    private var snapshot: DmVehicleSnapshot {
        presentation.snapshot
    }
    private var cloudState: VehicleState? {
        guard let cloudTelemetry, let vin = (cloudSummary ?? retainedCloudSummary)?.association?.vin else { return nil }
        var metrics: [String: JSONValue] = [:]
        if let value = cloudTelemetry.elecPercent { metrics["socPct"] = .number(value) }
        if let value = cloudTelemetry.evEnduranceKm { metrics["batteryRangeKm"] = .number(value) }
        if let value = cloudTelemetry.oilPercent { metrics["fuelPct"] = .number(value) }
        if let value = cloudTelemetry.totalMileageKm { metrics["totalMileageKm"] = .number(value) }
        if let value = cloudTelemetry.oilEnduranceKm { metrics["oilEnduranceKm"] = .number(value) }
        if let value = cloudTelemetry.hybridMileageKm { metrics["hybridMileageKm"] = .number(value) }
        if let value = cloudTelemetry.totalMileageKm { metrics["mileage"] = .number(value) }
        if let value = cloudTelemetry.hybridMileageKm { metrics["hevMileage"] = .number(value) }
        if let value = cloudTelemetry.elecPercent { metrics["battery"] = .number(value) }
        if let value = cloudTelemetry.evEnduranceKm { metrics["evRange"] = .number(value) }
        if let value = cloudTelemetry.oilPercent { metrics["fuel"] = .number(value) }
        if let value = cloudTelemetry.oilEnduranceKm { metrics["fuelRange"] = .number(value) }
        if let value = cloudTelemetry.engineOn { metrics["engineOn"] = .bool(value) }
        if let value = cloudTelemetry.locked { metrics["locked"] = .bool(value) }
        if let value = cloudTelemetry.windowsOpen { metrics["windowsOpen"] = .number(Double(value)) }
        if let value = cloudTelemetry.doorOpen { metrics["doorOpen"] = .number(Double(value)) }
        if let value = cloudTelemetry.charging { metrics["charging"] = .bool(value) }
        if let value = cloudTelemetry.consumption { metrics["consumption"] = .string(value) }
        if let value = cloudTelemetry.insideTempC { metrics["tempIn"] = .number(value); metrics["tempInC"] = .number(value) }
        if let value = cloudTelemetry.outsideTempC { metrics["tempOut"] = .number(value); metrics["tempOutC"] = .number(value) }
        if let value = cloudTelemetry.insideHumidity { metrics["inHumidity"] = .number(value); metrics["humidity"] = .number(value) }
        if let values = cloudTelemetry.warnings, !values.isEmpty { metrics["warnings"] = .array(values.map { .string($0) }) }
        if let value = cloudTelemetry.tyreLf { metrics["lfTyreP"] = .number(value); metrics["leftFrontTirepressure"] = .number(value) }
        if let value = cloudTelemetry.tyreRf { metrics["rfTyreP"] = .number(value); metrics["rightFrontTirepressure"] = .number(value) }
        if let value = cloudTelemetry.tyreLb { metrics["lbTyreP"] = .number(value); metrics["leftRearTirepressure"] = .number(value) }
        if let value = cloudTelemetry.tyreRb { metrics["rbTyreP"] = .number(value); metrics["rightRearTirepressure"] = .number(value) }
        if let value = cloudTelemetry.tyreLfT { metrics["lfTyreT"] = .number(value) }
        if let value = cloudTelemetry.tyreRfT { metrics["rfTyreT"] = .number(value) }
        if let value = cloudTelemetry.tyreLbT { metrics["lbTyreT"] = .number(value) }
        if let value = cloudTelemetry.tyreRbT { metrics["rbTyreT"] = .number(value) }
        if let value = cloudTelemetry.lampAbs { metrics["lampAbs"] = .number(Double(value)) }
        if let value = cloudTelemetry.lampEps { metrics["lampEps"] = .number(Double(value)) }
        if let value = cloudTelemetry.lampEsp { metrics["lampEsp"] = .number(Double(value)) }
        if let value = cloudTelemetry.lampSrs { metrics["lampSrs"] = .number(Double(value)) }
        if let value = cloudTelemetry.lampSvs { metrics["lampSvs"] = .number(Double(value)) }
        return VehicleState(schema: "cloud/1", vehicleId: vin,
            timestamp: Double(cloudTelemetry.snapshotTimeSeconds), sequence: nil, source: "official-cloud",
            metrics: metrics, raw: [:], diagnostics: [], legacy: false)
    }
    private var cloudReceivedAt: Date? {
        // snapshotTimeSeconds == 0 表示服务端未给时间戳；此时只用本机接收时间，不伪造上报时间。
        cloudTelemetry.map { telemetry in
            let received = Double(telemetry.receivedAtMilliseconds) / 1000
            let reported = Double(telemetry.snapshotTimeSeconds)
            return Date(timeIntervalSince1970: reported > 0 ? min(reported, received) : received)
        }
    }
    private var cloudReportTimeKnown: Bool { (cloudTelemetry?.snapshotTimeSeconds ?? 0) > 0 }
    private var receivedAt: Date? { presentation.receivedAt }
    private var hasData: Bool { snapshot.hasAny }
    private func isExpired(at now: Date) -> Bool {
        presentation.isExpired(at: now)
    }
    private var channels: [String] {
        var list: [String] = []
        if mqtt.status == .connected { list.append("MQTT") }
        if local.tcpConnected { list.append("TCP") }
        if local.running { list.append("局域网") }
        return list
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    vehicleIdentityCard
                    if !hasData {
                        if cloudConsoleExpired {
                            cloudExpiredCard
                        } else if cloudSummary?.hasToken == true {
                            cloudPendingCard
                        } else {
                            emptyCard
                        }
                    } else {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            if isExpired(at: context.date) { expiredBar }
                        }
                        if cloudConsoleExpired { cloudExpiredCard }
                        updateLine
                        energyCard
                        temporaryExitCard
                        controlCard
                        if local.running || local.tcpConnected || mqtt.pairing != nil { lanCard }
                        acCard
                        envCard
                        tyreCard
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 24)
            }
            .background(t.bg).navigationBarHidden(true)
            .navigationDestination(isPresented: $showMoreControl) { DmMoreControlView(mqtt: mqtt, local: local) }
            .navigationDestination(isPresented: $showReport) { DmReportView() }
            .navigationDestination(isPresented: $showCarKey) { DmCarKeyView(key: key) }
            .fullScreenCover(isPresented: $showHud) { DmHudView(mqtt: mqtt, local: local) }
            .onReceive(NotificationCenter.default.publisher(for: .officialCloudSessionDidChange)
                .receive(on: RunLoop.main)) { _ in
                cloudSessionRevision &+= 1
            }
            .task(id: cloudSummaryRefreshID) {
                guard isSelected, scenePhase == .active, !showCarKey else { return }
                await reloadCloudSummary()
            }
            // An issued control keeps its bounded receipt task across tab/scene changes.
            // Session replacement below cancels it; navigation never replays the POST.
            .confirmationDialog(cloudMenu == "车窗" ? "车窗" : "尾箱", isPresented: Binding(
                get: { cloudMenu != nil }, set: { if !$0 { cloudMenu = nil } }
            )) {
                if cloudMenu == "车窗" {
                    Button("关闭车窗 · 云端", role: .destructive) { sendCloud(.windows) }
                    Button("车窗通风 · 云端", role: .destructive) { sendCloud(.airVent) }
                } else {
                    Button("打开尾箱 · 云端", role: .destructive) { sendCloud(.trunkOpen) }
                    Button("关闭尾箱 · 云端", role: .destructive) { sendCloud(.trunkClose) }
                }
                Button("取消", role: .cancel) { cloudMenu = nil }
            } message: {
                Text("车辆 \(cloudSummary?.maskedVIN ?? "--")：选择后发送一次云端指令并查询回执，请现场核实执行结果。")
            }
            .confirmationDialog("确认云端指令", isPresented: Binding(
                get: { cloudAction != nil }, set: { if !$0 { cloudAction = nil } }
            ), presenting: cloudAction) { action in
                Button(cloudTitle(action), role: .destructive) { sendCloud(action) }
                Button("取消", role: .cancel) { cloudAction = nil }
            } message: { action in
                Text("车辆 \(cloudSummary?.maskedVIN ?? "--")：\(cloudTitle(action))。发送后将查询协议回执，请现场核实执行结果。")
            }
            .confirmationDialog("临时下车时长", isPresented: $showTemporaryExit) {
                ForEach([5, 10, 15, 20, 30, 60, 120], id: \.self) { minutes in
                    Button("\(minutes) 分钟") { key.pauseForTemporaryExit(durationMinutes: minutes) }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("临时下车期间暂停自动熄火与自动锁车，手动控制保持可用。")
            }
            .confirmationDialog("确认指令", isPresented: Binding(
                get: { confirmCommand != nil },
                set: { if !$0 { confirmCommand = nil } }
            ), presenting: confirmCommand) { cmd in
                Button(cmd.title, role: .destructive) { key.perform(cmd); confirmCommand = nil }
                Button("取消", role: .cancel) { confirmCommand = nil }
            } message: { cmd in
                Text("将向车辆发送一次「\(cmd.title)」。协议回包不等于物理执行，请现场核实。")
            }
        }
    }

    private var header: some View {
        HStack(spacing: 0) {
            Text("迪联管家").font(DmFont.h3(.bold)).foregroundColor(t.textPrimary).lineLimit(1)
            HStack(spacing: 5) {
                ForEach(["MQTT", "TCP", "局域网"], id: \.self) { name in
                    let on = channels.contains(name)
                    DmChip(text: name, fg: on ? t.accentText : t.textTertiary,
                           bg: on ? t.accentSoft : t.offlineSoft)
                }
            }.padding(.leading, 8)
            Spacer()
            Button { showHud = true } label: {
                Text("HUD").font(DmFont.micro(.bold)).foregroundColor(t.textPrimary)
                    .padding(.horizontal, 10).frame(height: 28)
                    .background(LinearGradient(colors: [t.btnTop, t.btnBottom], startPoint: .top, endPoint: .bottom))
                    .clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))
                    .overlay(RoundedRectangle(cornerRadius: DmRadius.sm).strokeBorder(t.border, lineWidth: 0.75))
            }.buttonStyle(.plain)
        }
        .frame(height: 56)
    }

    // 车辆身份卡：与 Android 迪联管家及《Android / iOS 车辆基本信息与云车况对照总结》保持显式展示。
    private var vehicleIdentityCard: some View {
        DmCardBox(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "car.side.fill").foregroundColor(t.textSecondary)
                        .frame(width: 28, height: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(cloudDisplayTitle).font(DmFont.h3(.bold)).foregroundColor(t.textPrimary)
                        Text(vehicleIdentitySubtitle).font(DmFont.micro()).foregroundColor(t.textTertiary)
                    }
                    Spacer()
                    DmChip(text: cloudSummary?.hasToken == true ? "云端已授权" : (retainedCloudSummary != nil ? "只读缓存" : "未授权"),
                           fg: cloudSummary?.hasToken == true ? t.success : t.textSecondary,
                           bg: cloudSummary?.hasToken == true ? t.successSoft : t.offlineSoft)
                }
                Divider().overlay(t.divider)
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 10) {
                    identityItem("车型", cloudDisplayTitle)
                    identityItem("车牌", vehicleIdentityPlate)
                    identityItem("VIN", vehicleIdentityVIN)
                    identityItem("关联身份", vehicleIdentityAssociation)
                    identityItem("能源类型", vehicleIdentityEnergy)
                    identityItem("品牌", vehicleIdentityBrand)
                }
                if cloudConsoleExpired {
                    Text("云端会话已失效：以上为最后一次保存的车辆资料，仅可查看，重新扫码后恢复实时车况。")
                        .font(DmFont.micro()).foregroundColor(t.warning)
                } else if cloudDataStatus.contains("车型/车牌") || cloudDataStatus.contains("资料") {
                    Text(cloudDataStatus).font(DmFont.micro()).foregroundColor(t.warning)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.bottom, 10)
    }

    private func identityItem(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(DmFont.micro()).foregroundColor(t.textTertiary)
            Text(value.isEmpty ? "--" : value).font(DmFont.caption(.bold)).foregroundColor(t.textPrimary)
                .lineLimit(1).truncationMode(.middle)
        }
    }

    private var vehicleIdentitySummary: OfficialCloudSessionSummary? {
        cloudSummary ?? retainedCloudSummary
    }
    private var vehicleIdentitySubtitle: String {
        guard let info = vehicleIdentitySummary else { return "尚未完成车辆关联" }
        return info.hasToken ? "车辆基本信息 · 云端已关联" : "车辆基本信息 · 只读缓存"
    }
    private var vehicleIdentityPlate: String { vehicleIdentitySummary?.plate ?? "" }
    private var vehicleIdentityVIN: String {
        guard let info = vehicleIdentitySummary, !info.maskedVIN.isEmpty else { return "" }
        return info.association?.vin ?? info.maskedVIN
    }
    private var vehicleIdentityAssociation: String {
        guard let info = vehicleIdentitySummary, let association = info.association else { return "" }
        return association.identifier.isEmpty ? association.vin : association.identifier
    }
    private var vehicleIdentityEnergy: String { vehicleIdentitySummary?.energyType ?? "" }
    private var vehicleIdentityBrand: String { vehicleIdentitySummary?.vehicleBrand ?? "" }

    // 空态卡（截图1：添加车辆后查看车辆状态 + 添加车辆按钮）
    private var cloudPendingCard: some View {
        DmCardBox(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "car.side.fill").foregroundColor(t.textSecondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(cloudDisplayTitle).font(DmFont.body(.bold)).foregroundColor(t.textPrimary)
                        Text(cloudDisplaySubtitle).font(DmFont.micro()).foregroundColor(t.textTertiary)
                    }
                    Spacer()
                }
                Text(cloudDataStatus.isEmpty ? "正在读取云端车况…" : cloudDataStatus)
                    .font(DmFont.caption()).foregroundColor(t.textSecondary)
                Text(cloudSummary?.association == nil
                    ? "云端授权已保存，但车辆资料尚未完成关联。"
                    : "云端授权已保存；当前还没有可展示的有效车况。")
                    .font(DmFont.micro()).foregroundColor(t.textTertiary)
                Button(cloudTelemetryBusy ? "读取中…" : "重新读取车况") { refresh() }
                    .buttonStyle(DmSecondaryButtonStyle(height: 42))
                    .disabled(cloudTelemetryBusy || cloudBusy)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.top, 10).padding(.bottom, 10)
    }

    private var emptyCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "car.side").font(.system(size: 40))
                .foregroundColor(t.textDisabled).padding(.top, 30)
            Text("添加车辆后查看车辆状态")
                .font(DmFont.body()).foregroundColor(t.textSecondary)
            Button("添加车辆") { showCarKey = true }
                .font(DmFont.body(.bold)).foregroundColor(t.textPrimary)
                .frame(width: 140, height: 44)
                .background(LinearGradient(colors: [t.btnTop, t.btnBottom], startPoint: .top, endPoint: .bottom))
                .clipShape(RoundedRectangle(cornerRadius: DmRadius.md))
                .overlay(RoundedRectangle(cornerRadius: DmRadius.md).strokeBorder(t.border, lineWidth: 0.75))
                .padding(.bottom, 30)
        }
        .frame(maxWidth: .infinity, minHeight: 220)
        .background(LinearGradient(colors: [t.cardTop, t.cardBottom], startPoint: .top, endPoint: .bottom))
        .clipShape(RoundedRectangle(cornerRadius: DmRadius.lg))
        .overlay(RoundedRectangle(cornerRadius: DmRadius.lg).strokeBorder(t.border, lineWidth: 0.75))
        .overlay(alignment: .topLeading) {
            Text("○ 添加车辆后开始控车")
                .font(DmFont.micro()).foregroundColor(t.textTertiary)
                .offset(x: 0, y: -18)
        }
        .padding(.top, 20)
    }

    private var cloudConsoleExpired: Bool {
        cloudSessionExpired || cloudDataStatus.contains("其他手表设备登录") || cloudStatus.contains("其他手表设备登录")
    }

    private var cloudExpiredCard: some View {
        DmCardBox(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Text("云端授权已失效").font(DmFont.body(.bold)).foregroundColor(t.warning)
                Text("云端已在其他手表设备登录，本机云会话已失效。最后一次车况快照仍保留为只读缓存，云端控制已暂停；重新扫码授权后可恢复实时读取。")
                    .font(DmFont.caption()).foregroundColor(t.textSecondary)
                Button("重新扫码授权") { showCarKey = true }
                    .buttonStyle(DmPrimaryButtonStyle(height: 42))
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.top, 10).padding(.bottom, 10)
    }

    private var expiredBar: some View {
        HStack {
            Text("⚠ 部分数据超过 2 分钟未接收更新").font(DmFont.caption()).foregroundColor(t.warning)
            Spacer()
            Button("去刷新") { refresh() }
                .font(DmFont.caption(.bold)).foregroundColor(t.textPrimary)
        }
        .padding(.horizontal, 14).frame(height: 44)
        .background(LinearGradient(colors: [t.cardTop, t.cardBottom], startPoint: .top, endPoint: .bottom))
        .clipShape(RoundedRectangle(cornerRadius: DmRadius.lg))
        .overlay(RoundedRectangle(cornerRadius: DmRadius.lg).strokeBorder(t.border, lineWidth: 0.75))
        .padding(.bottom, 8)
    }

    private var updateLine: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.clockwise").font(.system(size: 11))
                .foregroundColor(t.textTertiary)
            Text(reportOrigin.isEmpty || reportOrigin == "云端车况" ? DmFormat.time(receivedAt) : DmFormat.time(receivedAt) + " · " + reportOrigin)
                .font(DmFont.micro()).foregroundColor(t.textTertiary)
            Spacer()
        }.frame(height: 28)
    }

    private var energyCard: some View {
        DmCardBox(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Button { showDetail.toggle() } label: {
                            HStack(spacing: 5) {
                                Text(cloudDisplayTitle).font(DmFont.h3(.bold)).foregroundColor(t.textPrimary)
                                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(t.textSecondary)
                            }
                        }.buttonStyle(.plain)
                        Text(cloudDisplaySubtitle).font(DmFont.micro()).foregroundColor(t.textTertiary)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 8) {
                        Button { showReport = true } label: {
                            Text("报表 ›").font(DmFont.caption(.bold)).foregroundColor(t.accentText)
                        }.buttonStyle(.plain)
                        HStack(spacing: 6) {
                            Circle().fill(cloudDataReady ? t.success : t.textDisabled).frame(width: 6, height: 6)
                            Text(cloudDataReady ? "云端在线" : (cloudSessionExpired ? "仅可查看" : "云端未连接"))
                                .font(DmFont.micro()).foregroundColor(cloudDataReady ? t.success : t.textTertiary)
                            Circle().fill(key.authenticated ? t.success : t.textDisabled).frame(width: 6, height: 6)
                            Text(key.authenticated ? "蓝牙已连接" : "蓝牙未连接")
                                .font(DmFont.micro()).foregroundColor(t.textTertiary)
                        }
                    }
                }
                HStack(alignment: .top, spacing: 16) {
                    energyColumn("电量", value: DmFormat.value(snapshot.soc), unit: "%",
                                 range: DmFormat.value(snapshot.rangeKm, unit: " km"), percent: snapshot.soc, color: Color(hex: 0xff6a2a))
                    energyColumn("油量", value: DmFormat.value(snapshot.fuelPct), unit: "%",
                                 range: DmFormat.value(snapshot.fuelRangeKm, unit: " km"), percent: snapshot.fuelPct, color: Color(hex: 0xffb52e))
                }
                Divider().overlay(t.divider)
                HStack(alignment: .top, spacing: 12) {
                    smallMetric("总里程", DmFormat.value(snapshot.totalMileageKm, unit: " km"))
                    smallMetric("HEV 里程", DmFormat.value(snapshot.hybridMileageKm, unit: " km"))
                    smallMetric("总能耗", snapshottedConsumption ?? "--")
                }
                if snapshot.engineOn != nil || snapshot.locked != nil || snapshot.windowsOpen != nil
                    || snapshot.doorOpen != nil {
                    HStack(spacing: 6) {
                        statusCapsule(snapshot.engineOn == true ? "已启动" : "已熄火", on: snapshot.engineOn == false)
                        statusCapsule(snapshot.locked == false ? "未锁车" : "已锁车", on: snapshot.locked == true)
                        statusCapsule((snapshot.windowsOpen ?? 0) > 0 ? "车窗未关" : "车窗已关", on: snapshot.windowsOpen == 0)
                        statusCapsule((snapshot.doorOpen ?? 0) > 0 ? "车门未关" : "车门已关", on: snapshot.doorOpen == 0)
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.bottom, 10)
    }

    private func energyColumn(_ title: String, value: String, unit: String, range: String, percent: Double?, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(DmFont.micro()).foregroundColor(t.textTertiary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value).font(.system(size: 42, weight: .bold)).foregroundColor(t.textPrimary)
                Text(unit).font(DmFont.caption()).foregroundColor(t.textTertiary)
            }
            ProgressView(value: min(100, max(0, percent ?? 0)), total: 100).tint(color)
                .scaleEffect(x: 1, y: 1.5, anchor: .center)
            Text(range).font(DmFont.caption()).foregroundColor(t.textPrimary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func statusCapsule(_ title: String, on: Bool) -> some View {
        HStack(spacing: 4) {
            Circle().fill(on ? t.success : t.textTertiary).frame(width: 7, height: 7)
            Text(title).font(DmFont.micro()).foregroundColor(on ? t.success : t.textSecondary)
        }
        .padding(.horizontal, 8).frame(height: 30)
        .background(on ? t.successSoft : t.surfaceSunken)
        .clipShape(Capsule())
    }

    private var temporaryExitCard: some View {
        DmCardBox(padding: 14) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("临时下车").font(DmFont.body(.bold)).foregroundColor(t.textPrimary)
                    Text(key.temporaryDepartureSuppressed ? key.temporaryExitStatus : "车内有人时打开：暂停自动熄火与自动锁车")
                        .font(DmFont.micro()).foregroundColor(key.temporaryDepartureSuppressed ? t.warning : t.textTertiary)
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { key.temporaryDepartureSuppressed },
                    set: { value in
                        if value { showTemporaryExit = true }
                        else { key.resumeAfterTemporaryExit() }
                    }
                )).labelsHidden().tint(t.accent)
            }
        }.padding(.bottom, 10)
    }
    private var snapshottedConsumption: String? {
        guard let value = snapshot.consumption?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty, value != "--" else { return nil }
        return value
    }
    private var cloudDisplayTitle: String {
        guard let info = cloudSummary ?? retainedCloudSummary else { return "云端车辆" }
        return cloudDisplayTitle(for: info)
    }

    private var cloudDisplaySubtitle: String {
        guard let info = cloudSummary ?? retainedCloudSummary else { return "" }
        return cloudDisplaySubtitle(for: info)
    }

    private func cloudDisplayTitle(for info: OfficialCloudSessionSummary) -> String {
        let value = [info.alias, info.model, info.vehicleBrand].first {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return value ?? "云端车辆"
    }

    private func cloudDisplaySubtitle(for info: OfficialCloudSessionSummary) -> String {
        if !info.plate.isEmpty { return info.plate }
        if !info.maskedVIN.isEmpty { return "VIN \(info.maskedVIN)" }
        return info.hasToken ? "云端已授权" : "未授权"
    }

    private func smallMetric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(DmFont.micro()).foregroundColor(t.textTertiary)
            Text(value).font(DmFont.caption(.bold)).foregroundColor(t.textPrimary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var controlCard: some View {
        DmCardBox(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("车辆控制").font(DmFont.h3(.bold)).foregroundColor(t.textPrimary)
                    Spacer()
                    Picker("控制通道", selection: $controlChannel) {
                        ForEach(DmControlChannel.allCases) { channel in
                            Text(channel.rawValue).tag(channel)
                        }
                    }.pickerStyle(.menu).tint(t.accent)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), spacing: 10) {
                    controlTile("解锁", icon: "lock.open", command: .unlock, cloudAction: .unlock)
                    controlTile("锁车", icon: "lock", command: .lock, cloudAction: .lock)
                    controlTile("关车窗", icon: "rectangle.portrait.and.arrow.right", command: .windowsClose, cloudAction: .windows)
                    controlTile("车窗透气", icon: "rectangle.on.rectangle.angled", command: .windowsClose, cloudAction: .airVent)
                    controlTile("开后备箱", icon: "car.side", command: .trunkOpen, cloudAction: .trunkOpen, danger: true)
                    controlTile("关后备箱", icon: "car.side", cloudAction: .trunkClose)
                    controlTile("闪灯", icon: "light.max", cloudAction: .flash)
                    controlTile("寻车", icon: "car.side.front", cloudAction: .find)
                    controlTile("熄火锁车", icon: "lock.rectangle", command: .engineStop, cloudAction: .off, danger: true)
                    controlTile("熄火", icon: "minus.circle", command: .engineStop, cloudAction: .off, danger: true)
                }
                if controlChannel == .bluetooth && !key.canControl {
                    Text("蓝牙通道：请先在「蓝牙」页启动采集、绑定钥匙并认证")
                        .font(DmFont.micro()).foregroundColor(t.textTertiary)
                }
                if controlChannel == .cloud && !cloudReady {
                    Text("云端通道：请先完成扫码授权并确保车辆关联、T-box 和控制密码已就绪")
                        .font(DmFont.micro()).foregroundColor(t.textTertiary)
                }
                Button { showMoreControl = true } label: {
                    Text("更多控制 ›").font(DmFont.caption()).foregroundColor(t.textPrimary)
                        .frame(maxWidth: .infinity).frame(height: 40)
                        .background(LinearGradient(colors: [t.btnTop, t.btnBottom], startPoint: .top, endPoint: .bottom))
                        .clipShape(RoundedRectangle(cornerRadius: DmRadius.md))
                        .overlay(RoundedRectangle(cornerRadius: DmRadius.md).strokeBorder(t.border, lineWidth: 0.75))
                }.buttonStyle(.plain)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.bottom, 10)
    }
    private func controlTile(_ title: String, icon: String, command: VehicleKeyCommand? = nil,
                             cloudAction: OfficialCloudAction? = nil, danger: Bool = false) -> some View {
        Button {
            if let command {
                if title == "车窗透气" {
                    if controlChannel == .cloud, let cloudAction { requestCloud(cloudAction) }
                    else { key.perform(command) }
                } else if controlChannel == .cloud, let cloudAction {
                    requestCloud(cloudAction)
                } else if controlChannel == .bluetooth && !key.canControl, let cloudAction, cloudReady {
                    requestCloud(cloudAction)
                } else if confirmControl || command.requiresConfirmation {
                    confirmCommand = command
                } else {
                    key.perform(command)
                }
            } else if let cloudAction {
                requestCloud(cloudAction)
            }
        } label: {
            VStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 22, weight: .medium))
                    .foregroundColor(danger ? (key.canControl || cloudReady ? t.danger : t.textDisabled) : (controlReady ? t.textPrimary : t.textDisabled))
                Text(title).font(DmFont.micro()).foregroundColor(danger ? t.danger : t.textSecondary).lineLimit(1)
            }.frame(maxWidth: .infinity).frame(height: 76)
            .background(t.keyBg)
            .clipShape(RoundedRectangle(cornerRadius: DmRadius.lg))
            .overlay(RoundedRectangle(cornerRadius: DmRadius.lg).strokeBorder(t.border, lineWidth: 0.75))
        }.buttonStyle(.plain).disabled(!controlReady)
    }
    private var controlReady: Bool {
        if controlChannel == .cloud { return cloudReady && !cloudBusy && !cloudTelemetryBusy }
        return key.canControl || (cloudReady && !cloudBusy && !cloudTelemetryBusy)
    }

    private var lanCard: some View {
        NavigationLink { LocalVehicleView(model: local, pairing: mqtt.pairing) } label: {
            HStack(spacing: 12) {
                Text("控").font(DmFont.caption(.bold)).foregroundColor(t.accentText)
                    .frame(width: 36, height: 36).background(t.accentSoft).clipShape(Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text("车辆控制").font(DmFont.body(.bold)).foregroundColor(t.textPrimary)
                    Text(local.running ? "局域网已启动" : "局域网 / MQTT 控车入口")
                        .font(DmFont.micro()).foregroundColor(t.textTertiary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold))
                    .foregroundColor(t.textTertiary)
            }
            .frame(height: 56).padding(.horizontal, 14)
            .background(LinearGradient(colors: [t.cardTop, t.cardBottom], startPoint: .top, endPoint: .bottom))
            .clipShape(RoundedRectangle(cornerRadius: DmRadius.lg))
            .overlay(RoundedRectangle(cornerRadius: DmRadius.lg).strokeBorder(t.border, lineWidth: 0.75))
        }.buttonStyle(.plain).padding(.bottom, 10)
    }

    // 远程空调（对齐安卓实机：温度/风量/时长/模式/循环）
    private var acCard: some View {
        DmCardBox(padding: 16) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("远程空调").font(DmFont.h3(.bold)).foregroundColor(t.textPrimary)
                    Spacer()
                    Text(acStateText).font(DmFont.micro()).foregroundColor(t.textSecondary)
                }
                Text("点开启立即运行 20 分钟").font(DmFont.micro()).foregroundColor(t.textTertiary)
                HStack(spacing: 8) {
                    Image(systemName: "snowflake").foregroundColor(t.accent)
                    Text(displayTemp).font(.system(size: 26, weight: .bold)).foregroundColor(t.textPrimary)
                }
                Slider(value: $acTemp, in: 16...30, step: 1).tint(t.accent)
                HStack(spacing: 8) {
                    Image(systemName: "fan").foregroundColor(t.accent)
                    Text(displayWind).font(.system(size: 22, weight: .bold)).foregroundColor(t.textPrimary)
                }
                HStack(spacing: 6) {
                    ForEach(0..<7, id: \.self) { i in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Double(i) < (snapshot.acWindLevel ?? 0) ? t.accent : t.surfaceSunken)
                            .frame(height: 4)
                    }
                }
                HStack(spacing: 8) {
                    durationChip("10分"); durationChip("15分"); durationChip("20分"); durationChip("25分")
                }
                HStack(spacing: 8) {
                    cycleChip("内循环", active: snapshot.acCycleMode == 1)
                    cycleChip("前除霜", active: snapshot.acFrontDefrost == 1)
                    cycleChip("后除霜", active: snapshot.acRearDefrost == 1)
                }
                HStack(spacing: 10) {
                    Button { requestCloud(.acOff) } label: {
                        Text("关闭空调").font(DmFont.body()).foregroundColor(t.textSecondary)
                            .frame(maxWidth: .infinity).frame(height: 44)
                            .background(LinearGradient(colors: [t.btnTop, t.btnBottom], startPoint: .top, endPoint: .bottom))
                            .clipShape(RoundedRectangle(cornerRadius: DmRadius.md))
                            .overlay(RoundedRectangle(cornerRadius: DmRadius.md).strokeBorder(t.border, lineWidth: 0.75))
                    }.buttonStyle(.plain).disabled(!cloudReady || cloudBusy || cloudTelemetryBusy)
                    Button { requestCloud(.acOn) } label: {
                        Text(cloudTelemetryBusy ? "读取车辆数据中…" : (cloudBusy ? "查询回执中…" : "立即开启 · 20分")).font(DmFont.body(.bold)).foregroundColor(.white)
                            .frame(maxWidth: .infinity).frame(height: 44)
                            .background(LinearGradient(colors: [t.accentTop, t.accentBottom], startPoint: .top, endPoint: .bottom))
                            .clipShape(RoundedRectangle(cornerRadius: DmRadius.md))
                    }.buttonStyle(.plain).disabled(!cloudReady || cloudBusy || cloudTelemetryBusy)
                }
                if let result = lastCloudResult,
                   [.pollingExhausted, .acceptedWithoutReceipt, .pollingInterrupted, .cancelled].contains(result.protocolState),
                   result.receiptUUID != nil {
                    Button("继续查询上次回执") { resumeCloudReceipt(result) }
                        .font(DmFont.caption()).disabled(cloudBusy || cloudTelemetryBusy)
                }
                Text(cloudStatus.isEmpty
                    ? cloudAvailabilityText
                    : cloudStatus)
                    .font(DmFont.micro()).foregroundColor(t.textTertiary)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.bottom, 10)
    }
    private func durationChip(_ title: String) -> some View {
        Text(title).font(DmFont.caption())
            .foregroundColor(t.textSecondary)
            .frame(maxWidth: .infinity).frame(height: 26)
            .background(t.surfaceSunken)
            .clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))
    }
    private var displayTemp: String {
        return "\(Int(acTemp)) °C"
    }
    private var displayWind: String {
        if let w = snapshot.acWindLevel, w >= 0 { return DmFormat.value(w, unit: "档") }
        return "--档"
    }
    private var acStateText: String {
        switch snapshot.acPowerState {
        case 1: return "运行中"
        case 0: return "已关闭"
        default: return "未上报"
        }
    }
    private func cycleChip(_ title: String, active: Bool) -> some View {
        Text(title).font(DmFont.caption())
            .foregroundColor(active ? t.accentText : t.textSecondary)
            .frame(maxWidth: .infinity).frame(height: 28)
            .background(active ? t.accentSoft : t.surfaceSunken)
            .clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))
    }

    private var envCard: some View {
        DmCardBox(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("环境与健康").font(DmFont.h3(.bold)).foregroundColor(t.textPrimary)
                    Spacer()
                    Text("数据 \(receivedAt?.formatted(date: .omitted, time: .standard) ?? "--")")
                        .font(DmFont.micro()).foregroundColor(t.textTertiary)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 12) {
                    envItem("车外温", DmFormat.value(snapshot.outsideTempC, unit: "℃"))
                    envItem("车内温", DmFormat.value(snapshot.insideTempC, unit: "℃"))
                    envItem("车内湿度", DmFormat.value(snapshot.insideHumidity, unit: "%"))
                    envItem("坡度", "--")
                }
                Text("电池健康 \(DmFormat.value(nil, unit: "%")) · 近 50 km \(DmFormat.value(nil, unit: " kWh"))")
                    .font(DmFont.micro()).foregroundColor(t.textTertiary)
                Text(snapshot.lampsAllNormal ? "✓ 车况自检通过 · 无告警"
                     : (snapshot.lampsWarningCount > 0 ? "⚠ 车况自检发现告警"
                        : (snapshot.lampsReportedCount > 0 ? "告警灯部分已上报" : "-- 告警灯状态未上报")))
                    .font(DmFont.caption())
                    .foregroundColor(snapshot.lampsWarningCount > 0 ? t.warning : (snapshot.lampsAllNormal ? t.success : t.textTertiary))
                if let warnings = snapshot.warnings, !warnings.isEmpty {
                    Text("告警：" + warnings.joined(separator: "、"))
                        .font(DmFont.caption()).foregroundColor(t.warning)
                }
                Button { showLamps.toggle() } label: {
                    HStack {
                        Text(snapshot.lampsAllNormal ? "5 灯正常 · \(showLamps ? "收起" : "展开")"
                             : "告警灯 \(snapshot.lampsReportedCount)/5 · \(showLamps ? "收起" : "展开")")
                            .font(DmFont.caption()).foregroundColor(t.textSecondary)
                        Spacer()
                        Text("自检 \(receivedAt?.formatted(date: .omitted, time: .standard) ?? "--")")
                            .font(DmFont.micro()).foregroundColor(t.textTertiary)
                    }.frame(height: 40)
                }.buttonStyle(.plain)
                if showLamps {
                    HStack(spacing: 12) {
                        lampItem("ABS", snapshot.lampAbs); lampItem("EPS", snapshot.lampEps)
                        lampItem("ESP", snapshot.lampEsp); lampItem("SRS", snapshot.lampSrs)
                        lampItem("SVS", snapshot.lampSvs)
                    }
                }
                Button { showDetail.toggle() } label: {
                    Text("车况详情 ›").font(DmFont.caption()).foregroundColor(t.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading).frame(height: 40)
                }.buttonStyle(.plain)
                if showDetail {
                    VStack(alignment: .leading, spacing: 6) {
                        detailRow("门锁", snapshot.lockSummary)
                        detailRow("车窗", snapshot.windowsOpen.map { $0 == 0 ? "已关" : "开 \($0) 扇" } ?? snapshot.windowsSummary)
                        detailRow("车门", snapshot.doorOpen.map { $0 == 0 ? "已关" : "开 \($0) 扇" } ?? "--")
                        detailRow("天窗", snapshot.moonroofSummary)
                        if let engineOn = snapshot.engineOn {
                            detailRow("发动机", engineOn ? "已启动" : "已熄火")
                        }
                        if let charging = snapshot.charging {
                            detailRow("充电", charging ? "充电中" : "未充电")
                        }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.bottom, 10)
    }
    private func envItem(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(DmFont.micro()).foregroundColor(t.textTertiary)
            Text(value).font(DmFont.body(.bold)).foregroundColor(t.textPrimary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func lampItem(_ name: String, _ value: Int?) -> some View {
        let normal = value == 0
        let warning = value.map { $0 != 0 } ?? false
        let color = warning ? t.warning : (normal ? t.success : t.textTertiary)
        return VStack(spacing: 4) {
            ZStack {
                Circle().fill(warning ? t.warningSoft : (normal ? t.successSoft : t.surfaceSunken))
                    .frame(width: 40, height: 40)
                Image(systemName: value == nil ? "questionmark" : (normal ? "checkmark" : "exclamationmark"))
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(color)
            }
            Text(name).font(DmFont.micro())
                .foregroundColor(color)
        }.frame(maxWidth: .infinity)
    }
    private func detailRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).font(DmFont.caption()).foregroundColor(t.textTertiary)
            Spacer()
            Text(value).font(DmFont.caption()).foregroundColor(t.textPrimary)
        }
    }

    private var tyreCard: some View {
        DmCardBox(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("四轮胎压").font(DmFont.h3(.bold)).foregroundColor(t.textPrimary)
                    Spacer()
                    Text("单位 kPa").font(DmFont.micro()).foregroundColor(t.textTertiary)
                }
                HStack(spacing: 8) {
                    VStack(spacing: 24) {
                        largeTyre("左前", snapshot.tyreLf, temperature: snapshot.tyreLfT)
                        largeTyre("左后", snapshot.tyreLb, temperature: snapshot.tyreLbT)
                    }.frame(maxWidth: .infinity)
                    ZStack {
                        RoundedRectangle(cornerRadius: 28)
                            .fill(LinearGradient(colors: [Color(hex: 0x5ec8ff).opacity(0.28), Color(hex: 0x8c6dff).opacity(0.22)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 96, height: 210)
                        Image(systemName: "car.top.door.front.left.and.front.right.and.rear.left.and.rear.right.closed")
                            .resizable().scaledToFit().frame(width: 72, height: 180)
                            .foregroundColor(Color(hex: 0x9bc4ff))
                    }
                    .accessibilityLabel("车辆，四周为对应轮胎的胎压与温度")
                    VStack(spacing: 24) {
                        largeTyre("右前", snapshot.tyreRf, temperature: snapshot.tyreRfT)
                        largeTyre("右后", snapshot.tyreRb, temperature: snapshot.tyreRbT)
                    }.frame(maxWidth: .infinity)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    private func largeTyre(_ title: String, _ value: Double?, temperature: Double?) -> some View {
        VStack(spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(DmFormat.tyre(value)).font(.system(size: 28, weight: .bold)).foregroundColor(t.textPrimary)
                Text("kPa").font(DmFont.micro()).foregroundColor(t.textTertiary)
            }
            Text(temperature.map { String(format: "%.0f °C", $0) } ?? "--").font(DmFont.caption()).foregroundColor(t.textSecondary)
            Text(title).font(DmFont.micro()).foregroundColor(t.textTertiary)
        }
        .frame(maxWidth: .infinity)
    }

    private var cloudDataReady: Bool {
        cloudSessionExpired == false && cloudSummary?.hasToken == true && cloudSummary?.association != nil
    }

    private var cloudReady: Bool {
        cloudSessionExpired == false && cloudSummary?.canControl == true
    }

    private var cloudAvailabilityText: String {
        if cloudDataReady {
            return "云端车辆 \(cloudSummary?.maskedVIN ?? "--") · 数据已关联，控车条件单独校验"
        }
        if let cloudSummary, cloudSummary.hasToken {
            return "云会话已保存 · 车辆 VIN/T-box 信息未齐，请在钥匙页静默刷新"
        }
        return "请先在钥匙页完成官方云授权"
    }

    private func reloadCloudSummary() async {
        let generation = cloudGeneration
        do {
            var refreshed = try await cloudClient.storedSessionSummary()
            guard !Task.isCancelled, generation == cloudGeneration else { return }
            if let current = refreshed, current.hasToken,
               current.model.isEmpty || current.plate.isEmpty || current.association == nil {
                do {
                    refreshed = try await cloudClient.refreshVehicleIdentity(authorizationID: current.authorizationID)
                } catch {
                    guard !Task.isCancelled, generation == cloudGeneration else { return }
                    cloudDataStatus = "车型/车牌资料暂未补齐：\((error as? OfficialCloudIssue)?.category ?? "vehicleInfo")"
                }
            }
            guard !Task.isCancelled, generation == cloudGeneration else { return }
            if refreshed == nil {
                restoreReadOnlyCloudCache()
                return
            }
            if let refreshed, refreshed.hasToken { retainedCloudSummary = refreshed; cloudSessionExpired = false }
            let identityChanged = cloudSummary?.authorizationID != refreshed?.authorizationID
                || cloudSummary?.association != refreshed?.association
                || cloudSummary?.canReadVehicleData != refreshed?.canReadVehicleData
            if identityChanged && refreshed != nil {
                interruptCloudTask()
                lastCloudResult = nil
                cloudTelemetry = nil
                cloudAction = nil
                cloudMenu = nil
                cloudStatus = ""
            }
            cloudSummary = refreshed
            guard let refreshed, refreshed.hasToken, let association = refreshed.association else {
                if retainedCloudSummary != nil, cloudTelemetry != nil {
                    cloudSessionExpired = true
                    reportOrigin = reportOrigin.isEmpty ? "本机缓存" : reportOrigin
                    cloudDataStatus = "云会话已失效，当前显示最后一次车况缓存；重新扫码后恢复实时读取"
                } else {
                    cloudTelemetry = nil
                    cloudDataStatus = refreshed?.hasToken == true && refreshed?.association != nil
                        ? "车辆已关联，VIN/T-box 数据参数未齐；请在钥匙页静默刷新车辆信息"
                        : ""
                }
                return
            }
            let requestID = UUID()
            cloudTelemetryRequestID = requestID
            cloudTelemetryBusy = true
            defer {
                if cloudTelemetryRequestID == requestID { cloudTelemetryBusy = false }
            }
            let cacheKey = "vehicle.lastReport.v1"
            let identity = [refreshed.authorizationID.uuidString, association.vin, association.identifier, association.vehicleBrand]
            let digest = Data(SHA256.hash(data: try JSONEncoder().encode(identity)))
            if cloudTelemetry == nil, let data = UserDefaults.standard.data(forKey: cacheKey),
               data.starts(with: digest),
               let cached = try? JSONDecoder().decode(OfficialCloudTelemetry.self, from: Data(data.dropFirst(digest.count))),
               cached.hasMeasurements {
                cloudTelemetry = cached
                reportOrigin = "本机缓存"
            }
            func display(_ value: OfficialCloudTelemetry, origin: String) {
                // 时间为 0 表示服务端未给时间戳：仍展示，但不与已知更晚的数据比较先后。
                if value.snapshotTimeSeconds > 0,
                   let current = cloudTelemetry?.snapshotTimeSeconds, current > 0,
                   value.snapshotTimeSeconds < current {
                    cloudDataStatus = "云端返回了更早的记录，保留已有读数"
                    return
                }
                cloudTelemetry = value
                reportOrigin = origin
                if let bytes = try? JSONEncoder().encode(value) {
                    UserDefaults.standard.set(digest + bytes, forKey: cacheKey)
                }
                                 let readOnlyRecord = DmCloudReadOnlyCacheRecord(
                     authorizationID: refreshed.authorizationID, association: association,
                     model: refreshed.model, alias: refreshed.alias, plate: refreshed.plate,
                     energyType: refreshed.energyType, vehicleBrand: refreshed.vehicleBrand, telemetry: value)
                 if let recordData = try? JSONEncoder().encode(readOnlyRecord) {
                     UserDefaults.standard.set(recordData, forKey: "vehicle.lastReport.readOnly.\(association.vin)")
                     UserDefaults.standard.set(recordData, forKey: "vehicle.lastReport.readOnly.latest")
                 }
                 cloudDataStatus = value.snapshotTimeSeconds > 0 ? "" : "服务端未提供上报时间，读数时间以本机收到为准"
            }
            cloudDataStatus = "正在读取车辆数据…"
            do {
                guard refreshed.canReadVehicleData else { throw OfficialCloudIssue(stage: "summary", category: "缺少 T-box 参数") }
                let telemetry = try await fetchCloudTelemetryWithTimeout(authorizationID: refreshed.authorizationID)
                guard !Task.isCancelled,
                      cloudTelemetryRequestID == requestID,
                      cloudSummary?.authorizationID == refreshed.authorizationID,
                      cloudSummary?.association == refreshed.association else { return }
                display(telemetry, origin: "云端车况")
            } catch {
                if error is CloudTelemetryReadError {
                    guard !Task.isCancelled,
                          cloudTelemetryRequestID == requestID,
                          cloudSummary?.authorizationID == refreshed.authorizationID,
                          cloudSummary?.association == refreshed.association else { return }
                    cloudDataStatus = cloudTelemetry == nil
                        ? "读取车况超时，服务端暂未返回有效数据"
                        : "读取车况超时，保留上次有效读数"
                    return
                }
                guard !Task.isCancelled,
                      cloudTelemetryRequestID == requestID,
                      cloudSummary?.authorizationID == refreshed.authorizationID,
                      cloudSummary?.association == refreshed.association else { return }
                let issue = (error as? OfficialCloudIssue) ?? .sanitized(error, stage: "vehicleTelemetry")
                if issue.isCloudSessionSuperseded {
                    if let current = cloudSummary {
                        await cloudClient.invalidateSessionAfterCloudConflict(issue, authorizationID: current.authorizationID)
                    }
                    if let current = cloudSummary { retainedCloudSummary = current }
                    interruptCloudTask()
                    cloudSummary = nil
                    cloudSessionExpired = true
                    cloudAction = nil
                    cloudMenu = nil
                    lastCloudResult = nil
                    reportOrigin = reportOrigin.isEmpty ? "本机缓存" : reportOrigin
                    cloudDataStatus = "云端已在其他手表设备登录，本机会话已失效。当前保留最后车况缓存，仅可查看；请重新扫码授权。"
                    cloudStatus = cloudDataStatus
                    return
                }
                var fallbackNotes: [String] = []
                if issue.telemetryHint == .noVehicleData {
                    let stage = issue.round.map { "车况结果第 \($0) 次轮询" }
                        ?? (issue.stage == "vehicleRealTimeRequest" ? "发起车况请求" : "读取车况")
                    let layer = issue.telemetryLayer.map { "（\($0.rawValue)）" } ?? ""
                    let server = issue.serverText.map { "；服务端：\($0)" } ?? ""
                    cloudDataStatus = "\(stage)返回“云端暂无车况数据” [\(issue.category)]\(layer)\(server)"
                    return
                }
                if (issue.category == "business:29" || issue.category == "noMeasurements" || !refreshed.canReadVehicleData),
                   issue.telemetryHint != .authorization, issue.telemetryHint != .throttled, issue.telemetryHint != .parameters {
                    cloudDataStatus = "正在查询云端已有记录…"
                    for metadata in [false, true] {
                        let label = metadata ? "车辆资料" : "云端状态"
                        do {
                            let report = try await cloudClient.reportedStatus(for: refreshed, metadata: metadata)
                            guard !Task.isCancelled, cloudTelemetryRequestID == requestID,
                                  cloudSummary == refreshed else { return }
                            if let report {
                                display(report, origin: label)
                                return
                            }
                            fallbackNotes.append("\(label)无读数")
                        } catch {
                            guard !Task.isCancelled, cloudTelemetryRequestID == requestID, cloudSummary == refreshed else { return }
                            let failure = (error as? OfficialCloudIssue) ?? .sanitized(error, stage: label)
                            fallbackNotes.append("\(label)失败（\(failure.category)）")
                            // 授权/限流是终态，两步都不必再试；其余（含 29）继续下一步。
                            if failure.telemetryHint == .authorization || failure.telemetryHint == .throttled
                                || failure.telemetryHint == .parameters { break }
                        }
                    }
                }
                let previous = cloudTelemetry == nil ? "" : "，保留上次云端读数"
                let fallback = fallbackNotes.isEmpty ? "" : "，回退：\(fallbackNotes.joined(separator: "、"))"
                if issue.category == "noMeasurements", let round = issue.round {
                    cloudDataStatus = "查询 \(round) 次仍未收到有效车况\(fallback)\(previous)"
                } else {
                    let stage = issue.round.map { "第 \($0) 次查询车况" }
                        ?? (issue.stage == "vehicleRealTimeRequest" ? "发起车况请求" : "读取车况")
                    let detail = [issue.telemetryLayer?.rawValue, issue.telemetryHint?.rawValue]
                        .compactMap { $0 }.joined(separator: " · ")
                    let hint = detail.isEmpty ? "" : " · \(detail)"
                    // code 未知时直接展示服务端原文，避免“未识别”吞掉排查线索。
                    let server = issue.serverText.map { " · 服务端：\($0)" } ?? ""
                    cloudDataStatus = "\(stage)失败（\(issue.category)）\(hint)\(server)\(fallback)\(previous)"
                }
            }
        } catch {
            guard !Task.isCancelled else { return }
            interruptCloudTask()
            if retainedCloudSummary != nil, cloudTelemetry != nil {
                cloudSessionExpired = true
                reportOrigin = reportOrigin.isEmpty ? "本机缓存" : reportOrigin
                cloudDataStatus = "云会话读取失败，当前显示最后一次车况缓存；请重新扫码恢复实时数据"
            } else {
                cloudTelemetry = nil
                cloudSummary = nil
            }
            lastCloudResult = nil
            cloudAction = nil
            cloudMenu = nil
            cloudStatus = "云会话读取失败：\(OfficialCloudIssue.sanitized(error, stage: "summary").category)"
        }
    }

    private func fetchCloudTelemetryWithTimeout(authorizationID: UUID) async throws -> OfficialCloudTelemetry {
        let client = cloudClient
        return try await withThrowingTaskGroup(of: OfficialCloudTelemetry.self) { group in
            group.addTask { try await client.fetchVehicleStatus(authorizationID: authorizationID, includeStatusNow: true) }
            group.addTask {
                // Six no-data polls can back off for about 20.5 seconds before network time.
                // Keep this outer deadline long enough for the bounded request sequence to finish.
                try await Task.sleep(nanoseconds: 60_000_000_000)
                throw CloudTelemetryReadError.timedOut
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw CloudTelemetryReadError.timedOut }
            return result
        }
    }

    private func interruptCloudTask() {
        cloudGeneration &+= 1
        cloudTask?.cancel()
    }

    private func matchesCurrentSession(_ summary: OfficialCloudSessionSummary, generation: UInt64) -> Bool {
        generation == cloudGeneration && !Task.isCancelled
            && cloudSummary?.authorizationID == summary.authorizationID
            && cloudSummary?.association == summary.association
            && cloudSummary?.canControl == true
    }

    private func cloudTitle(_ action: OfficialCloudAction) -> String {
        switch action {
        case .acOn: return "开启空调（\(Int(acTemp)) °C）"
        case .acOff: return "关闭空调"
        case .windows: return "关闭车窗"
        case .airVent: return "车窗通风"
        case .trunkOpen: return "打开尾箱"
        case .trunkClose: return "关闭尾箱"
        case .flash: return "闪灯"
        case .find: return "寻车"
        case .start: return "启动不驱动"
        case .lock: return "上锁"
        case .unlock: return "解锁"
        case .off: return "熄火/断电"
        case .bookingAir, .bookingAirUppercase: return "预约空调"
        }
    }

    private func requestCloud(_ action: OfficialCloudAction) {
        guard cloudReady, !cloudBusy, !cloudTelemetryBusy else { return }
        if confirmControl || [.trunkOpen, .start, .flash, .bookingAir, .bookingAirUppercase].contains(action) {
            cloudAction = action
        } else {
            sendCloud(action)
        }
    }

    private func sendCloud(_ action: OfficialCloudAction) {
        guard isSelected, scenePhase == .active, !showCarKey,
              !cloudBusy, !cloudTelemetryBusy, cloudReady, let summary = cloudSummary, let association = summary.association else { return }
        let temperature = Int(acTemp)
        cloudAction = nil
        cloudBusy = true
        cloudStatus = "正在提交云端指令并查询回执…"
        let generation = cloudGeneration
        cloudTask = Task { @MainActor in
            defer { cloudBusy = false; cloudTask = nil }
            do {
                let result = try await cloudClient.submitControl(action: action, temperature: temperature,
                    authorizationID: summary.authorizationID, association: association)
                guard matchesCurrentSession(summary, generation: generation) else { return }
                lastCloudResult = result
                showCloudResult(result)
            } catch {
                guard matchesCurrentSession(summary, generation: generation) else { return }
                cloudStatus = Task.isCancelled
                    ? "云控等待已中断；已发送指令仍可能执行，请核实车辆状态"
                    : "云控未完成：\(OfficialCloudIssue.sanitized(error, stage: "control").category)"
            }
        }
    }

    private func resumeCloudReceipt(_ previous: OfficialCloudCommandResult) {
        guard !cloudBusy, !cloudTelemetryBusy, cloudReady, let summary = cloudSummary else { return }
        cloudBusy = true
        cloudStatus = "正在查询上次指令回执…"
        let generation = cloudGeneration
        cloudTask = Task { @MainActor in
            defer { cloudBusy = false; cloudTask = nil }
            do {
                let result = try await cloudClient.queryControlReceipt(previous)
                guard matchesCurrentSession(summary, generation: generation) else { return }
                lastCloudResult = result
                showCloudResult(result)
            } catch {
                guard matchesCurrentSession(summary, generation: generation) else { return }
                cloudStatus = Task.isCancelled
                    ? "回执等待已中断，请核实车辆状态"
                    : "回执查询未完成：\(OfficialCloudIssue.sanitized(error, stage: "receipt").category)"
            }
        }
    }

    private func showCloudResult(_ result: OfficialCloudCommandResult) {
        switch result.protocolState {
        case .confirmedByProtocol: cloudStatus = "协议回执成功，请现场核实车辆状态"
        case .failedByProtocol: cloudStatus = "协议回执报告执行失败"
        case .deliveryUnknown: cloudStatus = "发送结果未知，请先核实车辆状态再操作"
        case .pollingExhausted, .acceptedWithoutReceipt: cloudStatus = "已提交，暂未获得最终回执"
        case .pollingInterrupted: cloudStatus = "回执查询中断，请核实车辆状态"
        case .cancelled: cloudStatus = "查询已取消，请核实车辆状态"
        }
    }

    private func restoreReadOnlyCloudCache() {
        guard cloudTelemetry == nil,
              let data = UserDefaults.standard.data(forKey: "vehicle.lastReport.readOnly.latest"),
              let record = try? JSONDecoder().decode(DmCloudReadOnlyCacheRecord.self, from: data),
              record.telemetry.hasMeasurements else { return }
        retainedCloudSummary = record.summary
        cloudTelemetry = record.telemetry
        cloudSessionExpired = true
        reportOrigin = "本机缓存"
        cloudDataStatus = "云会话未建立，当前显示最后一次车况缓存；仅可查看，重新扫码后恢复实时读取"
    }

    private func refresh() {
        if mqtt.canQuery { mqtt.querySnapshot() }
        if local.running { local.querySnapshot() }
        cloudSessionRevision &+= 1
    }
}
