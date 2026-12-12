import SwiftUI

// MARK: - 车辆页（1:1 复刻 fragment_vehicle.xml）
// 顶部品牌栏 + 状态 chips + 能量卡 + 车辆控制 + 局域网入口 + 远程空调 + 环境健康 + 四轮胎压
@MainActor
struct DmVehicleView: View {
    @ObservedObject var mqtt: VehicleViewModel
    @ObservedObject var local: LocalVehicleModel
    @ObservedObject var key: VehicleKeyModel

    @State private var showMoreControl = false
    @State private var showCarKey = false
    @State private var showDetail = false
    @State private var showLamps = false
    @State private var expired = true
    @State private var acOn = false
    @State private var acTemp: Double = 24
    @State private var acWind = 3
    @State private var acDuration = 20
    @State private var acCycle = true

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    if expired { statusBar }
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
            .navigationDestination(isPresented: $showMoreControl) {
                DmMoreControlView(mqtt: mqtt)
            }
            .navigationDestination(isPresented: $showCarKey) {
                DmCarKeyView(key: key)
            }
        }
    }

    // 顶部品牌栏：迪联管家 + MQTT/TCP/局域网 chips + HUD
    private var header: some View {
        HStack(spacing: 0) {
            Text("迪联管家")
                .font(DmFont.h3(.bold))
                .foregroundColor(DmColor.textPrimary)
                .lineLimit(1)
            HStack(spacing: 5) {
                DmChip(text: "MQTT")
                DmChip(text: "TCP")
                DmChip(text: "局域网")
            }.padding(.leading, 8)
            Spacer()
            Text("HUD")
                .font(DmFont.micro(.bold))
                .foregroundColor(DmColor.textPrimary)
                .padding(.horizontal, 10)
                .frame(height: 28)
                .background(LinearGradient(colors: [DmColor.btnTop, DmColor.btnBottom], startPoint: .top, endPoint: .bottom))
                .clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))
                .overlay(RoundedRectangle(cornerRadius: DmRadius.sm).strokeBorder(DmColor.border, lineWidth: 0.75))
        }
        .frame(height: 56)
    }

    // 数据过期条
    private var statusBar: some View {
        HStack {
            Text("⚠ 数据已过期")
                .font(DmFont.caption())
                .foregroundColor(DmColor.warning)
            Spacer()
            Button("去刷新") { expired = false }
                .font(DmFont.caption(.bold))
                .foregroundColor(DmColor.textPrimary)
        }
        .padding(DmSpace.s3)
        .dmCard(padding: 0)
        .padding(.bottom, DmSpace.s2)
    }

    // 能量卡（占位，后续接真实 SOC/续航）
    private var energyCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("能量").font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
                Spacer()
                Text("--").font(DmFont.caption()).foregroundColor(DmColor.textTertiary)
            }
            HStack(alignment: .lastTextBaseline, spacing: 4) {
                Text("--").font(DmFont.display()).foregroundColor(DmColor.textPrimary)
                Text("%").font(DmFont.caption()).foregroundColor(DmColor.textTertiary)
                Spacer()
                Text("续航 -- km").font(DmFont.caption()).foregroundColor(DmColor.textTertiary)
            }
        }
        .dmCard()
        .padding(.bottom, DmSpace.s3)
    }

    // 车辆控制卡：控制面板 + 蓝牙优先 chip + 更多控制
    private var controlCard: some View {
        VStack(alignment: .leading, spacing: DmSpace.s3) {
            HStack {
                Text("车辆控制").font(DmFont.h3(.bold)).foregroundColor(DmColor.textPrimary)
                Spacer()
                DmChip(text: "蓝牙优先 ▾", fg: DmColor.accentText, bg: DmColor.accentSoft, height: 30)
            }
            controlPad
            Button { showMoreControl = true } label: {
                Text("更多控制 ›")
                    .font(DmFont.caption())
                    .foregroundColor(DmColor.textPrimary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
                    .background(LinearGradient(colors: [DmColor.btnTop, DmColor.btnBottom], startPoint: .top, endPoint: .bottom))
                    .clipShape(RoundedRectangle(cornerRadius: DmRadius.md))
                    .overlay(RoundedRectangle(cornerRadius: DmRadius.md).strokeBorder(DmColor.border, lineWidth: 0.75))
            }.buttonStyle(.plain)
        }
        .dmCard()
        .padding(.bottom, DmSpace.s3)
    }

    // 控制面板：解锁/上锁/车窗/尾箱 四个主按钮
    private var controlPad: some View {
        HStack(spacing: DmSpace.s3) {
            controlButton("解锁", icon: "lock.open.fill")
            controlButton("上锁", icon: "lock.fill")
            controlButton("车窗", icon: "rectangle.on.rectangle")
            controlButton("尾箱", icon: "car.side.fill")
        }
    }
    private func controlButton(_ title: String, icon: String) -> some View {
        VStack(spacing: 6) {
            ZStack {
                Circle().fill(DmColor.keyBg).frame(width: 56, height: 56)
                Image(systemName: icon).font(.system(size: 24)).foregroundColor(DmColor.accent)
            }
            Text(title).font(DmFont.micro()).foregroundColor(DmColor.textPrimary)
        }
        .frame(maxWidth: .infinity)
    }

    // 局域网控车入口
    private var lanControlCard: some View {
        NavigationLink {
            LocalVehicleView(model: local, pairing: mqtt.pairing)
        } label: {
            HStack(spacing: DmSpace.s3) {
                Text("控")
                    .font(DmFont.caption(.bold))
                    .foregroundColor(DmColor.accentText)
                    .frame(width: 36, height: 36)
                    .background(DmColor.accentSoft)
                    .clipShape(Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text("车辆控制").font(DmFont.body(.bold)).foregroundColor(DmColor.textPrimary)
                    Text("局域网 / MQTT 控车入口").font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
                }
                Spacer()
                Text("›").font(.system(size: 22)).foregroundColor(DmColor.textTertiary)
            }
            .frame(height: 56)
            .dmCard(padding: DmSpace.s4)
        }
        .buttonStyle(.plain)
        .padding(.bottom, DmSpace.s3)
    }

    // 远程空调卡
    private var acCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("远程空调").font(DmFont.h3(.bold)).foregroundColor(DmColor.textPrimary)
                Spacer()
                Text(acOn ? "运行中" : "已关闭").font(DmFont.micro()).foregroundColor(DmColor.textSecondary)
            }
            Text("点开启立即运行 \(acDuration) 分钟").font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
            HStack(spacing: 8) {
                Image(systemName: "snowflake").foregroundColor(DmColor.accent)
                Text("\(Int(acTemp)) °C").font(.system(size: 24, weight: .bold)).foregroundColor(DmColor.textPrimary)
            }
            Slider(value: $acTemp, in: 16...30, step: 1).tint(DmColor.accent)
            HStack(spacing: 8) {
                Image(systemName: "fan").foregroundColor(DmColor.accent)
                Text("\(acWind)档").font(.system(size: 20, weight: .bold)).foregroundColor(DmColor.textPrimary)
            }
            HStack(spacing: 8) {
                ForEach([10, 15, 20, 25], id: \.self) { d in
                    Button("\(d)分") { acDuration = d }
                        .font(DmFont.caption())
                        .foregroundColor(acDuration == d ? DmColor.textPrimary : DmColor.textSecondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 26)
                        .background(acDuration == d ? DmColor.accentSoft : DmColor.surfaceSunken)
                        .clipShape(Capsule())
                }
            }
            HStack(spacing: 8) {
                cycleButton("内循环", active: acCycle) { acCycle = true }
                cycleButton("前除霜", active: false) {}
                cycleButton("后除霜", active: false) {}
            }
            HStack(spacing: 10) {
                Button("关闭空调") { acOn = false }
                    .font(DmFont.body())
                    .foregroundColor(DmColor.textPrimary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(LinearGradient(colors: [DmColor.btnTop, DmColor.btnBottom], startPoint: .top, endPoint: .bottom))
                    .clipShape(RoundedRectangle(cornerRadius: DmRadius.md))
                    .overlay(RoundedRectangle(cornerRadius: DmRadius.md).strokeBorder(DmColor.border, lineWidth: 0.75))
                Button("立即开启 · \(acDuration)分") { acOn = true }
                    .font(DmFont.body(.bold))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(LinearGradient(colors: [DmColor.accentTop, DmColor.accentBottom], startPoint: .top, endPoint: .bottom))
                    .clipShape(RoundedRectangle(cornerRadius: DmRadius.md))
                    .layoutPriority(1.3)
            }
        }
        .dmCard()
        .padding(.bottom, DmSpace.s3)
    }
    private func cycleButton(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(DmFont.caption())
                .foregroundColor(active ? DmColor.accentText : DmColor.textSecondary)
                .frame(maxWidth: .infinity)
                .frame(height: 26)
                .background(active ? DmColor.accentSoft : DmColor.surfaceSunken)
                .clipShape(Capsule())
        }.buttonStyle(.plain)
    }

    // 环境与健康卡
    private var envCard: some View {
        VStack(alignment: .leading, spacing: DmSpace.s3) {
            HStack {
                Text("环境与健康").font(DmFont.h3(.bold)).foregroundColor(DmColor.textPrimary)
                Spacer()
                Text("数据 --").font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
            }
            // 环境指标网格（占位）
            HStack {
                envItem("车内温度", "24 °C")
                envItem("车外温度", "22 °C")
                envItem("PM2.5", "--")
            }
            Text("✓ 车况自检通过 · 5 项告警灯全灭")
                .font(DmFont.caption()).foregroundColor(DmColor.success)
            Button { showLamps.toggle() } label: {
                HStack {
                    Text("5 灯正常 · \(showLamps ? "收起" : "展开")").font(DmFont.caption()).foregroundColor(DmColor.textSecondary)
                    Spacer()
                    Text("自检 --").font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
                }.frame(height: 40)
            }.buttonStyle(.plain)
            if showLamps {
                HStack(spacing: DmSpace.s3) {
                    ForEach(["ABS", "EPS", "ESP", "SRS", "SVS"], id: \.self) { lamp in
                        VStack(spacing: 4) {
                            Circle().fill(DmColor.successSoft).frame(width: 40, height: 40)
                            Text(lamp).font(DmFont.micro()).foregroundColor(DmColor.success)
                        }.frame(maxWidth: .infinity)
                    }
                }
            }
            Button { showDetail.toggle() } label: {
                Text("车况详情 ›").font(DmFont.caption()).foregroundColor(DmColor.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading).frame(height: 40)
            }.buttonStyle(.plain)
        }
        .dmCard()
        .padding(.bottom, DmSpace.s3)
    }
    private func envItem(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
            Text(value).font(DmFont.body(.bold)).foregroundColor(DmColor.textPrimary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    // 四轮胎压卡
    private var tyreCard: some View {
        VStack(alignment: .leading, spacing: DmSpace.s3) {
            HStack {
                Text("四轮胎压").font(DmFont.h3(.bold)).foregroundColor(DmColor.textPrimary)
                Spacer()
                Text("单位 kPa").font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
            }
            HStack(spacing: DmSpace.s3) {
                ForEach(["左前", "右前", "左后", "右后"], id: \.self) { pos in
                    VStack(spacing: 4) {
                        Text("--").font(.system(size: 18, weight: .bold)).foregroundColor(DmColor.textPrimary)
                        Text(pos).font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
                    }.frame(maxWidth: .infinity).padding(.vertical, 10)
                     .background(DmColor.surfaceSunken).clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))
                }
            }
        }
        .dmCard()
    }
}
