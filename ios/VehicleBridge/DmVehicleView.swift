import SwiftUI

// MARK: - 车辆页（1:1 复刻截图 1：品牌栏 + 空态添加车辆 + 能量 + 控制 + 局域网 + 远程空调 + 环境 + 胎压）
@MainActor
struct DmVehicleView: View {
    @Environment(\.dm) private var t
    @ObservedObject var mqtt: VehicleViewModel
    @ObservedObject var local: LocalVehicleModel
    @ObservedObject var key: VehicleKeyModel

    @State private var showMoreControl = false
    @State private var showCarKey = false
    @State private var showLamps = false
    @State private var showDetail = false
    @State private var confirmCommand: VehicleKeyCommand?
    @State private var acTemp: Double = 24
    @State private var acDuration = 20

    private var snapshot: DmVehicleSnapshot {
        var merged = DmVehicleSnapshot.empty
        if let s = mqtt.state { merged = DmVehicleSnapshot.from(s) }
        if let s = local.state { merged = merged.merged(with: DmVehicleSnapshot.from(s)) }
        return merged
    }
    private var receivedAt: Date? { mqtt.receivedAt ?? local.receivedAt }
    private var hasData: Bool { snapshot.hasAny }
    private var isExpired: Bool {
        guard let receivedAt else { return true }
        return Date().timeIntervalSince(receivedAt) > 120
    }
    private var channels: [String] {
        var list: [String] = []
        if mqtt.status == .connected { list.append("MQTT") }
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
                    } else {
                        if isExpired { expiredBar }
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
            .confirmationDialog("确认指令", isPresented: .constant(confirmCommand != nil), presenting: confirmCommand) { cmd in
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
            Button { showMoreControl = true } label: {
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
            Text("⚠ 数据已过期").font(DmFont.caption()).foregroundColor(t.warning)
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
                    Text(snapshot.soc.map { String(Int($0.rounded())) } ?? "--")
                        .font(DmFont.display()).foregroundColor(t.textPrimary)
                    Text("%").font(DmFont.caption()).foregroundColor(t.textTertiary)
                    Spacer()
                    Text("续航 \(snapshot.rangeKm.map { String(Int($0.rounded())) + " km" } ?? "-- km")")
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
        Button { if let command { confirmCommand = command } } label: {
            VStack(spacing: 6) {
                ZStack {
                    Circle().fill(t.keyBg).frame(width: 56, height: 56)
                    Image(systemName: icon).font(.system(size: 24))
                        .foregroundColor(command == nil ? t.textDisabled : t.accent)
                }
                Text(title).font(DmFont.micro()).foregroundColor(t.textPrimary)
            }.frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .disabled(command == nil || !key.canControl)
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
                Text("点开启立即运行 \(acDuration) 分钟").font(DmFont.micro()).foregroundColor(t.textTertiary)
                HStack(spacing: 8) {
                    Image(systemName: "snowflake").foregroundColor(t.accent)
                    Text(displayTemp).font(.system(size: 26, weight: .bold)).foregroundColor(t.textPrimary)
                }
                Slider(value: $acTemp, in: 16...30, step: 1).tint(t.accent)
                HStack(spacing: 8) {
                    Image(systemName: "fan").foregroundColor(t.accent)
                    Text(displayWind).font(.system(size: 22, weight: .bold)).foregroundColor(t.textPrimary)
                }
                // 风量格
                HStack(spacing: 6) {
                    ForEach(0..<7, id: \.self) { i in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(i < Int(snapshot.acWindLevel ?? 0) ? t.accent : t.surfaceSunken)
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
                }
                HStack(spacing: 8) {
                    cycleChip("内循环", active: snapshot.acCycleMode == 1)
                    cycleChip("前除霜", active: snapshot.acFrontDefrost == 1)
                    cycleChip("后除霜", active: snapshot.acRearDefrost == 1)
                }
                HStack(spacing: 10) {
                    Text("关闭空调").font(DmFont.body()).foregroundColor(t.textSecondary)
                        .frame(maxWidth: .infinity).frame(height: 44)
                        .background(LinearGradient(colors: [t.btnTop, t.btnBottom], startPoint: .top, endPoint: .bottom))
                        .clipShape(RoundedRectangle(cornerRadius: DmRadius.md))
                        .overlay(RoundedRectangle(cornerRadius: DmRadius.md).strokeBorder(t.border, lineWidth: 0.75))
                    Text("立即开启 · \(acDuration)分").font(DmFont.body(.bold)).foregroundColor(.white)
                        .frame(maxWidth: .infinity).frame(height: 44)
                        .background(LinearGradient(colors: [t.accentTop, t.accentBottom], startPoint: .top, endPoint: .bottom))
                        .clipShape(RoundedRectangle(cornerRadius: DmRadius.md))
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.bottom, 10)
    }
    private var displayTemp: String {
        if let tv = snapshot.acTempRaw, tv > 0 { return "\(Int(tv)) °C" }
        return "\(Int(acTemp)) °C"
    }
    private var displayWind: String {
        if let w = snapshot.acWindLevel, w >= 0 { return "\(Int(w))档" }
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
                    envItem("数据来源", mqtt.state?.source ?? local.state?.source ?? "--")
                }
                Text(lampsSummary).font(DmFont.caption())
                    .foregroundColor(snapshot.lampsAllNormal ? t.success : t.textTertiary)
                Button { showLamps.toggle() } label: {
                    HStack {
                        Text("\(snapshot.lampsKnown ? "5" : "--") 灯\(snapshot.lampsAllNormal ? "正常" : "") · \(showLamps ? "收起" : "展开")")
                            .font(DmFont.caption()).foregroundColor(t.textSecondary)
                        Spacer()
                        Text("自检 --").font(DmFont.micro()).foregroundColor(t.textTertiary)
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
                        detailRow("门锁", snapshot.doorLock.map { $0 == 2 ? "已锁" : "未锁" } ?? "--")
                        detailRow("车窗", windowSummary)
                        detailRow("天窗", snapshot.windowMoon.map { $0 == 0 ? "关闭" : "开启" } ?? "--")
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(.bottom, 10)
    }
    private var lampsSummary: String {
        if snapshot.lampsAllNormal { return "✓ 车况自检通过 · 5 项告警灯全灭" }
        if snapshot.lampsKnown { return "⚠ 存在告警灯点亮，请查看明细" }
        return "告警灯状态尚未上报"
    }
    private func envItem(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(DmFont.micro()).foregroundColor(t.textTertiary)
            Text(value).font(DmFont.body(.bold)).foregroundColor(t.textPrimary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func lampItem(_ name: String, _ value: Int?) -> some View {
        let normal = value == 0
        return VStack(spacing: 4) {
            ZStack {
                Circle().fill(normal ? t.successSoft : t.surfaceSunken).frame(width: 40, height: 40)
                Image(systemName: normal ? "checkmark" : "exclamationmark")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundColor(normal ? t.success : t.textTertiary)
            }
            Text(name).font(DmFont.micro())
                .foregroundColor(normal ? t.success : t.textTertiary)
        }.frame(maxWidth: .infinity)
    }
    private func detailRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).font(DmFont.caption()).foregroundColor(t.textTertiary)
            Spacer()
            Text(value).font(DmFont.caption()).foregroundColor(t.textPrimary)
        }
    }
    private var windowSummary: String {
        let values = [snapshot.windowLf, snapshot.windowRf, snapshot.windowLr, snapshot.windowRr].compactMap { $0 }
        guard !values.isEmpty else { return "--" }
        let open = values.filter { $0 != 0 }.count
        return open == 0 ? "全部关闭" : "\(open) 扇开启"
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

    private func refresh() {
        if mqtt.canQuery { mqtt.querySnapshot() }
        if local.running { local.querySnapshot() }
    }
}
