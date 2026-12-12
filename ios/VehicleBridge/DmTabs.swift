import SwiftUI

// MARK: - 蓝牙页（复刻 fragment_ble.xml 动态容器：数字钥匙入口 + 蓝牙状态）
@MainActor
struct DmBleView: View {
    @ObservedObject var key: VehicleKeyModel
    @ObservedObject var ble: BLEDiagnosticsManager
    @State private var showCarKey = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    // 数字钥匙入口卡
                    NavigationLink { DmCarKeyView(key: key) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "key.fill").font(.system(size: 24)).foregroundColor(DmColor.accent)
                                .frame(width: 48, height: 48).background(DmColor.accentSoft).clipShape(Circle())
                            VStack(alignment: .leading, spacing: 2) {
                                Text("数字钥匙").font(DmFont.h3(.bold)).foregroundColor(DmColor.textPrimary)
                                Text(key.authenticated ? "已认证" : "未认证").font(DmFont.micro()).foregroundColor(DmColor.textSecondary)
                            }
                            Spacer()
                            Text("›").font(.system(size: 20)).foregroundColor(DmColor.textTertiary)
                        }
                        .padding(16).dmCard(padding: 0)
                    }.buttonStyle(.plain)

                    // 蓝牙状态卡
                    VStack(alignment: .leading, spacing: 10) {
                        Text("蓝牙连接").font(DmFont.h3(.bold)).foregroundColor(DmColor.textPrimary)
                        HStack {
                            Label(key.authenticated ? "已连接" : "未连接", systemImage: key.authenticated ? "checkmark.circle.fill" : "circle")
                                .font(DmFont.caption()).foregroundColor(key.authenticated ? DmColor.success : DmColor.textSecondary)
                            Spacer()
                            if let rssi = key.signalRSSI { Text("\(rssi) dBm").font(DmFont.caption()).foregroundColor(DmColor.textTertiary) }
                        }
                        Text(key.status).font(DmFont.caption()).foregroundColor(DmColor.textSecondary)
                    }
                    .dmCard()

                    // 高级只读诊断入口
                    NavigationLink {
                        BLEDiagnosticsView(model: ble, onClose: {})
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "antenna.radiowaves.left.and.right")
                                .font(.system(size: 20)).foregroundColor(DmColor.accent)
                                .frame(width: 36, height: 36).background(DmColor.accentSoft).clipShape(Circle())
                            VStack(alignment: .leading, spacing: 2) {
                                Text("高级只读诊断").font(DmFont.body(.bold)).foregroundColor(DmColor.textPrimary)
                                Text("GATT 结构与 JSON 导出").font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
                            }
                            Spacer()
                            Text("›").font(.system(size: 20)).foregroundColor(DmColor.textTertiary)
                        }
                        .padding(16).dmCard(padding: 0)
                    }.buttonStyle(.plain)
                }
                .padding(.horizontal, 16).padding(.bottom, 24)
            }
            .background(DmColor.bg)
            .navigationBarHidden(true)
            .navigationDestination(isPresented: $showCarKey) { DmCarKeyView(key: key) }
        }
    }
}

// MARK: - 消息页（复刻 fragment_msg.xml：标题 + 报表入口 + 消息列表）
@MainActor
struct DmMsgView: View {
    @ObservedObject var mqtt: VehicleViewModel

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Text("消息").font(DmFont.h2(.bold)).foregroundColor(DmColor.textPrimary)
                    Spacer()
                    Button("⬚ 报表") {}.font(DmFont.caption(.bold)).foregroundColor(DmColor.accentText)
                        .frame(height: 44).padding(.horizontal, 8)
                }
                .frame(height: 56).padding(.horizontal, 16)
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if mqtt.acceptedCount == 0 {
                            VStack(spacing: 12) {
                                Image(systemName: "message").font(.system(size: 48)).foregroundColor(DmColor.textDisabled).opacity(0.6)
                                Text("暂无消息").font(DmFont.body()).foregroundColor(DmColor.textSecondary)
                            }.frame(maxWidth: .infinity).padding(.vertical, 80)
                        } else {
                            Text("收到有效消息 \(mqtt.acceptedCount) 条").font(DmFont.caption()).foregroundColor(DmColor.textTertiary)
                        }
                    }
                    .padding(.horizontal, 16).padding(.bottom, 24)
                }
            }
            .background(DmColor.bg)
            .navigationBarHidden(true)
        }
    }
}
