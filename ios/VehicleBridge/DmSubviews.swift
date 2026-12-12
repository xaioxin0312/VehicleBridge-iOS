import SwiftUI

// MARK: - 更多控制（复刻 activity_more_control.xml：空调/车窗/多媒体/自定义 四 tab）
@MainActor
struct DmMoreControlView: View {
    @ObservedObject var mqtt: VehicleViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var tab = 0
    @State private var changed = false

    private let tabs = ["空调", "车窗", "多媒体", "自定义"]

    var body: some View {
        VStack(spacing: 0) {
            DmTopBar(title: "更多控制", onBack: { dismiss() }) {
                AnyView(
                    Button(action: {}) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 18)).foregroundColor(DmColor.textSecondary)
                            .frame(width: 44, height: 44)
                    }
                )
            }
            if changed {
                HStack {
                    Text("⚠ 有改动未生效").font(DmFont.caption()).foregroundColor(DmColor.warning)
                    Spacer()
                    Button("立即生效") { changed = false }
                        .font(DmFont.caption(.bold)).foregroundColor(DmColor.textPrimary)
                }
                .padding(.horizontal, 14).frame(height: 44)
                .dmCard(padding: 0)
                .padding(.horizontal, 16).padding(.bottom, 8)
            }
            // tab 栏
            HStack(spacing: 4) {
                ForEach(Array(tabs.enumerated()), id: \.offset) { idx, name in
                    Button { tab = idx } label: {
                        Text(name)
                            .font(DmFont.caption())
                            .foregroundColor(tab == idx ? DmColor.textPrimary : DmColor.textSecondary)
                            .frame(maxWidth: .infinity).frame(height: 36)
                            .background(tab == idx ? DmColor.surface : Color.clear)
                            .clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))
                    }.buttonStyle(.plain)
                }
            }
            .padding(4).frame(height: 44)
            .background(DmColor.surfaceSunken)
            .clipShape(RoundedRectangle(cornerRadius: DmRadius.md))
            .padding(.horizontal, 16)

            ScrollView {
                Group {
                    switch tab {
                    case 0: acTab
                    case 1: windowTab
                    case 2: mediaTab
                    default: customTab
                    }
                }
                .padding(.top, 12).padding(.horizontal, 16).padding(.bottom, 24)
            }
        }
        .background(DmColor.bg)
        .navigationBarHidden(true)
    }

    private var acTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            controlTile("空调开关", icon: "power", on: { changed = true })
            controlTile("温度调节", icon: "thermometer", on: { changed = true })
            controlTile("风量", icon: "fan", on: { changed = true })
        }
    }
    private var windowTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            controlTile("车窗透气", icon: "rectangle.on.rectangle.angled", on: { changed = true })
            controlTile("天窗", icon: "rectangle.topthird.inset.filled", on: { changed = true })
            controlTile("遮阳帘", icon: "curtains.closed", on: { changed = true })
        }
    }
    private var mediaTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            controlTile("音量", icon: "speaker.wave.2", on: { changed = true })
            controlTile("媒体控制", icon: "play.circle", on: { changed = true })
        }
    }
    private var customTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("自定义控件").font(DmFont.body()).foregroundColor(DmColor.textSecondary)
            Text("在车机端配置自定义按钮后在此显示。").font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
        }.frame(maxWidth: .infinity, alignment: .leading).dmCard()
    }

    private func controlTile(_ title: String, icon: String, on: @escaping () -> Void) -> some View {
        Button(action: on) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 20)).foregroundColor(DmColor.accent)
                    .frame(width: 36, height: 36).background(DmColor.accentSoft).clipShape(Circle())
                Text(title).font(DmFont.body()).foregroundColor(DmColor.textPrimary)
                Spacer()
                Text("›").font(.system(size: 20)).foregroundColor(DmColor.textTertiary)
            }
            .padding(16)
            .dmCard(padding: 0)
        }.buttonStyle(.plain)
    }
}

// MARK: - 数字钥匙（复刻 activity_carkey.xml：扫码授权 + 蓝牙直控）
@MainActor
struct DmCarKeyView: View {
    @ObservedObject var key: VehicleKeyModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            DmTopBar(title: "数字钥匙", onBack: { dismiss() }) {
                AnyView(
                    Button("引擎自检") {}.font(DmFont.caption()).foregroundColor(DmColor.accentText)
                        .frame(height: 40).padding(.horizontal, 10)
                )
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    authCard
                    bleCard
                }
                .padding(.horizontal, 16).padding(.bottom, 24)
            }
        }
        .background(DmColor.bg)
        .navigationBarHidden(true)
    }

    // 扫码授权卡
    private var authCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("扫码授权钥匙").font(.system(size: 16, weight: .bold)).foregroundColor(DmColor.textPrimary)
            Text("生成二维码 → 厂家官方 App 扫码并确认 → 本机轮询授权结果 → 换取真实 dk / keyNo / VIN / 车机 MAC / 协议族。")
                .font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
            Text("未授权").font(DmFont.caption()).foregroundColor(DmColor.textSecondary)
            HStack(spacing: 8) {
                Button("扫码授权") {}.buttonStyle(DmPrimaryButtonStyle(height: 40)).layoutPriority(1.2)
                Button("静默刷新") {}.buttonStyle(DmSecondaryButtonStyle(height: 40))
                Button("清除授权") {}.buttonStyle(DmSecondaryButtonStyle(height: 40))
            }
        }
        .dmCard()
    }

    // 蓝牙直控卡
    private var bleCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("蓝牙直控").font(.system(size: 15, weight: .bold)).foregroundColor(DmColor.textPrimary)
            HStack(spacing: 8) {
                Button("解锁") {}.buttonStyle(DmPrimaryButtonStyle(height: 44))
                Button("上锁") {}.buttonStyle(DmPrimaryButtonStyle(height: 44))
                Button("取状态") {}.buttonStyle(DmSecondaryButtonStyle(height: 44))
            }
            // 状态提示
            Text(key.status).font(DmFont.caption()).foregroundColor(DmColor.textSecondary)
        }
        .dmCard()
    }
}
