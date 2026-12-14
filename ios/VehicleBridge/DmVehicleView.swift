import SwiftUI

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
    @AppStorage("dm.confirmControl") private var confirmControl = false
    @State private var confirmCommand: VehicleKeyCommand?
    @State private var acTemp: Double = 24
    @State private var acDuration = 20

    @State private var showHud = false
    @State private var cloudClient = OfficialCloudAuthorizer(transport: OfficialURLSessionTransport(session: .shared))
    @State private var cloudSummary: OfficialCloudSessionSummary?
    @State private var cloudAction: OfficialCloudAction?
    @State private var cloudMenu: String?
    @State private var cloudBusy = false
    @State private var cloudStatus = ""
    @State private var lastCloudResult: OfficialCloudCommandResult?
    @State private var cloudTask: Task<Void, Never>?
    @State private var cloudGeneration: UInt64 = 0
    @State private var cloudSessionRevision: UInt64 = 0
    private var cloudSummaryRefreshID: String {
        "\(isSelected)-\(scenePhase == .active)-\(showCarKey)-\(cloudSessionRevision)"
    }
    private var presentation: DmVehiclePresentation {
        .resolve(mqtt: mqtt.state, mqttReceivedAt: mqtt.receivedAt,
                 local: local.state, localReceivedAt: local.receivedAt)
    }
    private var snapshot: DmVehicleSnapshot { presentation.snapshot }
    private var receivedAt: Date? { presentation.receivedAt }
    private var hasData: Bool { snapshot.hasAny }
    private func isExpired(at now: Date) -> Bool {
        guard let oldest = presentation.oldestFieldReceivedAt else { return true }
        return now.timeIntervalSince(oldest) > 120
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
                    if !hasData {
                        emptyCard
                        if cloudReady {
                            controlCard
                            acCard
                        }
                    } else {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            if isExpired(at: context.date) { expiredBar }
                        }
                        energyCard
                        controlCard
                        lanCard
                        acCard
                        envCard
                        tyreCard
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 24)
            }
            .background(t.bg).navigationBarHidden(true)
            .navigationDestination(isPresented: $showMoreControl) { DmMoreControlView(mqtt: mqtt) }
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

    // 空态卡（截图1：添加车辆后查看车辆状态 + 添加车辆按钮）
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

    private var energyCard: some View {
        DmCardBox(padding: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("能量").font(DmFont.micro()).foregroundColor(t.textTertiary)
                    Spacer()
                    Text(DmFormat.time(receivedAt)).font(DmFont.micro()).foregroundColor(t.textTertiary)
                }
                HStack(alignment: .lastTextBaseline, spacing: 4) {
                    Text(DmFormat.value(snapshot.soc))
                        .font(DmFont.display()).foregroundColor(t.textPrimary)
                    Text("%").font(DmFont.caption()).foregroundColor(t.textTertiary)
                    Spacer()
                    Text("续航 \(DmFormat.value(snapshot.rangeKm, unit: " km"))")
                        .font(DmFont.caption()).foregroundColor(t.textTertiary)
                }
                HStack(spacing: 16) {
                    smallMetric("车速", DmFormat.value(snapshot.speedKph, unit: " km/h"))
                    smallMetric("总里程", DmFormat.value(snapshot.totalMileageKm, unit: " km"))
                    smallMetric("燃油", DmFormat.value(snapshot.fuelPct, unit: "%"))
                }.padding(.top, 6)
            }
        }.padding(.bottom, 10)
    }
    private func smallMetric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(DmFont.micro()).foregroundColor(t.textTertiary)
            Text(value).font(DmFont.caption(.bold)).foregroundColor(t.textPrimary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var controlCard: some View {
        DmCardBox(padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("车辆控制").font(DmFont.h3(.bold)).foregroundColor(t.textPrimary)
                    Spacer()
                    DmChip(text: key.authenticated ? "蓝牙优先 ▾" : "蓝牙未连接 ▾",
                           fg: key.authenticated ? t.accentText : t.textTertiary,
                           bg: key.authenticated ? t.accentSoft : t.offlineSoft, height: 30)
                }
                HStack(spacing: 12) {
                    controlButton("解锁", icon: "lock.open.fill", command: .unlock)
                    controlButton("上锁", icon: "lock.fill", command: .lock)
                    controlButton("车窗", icon: "rectangle.on.rectangle", command: nil)
                    controlButton("尾箱", icon: "car.side.fill", command: nil)
                }
                if !key.canControl {
                    Text("请先在「蓝牙」页启动采集、绑定钥匙并认证")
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
    private func controlButton(_ title: String, icon: String, command: VehicleKeyCommand?) -> some View {
        Button {
            if let command {
                if confirmControl { confirmCommand = command }
                else { key.perform(command) }
            } else { cloudMenu = title }
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    Circle().fill(t.keyBg).frame(width: 56, height: 56)
                    Image(systemName: icon).font(.system(size: 24))
                        .foregroundColor((command == nil ? cloudReady && !cloudBusy : key.canControl) ? t.accent : t.textDisabled)
                }
                Text(title).font(DmFont.micro()).foregroundColor(t.textPrimary)
            }.frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .disabled(command == nil ? (!cloudReady || cloudBusy) : !key.canControl)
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

    // 远程空调（截图1：温度/滑条/风量格/时长/循环）
    private var acCard: some View {
        DmCardBox(padding: 14) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("远程空调").font(DmFont.h3(.bold)).foregroundColor(t.textPrimary)
                    Spacer()
                    Text(acStateText).font(DmFont.micro()).foregroundColor(t.textSecondary)
                }
                Text("目标温度；运行时长待确认").font(DmFont.micro()).foregroundColor(t.textTertiary)
                HStack(spacing: 8) {
                    Image(systemName: "snowflake").foregroundColor(t.accent)
                    Text(displayTemp).font(.system(size: 26, weight: .bold)).foregroundColor(t.textPrimary)
                }
                Slider(value: $acTemp, in: 17...33, step: 1).tint(t.accent)
                HStack(spacing: 8) {
                    Image(systemName: "fan").foregroundColor(t.accent)
                    Text(displayWind).font(.system(size: 22, weight: .bold)).foregroundColor(t.textPrimary)
                }
                // 风量格
                HStack(spacing: 6) {
                    ForEach(0..<7, id: \.self) { i in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Double(i) < (snapshot.acWindLevel ?? 0) ? t.accent : t.surfaceSunken)
                            .frame(height: 4)
                    }
                }
                HStack(spacing: 8) {
                    ForEach([10, 15, 20, 25], id: \.self) { d in
                        Button("\(d)分") { acDuration = d }
                            .font(DmFont.caption())
                            .foregroundColor(acDuration == d ? t.accentText : t.textSecondary)
                            .frame(maxWidth: .infinity).frame(height: 28)
                            .background(acDuration == d ? t.accentSoft : t.surfaceSunken)
                            .clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))
                            .overlay(RoundedRectangle(cornerRadius: DmRadius.sm)
                                .strokeBorder(acDuration == d ? t.accent : .clear, lineWidth: 1))
                    }
                }.disabled(true).opacity(0.5)
                Text("时长设置待接入").font(DmFont.micro()).foregroundColor(t.textTertiary)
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
                    }.buttonStyle(.plain).disabled(!cloudReady || cloudBusy)
                    Button { requestCloud(.acOn) } label: {
                        Text(cloudBusy ? "查询回执中…" : "立即开启").font(DmFont.body(.bold)).foregroundColor(.white)
                            .frame(maxWidth: .infinity).frame(height: 44)
                            .background(LinearGradient(colors: [t.accentTop, t.accentBottom], startPoint: .top, endPoint: .bottom))
                            .clipShape(RoundedRectangle(cornerRadius: DmRadius.md))
                    }.buttonStyle(.plain).disabled(!cloudReady || cloudBusy)
                }
                if let result = lastCloudResult,
                   [.pollingExhausted, .acceptedWithoutReceipt, .pollingInterrupted, .cancelled].contains(result.protocolState),
                   result.receiptUUID != nil {
                    Button("继续查询上次回执") { resumeCloudReceipt(result) }
                        .font(DmFont.caption()).disabled(cloudBusy)
                }
                Text(cloudStatus.isEmpty ? (cloudReady ? "云端车辆 \(cloudSummary?.maskedVIN ?? "--")" : "请先在钥匙页完成官方云授权") : cloudStatus)
                    .font(DmFont.micro()).foregroundColor(t.textTertiary)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.bottom, 10)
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
        DmCardBox(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("环境与健康").font(DmFont.h3(.bold)).foregroundColor(t.textPrimary)
                    Spacer()
                    Text(DmFormat.time(receivedAt)).font(DmFont.micro()).foregroundColor(t.textTertiary)
                }
                HStack {
                    envItem("车内温度", DmFormat.value(snapshot.insideTempC, unit: " °C"))
                    envItem("车外温度", DmFormat.value(snapshot.outsideTempC, unit: " °C"))
                    envItem("数据来源", presentation.sourceLabel)
                }
                Text(snapshot.lampsSummary).font(DmFont.caption())
                    .foregroundColor(snapshot.lampsWarningCount > 0 ? t.warning : (snapshot.lampsAllNormal ? t.success : t.textTertiary))
                Button { showLamps.toggle() } label: {
                    HStack {
                        Text("告警灯 \(snapshot.lampsReportedCount)/5 已上报 · \(showLamps ? "收起" : "展开")")
                            .font(DmFont.caption()).foregroundColor(t.textSecondary)
                        Spacer()
                        Text("\(snapshot.lampsWarningCount) 项告警").font(DmFont.micro())
                            .foregroundColor(snapshot.lampsWarningCount > 0 ? t.warning : t.textTertiary)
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
                        detailRow("车窗", snapshot.windowsSummary)
                        detailRow("天窗", snapshot.moonroofSummary)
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
        DmCardBox(padding: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("四轮胎压").font(DmFont.h3(.bold)).foregroundColor(t.textPrimary)
                    Spacer()
                    Text("单位 kPa").font(DmFont.micro()).foregroundColor(t.textTertiary)
                }
                HStack(spacing: 12) {
                    tyre("左前", snapshot.tyreLf); tyre("右前", snapshot.tyreRf)
                    tyre("左后", snapshot.tyreLb); tyre("右后", snapshot.tyreRb)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    private func tyre(_ title: String, _ value: Double?) -> some View {
        VStack(spacing: 4) {
            Text(DmFormat.tyre(value)).font(.system(size: 18, weight: .bold)).foregroundColor(t.textPrimary)
            Text(title).font(DmFont.micro()).foregroundColor(t.textTertiary)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 10)
        .background(t.surfaceSunken).clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))
    }

    private var cloudReady: Bool {
        cloudSummary?.canControl == true
    }

    private func reloadCloudSummary() async {
        do {
            let refreshed = try await cloudClient.storedSessionSummary()
            guard !Task.isCancelled else { return }
            if cloudSummary?.authorizationID != refreshed?.authorizationID
                || cloudSummary?.association != refreshed?.association
                || cloudSummary?.canControl != refreshed?.canControl {
                interruptCloudTask()
                lastCloudResult = nil
                cloudAction = nil
                cloudMenu = nil
                cloudStatus = ""
            }
            cloudSummary = refreshed
        } catch {
            guard !Task.isCancelled else { return }
            interruptCloudTask()
            cloudSummary = nil
            lastCloudResult = nil
            cloudAction = nil
            cloudMenu = nil
            cloudStatus = "云会话读取失败：\(OfficialCloudIssue.sanitized(error, stage: "summary").category)"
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
        default: return action.commandType
        }
    }

    private func requestCloud(_ action: OfficialCloudAction) {
        guard cloudReady, !cloudBusy else { return }
        if confirmControl || action == .trunkOpen {
            cloudAction = action
        } else {
            sendCloud(action)
        }
    }

    private func sendCloud(_ action: OfficialCloudAction) {
        guard isSelected, scenePhase == .active, !showCarKey,
              !cloudBusy, cloudReady, let summary = cloudSummary, let association = summary.association else { return }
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
        guard !cloudBusy, cloudReady, let summary = cloudSummary else { return }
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

    private func refresh() {
        if mqtt.canQuery { mqtt.querySnapshot() }
        if local.running { local.querySnapshot() }
    }
}
