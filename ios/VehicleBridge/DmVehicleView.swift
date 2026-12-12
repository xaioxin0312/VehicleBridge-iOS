import SwiftUI

// MARK: - 车辆页（1:1 复刻 fragment_vehicle.xml，并接入真实车况与控制）
@MainActor
struct DmVehicleView: View {
    @ObservedObject var mqtt: VehicleViewModel
    @ObservedObject var local: LocalVehicleModel
    @ObservedObject var key: VehicleKeyModel

    @State private var showMoreControl = false
    @State private var showCarKey = false
    @State private var showLamps = false
    @State private var showDetail = false
    @State private var confirmCommand: VehicleKeyCommand?

    private var snapshot: DmVehicleSnapshot {
        // 优先 MQTT，其次局域网；两者都无则空。
        var merged = DmVehicleSnapshot.empty
        if let state = mqtt.state { merged = DmVehicleSnapshot.from(state) }
        if let state = local.state { merged = merged.merged(with: DmVehicleSnapshot.from(state)) }
        return merged
    }
    private var receivedAt: Date? { mqtt.receivedAt ?? local.receivedAt }
    private var hasData: Bool { snapshot.hasAny }
    private var isExpired: Bool {
        guard let receivedAt else { return true }
        return Date().timeIntervalSince(receivedAt) > 120
    }
    private var availableChannels: [String] {
        var list: [String] = []
        if mqtt.status == .connected { list.append("MQTT") }
        if mqtt.status == .connected { list.append("TCP") }
        if local.running { list.append("局域网") }
        return list
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    if isExpired { statusBar }
                    energyCard
                    controlCard
                    lanControlCard
                    acCard
                    envCard
                    tyreCard
                }
                .padding(.horizontal, DmSpace.s4)
                .padding(.bottom, DmSpace.s6)
            }
            .background(DmColor.bg)
            .navigationBarHidden(true)
            .navigationDestination(isPresented: $showMoreControl) { DmMoreControlView(mqtt: mqtt) }
            .navigationDestination(isPresented: $showCarKey) { DmCarKeyView(key: key) }
            .confirmationDialog("确认指令", isPresented: .constant(confirmCommand != nil), presenting: confirmCommand) { command in
                Button(command.title, role: .destructive) {
                    key.perform(command)
                    confirmCommand = nil
                }
                Button("取消", role: .cancel) { confirmCommand = nil }
            } message: { command in
                Text("将向车辆发送一次「\(command.title)」。协议回包不等于物理执行，请现场核实。")
            }
        }
    }

    // 顶部：迪联管家 + 通道 chips（真实连接状态）+ HUD
    private var header: some View {
        HStack(spacing: 0) {
            Text("迪联管家").font(DmFont.h3(.bold)).foregroundColor(DmColor.textPrimary).lineLimit(1)
            HStack(spacing: 5) {
                ForEach(["MQTT", "TCP", "局域网"], id: \.self) { name in
                    let on = availableChannels.contains(name)
                    DmChip(text: name,
                           fg: on ? DmColor.accentText : DmColor.textTertiary,
                           bg: on ? DmColor.accentSoft : DmColor.offlineSoft)
                }
            }.padding(.leading, 8)
            Spacer()
            Button { showMoreControl = true } label: {
                Text("HUD").font(DmFont.micro(.bold)).foregroundColor(DmColor.textPrimary)
                    .padding(.horizontal, 10).frame(height: 28)
                    .background(LinearGradient(colors: [DmColor.btnTop, DmColor.btnBottom], startPoint: .top, endPoint: .bottom))
                    .clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))
                    .overlay(RoundedRectangle(cornerRadius: DmRadius.sm).strokeBorder(DmColor.border, lineWidth: 0.75))
            }.buttonStyle(.plain)
        }
        .frame(height: 56)
    }

    private var statusBar: some View {
        HStack {
            Text(hasData ? "⚠ 数据已过期" : "⚠ 尚无车况数据")
                .font(DmFont.caption()).foregroundColor(DmColor.warning)
            Spacer()
            Button("去刷新") { refresh() }
                .font(DmFont.caption(.bold)).foregroundColor(DmColor.textPrimary)
        }
        .padding(.horizontal, DmSpace.s3).frame(height: 44)
        .dmCard(padding: 0)
        .padding(.bottom, DmSpace.s2)
    }

    // 能量卡：真实 SOC / 续航 / 里程
    private var energyCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("能量").font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
                Spacer()
                Text(DmFormat.time(receivedAt)).font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
            }
            HStack(alignment: .lastTextBaseline, spacing: 4) {
                Text(snapshot.soc.map { String(Int($0.rounded())) } ?? "--")
                    .font(DmFont.display()).foregroundColor(DmColor.textPrimary)
                Text("%").font(DmFont.caption()).foregroundColor(DmColor.textTertiary)
                Spacer()
                Text("续航 \(snapshot.rangeKm.map { String(Int($0.rounded())) + " km" } ?? "-- km")")
                    .font(DmFont.caption()).foregroundColor(DmColor.textTertiary)
            }
            HStack(spacing: DmSpace.s4) {
                smallMetric("车速", DmFormat.value(snapshot.speedKph, unit: " km/h"))
                smallMetric("总里程", DmFormat.value(snapshot.totalMileageKm, unit: " km"))
                smallMetric("燃油", DmFormat.value(snapshot.fuelPct, unit: "%"))
            }
            .padding(.top, 6)
        }
        .dmCard()
        .padding(.bottom, DmSpace.s3)
    }
    private func smallMetric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
            Text(value).font(DmFont.caption(.bold)).foregroundColor(DmColor.textPrimary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    // 车辆控制：解锁 / 上锁 / 车窗 / 尾箱（接蓝牙 DK 命令）
    private var controlCard: some View {
        VStack(alignment: .leading, spacing: DmSpace.s3) {
            HStack {
                Text("车辆控制").font(DmFont.h3(.bold)).foregroundColor(DmColor.textPrimary)
                Spacer()
                DmChip(text: key.authenticated ? "蓝牙已连接 ▾" : "蓝牙未连接 ▾",
                       fg: key.authenticated ? DmColor.accentText : DmColor.textTertiary,
                       bg: key.authenticated ? DmColor.accentSoft : DmColor.offlineSoft, height: 30)
            }
            HStack(spacing: DmSpace.s3) {
                controlButton("解锁", icon: "lock.open.fill", command: .unlock)
                controlButton("上锁", icon: "lock.fill", command: .lock)
                controlButton("车窗", icon: "rectangle.on.rectangle", command: nil)
                controlButton("尾箱", icon: "car.side.fill", command: nil)
            }
            if !key.canControl {
                Text(key.authenticated ? key.journalStatus : "请先在「蓝牙」页扫描、绑定钥匙并认证")
                    .font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
            }
            Button { showMoreControl = true } label: {
                Text("更多控制 ›").font(DmFont.caption()).foregroundColor(DmColor.textPrimary)
                    .frame(maxWidth: .infinity).frame(height: 40)
                    .background(LinearGradient(colors: [DmColor.btnTop, DmColor.btnBottom], startPoint: .top, endPoint: .bottom))
                    .clipShape(RoundedRectangle(cornerRadius: DmRadius.md))
                    .overlay(RoundedRectangle(cornerRadius: DmRadius.md).strokeBorder(DmColor.border, lineWidth: 0.75))
            }.buttonStyle(.plain)
        }
        .dmCard()
        .padding(.bottom, DmSpace.s3)
    }
    private func controlButton(_ title: String, icon: String, command: VehicleKeyCommand?) -> some View {
        Button {
            if let command { confirmCommand = command }
        } label: {
            VStack(spacing: 6) {
                ZStack {
                    Circle().fill(DmColor.keyBg).frame(width: 56, height: 56)
                    Image(systemName: icon).font(.system(size: 24))
                        .foregroundColor(command == nil ? DmColor.textDisabled : DmColor.accent)
                }
                Text(title).font(DmFont.micro()).foregroundColor(DmColor.textPrimary)
            }.frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .disabled(command == nil || !key.canControl)
    }

    private var lanControlCard: some View {
        NavigationLink { LocalVehicleView(model: local, pairing: mqtt.pairing) } label: {
            HStack(spacing: DmSpace.s3) {
                Text("控").font(DmFont.caption(.bold)).foregroundColor(DmColor.accentText)
                    .frame(width: 36, height: 36).background(DmColor.accentSoft).clipShape(Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text("车辆控制").font(DmFont.body(.bold)).foregroundColor(DmColor.textPrimary)
                    Text(local.running ? "局域网已启动" : "局域网 / MQTT 控车入口")
                        .font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
                }
                Spacer()
                Text("›").font(.system(size: 22)).foregroundColor(DmColor.textTertiary)
            }
            .frame(height: 56).dmCard(padding: DmSpace.s4)
        }.buttonStyle(.plain).padding(.bottom, DmSpace.s3)
    }

    // 远程空调：真实车内温度/风量
    private var acCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("远程空调").font(DmFont.h3(.bold)).foregroundColor(DmColor.textPrimary)
                Spacer()
                Text(acStateText).font(DmFont.micro()).foregroundColor(DmColor.textSecondary)
            }
            Text("点开启立即运行 \(acDuration) 分钟").font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
            HStack(spacing: 8) {
                Image(systemName: "snowflake").foregroundColor(DmColor.accent)
                Text(displayTemp).font(.system(size: 24, weight: .bold)).foregroundColor(DmColor.textPrimary)
            }
            Slider(value: $acTemp, in: 16...30, step: 1).tint(DmColor.accent)
            HStack(spacing: 8) {
                Image(systemName: "fan").foregroundColor(DmColor.accent)
                Text(displayWind).font(.system(size: 20, weight: .bold)).foregroundColor(DmColor.textPrimary)
            }
            HStack(spacing: 8) {
                ForEach([10, 15, 20, 25], id: \.self) { d in
                    Button("\(d)分") { acDuration = d }
                        .font(DmFont.caption())
                        .foregroundColor(acDuration == d ? DmColor.textPrimary : DmColor.textSecondary)
                        .frame(maxWidth: .infinity).frame(height: 26)
                        .background(acDuration == d ? DmColor.accentSoft : DmColor.surfaceSunken)
                        .clipShape(Capsule())
                }
            }
            HStack(spacing: 8) {
                cycleButton("内循环", active: snapshot.acCycleMode == 1)
                cycleButton("前除霜", active: snapshot.acFrontDefrost == 1)
                cycleButton("后除霜", active: snapshot.acRearDefrost == 1)
            }
            HStack(spacing: 10) {
                Text("关闭空调").font(DmFont.body()).foregroundColor(DmColor.textSecondary)
                    .frame(maxWidth: .infinity).frame(height: 44)
                    .background(DmColor.surfaceSunken)
                    .clipShape(RoundedRectangle(cornerRadius: DmRadius.md))
                Text("立即开启 · \(acDuration)分").font(DmFont.body(.bold)).foregroundColor(.white)
                    .frame(maxWidth: .infinity).frame(height: 44)
                    .background(DmColor.accent.opacity(0.45))
                    .clipShape(RoundedRectangle(cornerRadius: DmRadius.md))
            }
            Text("远程空调需官方云会话；本轮仅展示车机上报的真实空调状态，未接入云指令。" )
                .font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
        }
        .dmCard().padding(.bottom, DmSpace.s3)
    }
    @State private var acTemp: Double = 24
    @State private var acDuration = 20
    private var displayTemp: String {
        if let t = snapshot.acTempRaw, t > 0 { return "\(Int(t)) °C" }
        return "-- °C"
    }
    private var displayWind: String {
        if let w = snapshot.acWindLevel, w >= 0 { return "\(Int(w))档" }
        return "--档"
    }
    private var acStateText: String {
        switch snapshot.acPowerState {
        case 1: return "运行中"
        case 0: return "已关闭"
        default: return "状态未知"
        }
    }
    private func cycleButton(_ title: String, active: Bool) -> some View {
        Text(title).font(DmFont.caption())
            .foregroundColor(active ? DmColor.accentText : DmColor.textSecondary)
            .frame(maxWidth: .infinity).frame(height: 26)
            .background(active ? DmColor.accentSoft : DmColor.surfaceSunken)
            .clipShape(Capsule())
    }

    // 环境与健康：真实温度 + 五项告警灯
    private var envCard: some View {
        VStack(alignment: .leading, spacing: DmSpace.s3) {
            HStack {
                Text("环境与健康").font(DmFont.h3(.bold)).foregroundColor(DmColor.textPrimary)
                Spacer()
                Text(DmFormat.time(receivedAt)).font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
            }
            HStack {
                envItem("车内温度", DmFormat.value(snapshot.insideTempC, unit: " °C"))
                envItem("车外温度", DmFormat.value(snapshot.outsideTempC, unit: " °C"))
                envItem("数据来源", mqtt.state?.source ?? local.state?.source ?? "--")
            }
            Text(lampsSummary)
                .font(DmFont.caption())
                .foregroundColor(snapshot.lampsAllNormal ? DmColor.success : DmColor.textTertiary)
            Button { showLamps.toggle() } label: {
                HStack {
                    Text("\(snapshot.lampsKnown ? "5" : "--") 灯\(snapshot.lampsAllNormal ? "正常" : "") · \(showLamps ? "收起" : "展开")")
                        .font(DmFont.caption()).foregroundColor(DmColor.textSecondary)
                    Spacer()
                    Text("自检 --").font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
                }.frame(height: 40)
            }.buttonStyle(.plain)
            if showLamps {
                HStack(spacing: DmSpace.s3) {
                    lampItem("ABS", snapshot.lampAbs)
                    lampItem("EPS", snapshot.lampEps)
                    lampItem("ESP", snapshot.lampEsp)
                    lampItem("SRS", snapshot.lampSrs)
                    lampItem("SVS", snapshot.lampSvs)
                }
            }
            Button { showDetail.toggle() } label: {
                Text("车况详情 ›").font(DmFont.caption()).foregroundColor(DmColor.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading).frame(height: 40)
            }.buttonStyle(.plain)
            if showDetail { detailList }
        }
        .dmCard().padding(.bottom, DmSpace.s3)
    }
    private var lampsSummary: String {
        if snapshot.lampsAllNormal { return "✓ 车况自检通过 · 5 项告警灯全灭" }
        if snapshot.lampsKnown { return "⚠ 存在告警灯点亮，请查看明细" }
        return "告警灯状态尚未上报"
    }
    private func envItem(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
            Text(value).font(DmFont.body(.bold)).foregroundColor(DmColor.textPrimary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func lampItem(_ name: String, _ value: Int?) -> some View {
        let normal = value == 0
        return VStack(spacing: 4) {
            ZStack {
                Circle().fill(normal ? DmColor.successSoft : DmColor.surfaceSunken).frame(width: 40, height: 40)
                Image(systemName: normal ? "checkmark" : "exclamationmark")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(normal ? DmColor.success : DmColor.textTertiary)
            }
            Text(name).font(DmFont.micro())
                .foregroundColor(normal ? DmColor.success : DmColor.textTertiary)
        }.frame(maxWidth: .infinity)
    }
    private var detailList: some View {
        VStack(alignment: .leading, spacing: 6) {
            detailRow("门锁", snapshot.doorLock.map { $0 == 2 ? "已锁" : "未锁" } ?? "--")
            detailRow("车窗", windowSummary)
            detailRow("天窗", snapshot.windowMoon.map { $0 == 0 ? "关闭" : "开启" } ?? "--")
        }.padding(.top, 4)
    }
    private func detailRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).font(DmFont.caption()).foregroundColor(DmColor.textTertiary)
            Spacer()
            Text(value).font(DmFont.caption()).foregroundColor(DmColor.textPrimary)
        }
    }
    private var windowSummary: String {
        let values = [snapshot.windowLf, snapshot.windowRf, snapshot.windowLr, snapshot.windowRr].compactMap { $0 }
        guard !values.isEmpty else { return "--" }
        let open = values.filter { $0 != 0 }.count
        return open == 0 ? "全部关闭" : "\(open) 扇开启"
    }

    // 四轮胎压
    private var tyreCard: some View {
        VStack(alignment: .leading, spacing: DmSpace.s3) {
            HStack {
                Text("四轮胎压").font(DmFont.h3(.bold)).foregroundColor(DmColor.textPrimary)
                Spacer()
                Text("单位 kPa").font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
            }
            HStack(spacing: DmSpace.s3) {
                tyre("左前", snapshot.tyreLf); tyre("右前", snapshot.tyreRf)
                tyre("左后", snapshot.tyreLb); tyre("右后", snapshot.tyreRb)
            }
        }
        .dmCard()
    }
    private func tyre(_ title: String, _ value: Double?) -> some View {
        VStack(spacing: 4) {
            Text(DmFormat.tyre(value)).font(.system(size: 18, weight: .bold)).foregroundColor(DmColor.textPrimary)
            Text(title).font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 10)
        .background(DmColor.surfaceSunken).clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))
    }

    private func refresh() {
        if mqtt.canQuery { mqtt.querySnapshot() }
        if local.running { local.querySnapshot() }
    }
}
