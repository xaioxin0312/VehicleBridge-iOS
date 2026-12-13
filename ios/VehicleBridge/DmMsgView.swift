import SwiftUI

// MARK: - 消息页（1:1 复刻截图 3：蓝牙操作日志 / MQTT推送消息 / 和车发消息 / 最新能耗信息 / 最新补能信息）
@MainActor
struct DmMsgView: View {
    @Environment(\.dm) private var t
    @ObservedObject var mqtt: VehicleViewModel
    @ObservedObject var key: VehicleKeyModel

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Text("消息").font(DmFont.h2(.bold)).foregroundColor(t.textPrimary)
                    Spacer()
                    Button {} label: {
                        HStack(spacing: 4) {
                            Image(systemName: "doc.text").font(.system(size: 12))
                            Text("报表").font(DmFont.caption(.bold))
                        }.foregroundColor(t.accentText)
                    }
                }
                .frame(height: 56).padding(.horizontal, 16)

                ScrollView {
                    VStack(spacing: 10) {
                        categoryCard(icon: "link", title: "蓝牙操作日志",
                                     subtitle: key.events.isEmpty ? "暂无记录" : "\(key.events.count) 条记录")
                        categoryCard(icon: "paperplane", title: "MQTT推送消息",
                                     subtitle: "全部车的推送 · 可选某台车")
                        categoryCard(icon: "bubble.left.and.bubble.right", title: "和车发消息",
                                     subtitle: "暂无新消息 · 车友群")
                        messageBlock(icon: "bolt", title: "最新能耗信息",
                                     caption: "行程结束后自动生成", empty: "暂无能好记录".replacingOccurrences(of: "好", with: "耗"))
                        messageBlock(icon: "battery.100", title: "最新补能信息",
                                     caption: "充电 / 加油完成后自动生成", empty: "暂无补能记录")
                    }
                    .padding(.horizontal, 16).padding(.bottom, 24)
                }
            }
            .background(t.bg).navigationBarHidden(true)
        }
    }

    private func categoryCard(icon: String, title: String, subtitle: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "\(icon)")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(t.accentText)
                .frame(width: 32, height: 32)
                .background(t.accentSoft)
                .clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(DmFont.body(.bold)).foregroundColor(t.textPrimary)
                Text(subtitle).font(DmFont.micro()).foregroundColor(t.textTertiary)
            }
            Spacer()
            Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold))
                .foregroundColor(t.textTertiary)
        }
        .padding(14)
        .background(LinearGradient(colors: [t.cardTop, t.cardBottom], startPoint: .top, endPoint: .bottom))
        .clipShape(RoundedRectangle(cornerRadius: DmRadius.lg))
        .overlay(RoundedRectangle(cornerRadius: DmRadius.lg).strokeBorder(t.border, lineWidth: 0.75))
    }

    private func messageBlock(icon: String, title: String, caption: String, empty: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(t.accentText)
                    .frame(width: 32, height: 32)
                    .background(t.accentSoft)
                    .clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(DmFont.body(.bold)).foregroundColor(t.textPrimary)
                    Text(caption).font(DmFont.micro()).foregroundColor(t.textTertiary)
                }
                Spacer()
            }
            .padding(14)

            Text(empty)
                .font(DmFont.caption()).foregroundColor(t.textTertiary)
                .frame(maxWidth: .infinity).frame(height: 60)
                .background(t.surfaceSunken)
                .clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))
                .padding(.horizontal, 14).padding(.bottom, 14)
        }
        .background(LinearGradient(colors: [t.cardTop, t.cardBottom], startPoint: .top, endPoint: .bottom))
        .clipShape(RoundedRectangle(cornerRadius: DmRadius.lg))
        .overlay(RoundedRectangle(cornerRadius: DmRadius.lg).strokeBorder(t.border, lineWidth: 0.75))
    }
}
