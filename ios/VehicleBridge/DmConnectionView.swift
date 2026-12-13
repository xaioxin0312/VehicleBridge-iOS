import SwiftUI

// MARK: - 连接设置（1:1 复刻 activity_connection.xml + MQTT/TCP/UDP 开关）
@MainActor
struct DmConnectionView: View {
    @Environment(\.dm) private var t
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var mqtt: VehicleViewModel

    @State private var host = ""
    @State private var port = "1883"
    @State private var user = ""
    @State private var password = ""
    @State private var clientId = ""
    @State private var topicSub = ""
    @State private var topicPub = ""
    @State private var enableSsl = false
    @State private var enableMqtt = true
    @State private var enableCenter = false
    @State private var enableTcp = true
    @State private var enableUdp = true
    @State private var showPassword = false

    var body: some View {
        VStack(spacing: 0) {
            DmTopBar(title: "连接设置", onBack: { dismiss() })
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Button("扫码导入车机配置") {}
                        .buttonStyle(DmPrimaryButtonStyle(height: 48))
                        .padding(.bottom, 6)

                    field("服务器地址", text: $host, hint: "例如 39.108.101.52")
                    field("端口", text: $port, hint: "1883", keyboard: .numberPad)
                    field("用户名", text: $user, hint: "MQTT 用户名")
                    passwordField
                    field("客户端 ID（留空自动生成）", text: $clientId, hint: "例如 DiP=P1763456789012")
                    field("接收信息的主题（填车机端的「接收主题」，两边保持一致）", text: $topicSub, hint: "与车机端接收主题相同")
                    field("发送信息的主题（填车机端的「发送主题」，两边保持一致）", text: $topicPub, hint: "与车机端发送主题相同")

                    sectionLabel("SSL 证书（可选，选择文件或粘贴内容）")
                    HStack {
                        Text("未设置").font(DmFont.body()).foregroundColor(t.textPrimary)
                        Spacer()
                    }
                    .padding(.horizontal, 12).frame(height: 44)
                    .background(t.surfaceSunken)
                    .clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))

                    HStack(spacing: 8) {
                        Button("选择证书文件") {}.buttonStyle(DmSecondaryButtonStyle(height: 40))
                        Button("粘贴证书内容") {}.buttonStyle(DmSecondaryButtonStyle(height: 40))
                        Button("查看证书") {}.buttonStyle(DmSecondaryButtonStyle(height: 40))
                    }

                    toggleRow("启用 SSL", $enableSsl)
                    toggleRow("启用 MQTT 通道", $enableMqtt)
                    toggleRow("切换为中转服务", $enableCenter,
                              subtitle: "同一服务器仅能存在一个中转；开启后主页改为显示接入设备与缓存条数")
                    toggleRow("TCP 接收（车机连本机 5366）", $enableTcp,
                              subtitle: "车机主动连本机：车况 / 空调 / 胎压 / 截图主通道")
                    toggleRow("局域网 UDP 接收（19321）", $enableUdp,
                              subtitle: "车机没连上 TCP 时的广播回落通道")

                    Text(mqtt.status == .connected ? "已连接" : "未连接")
                        .font(DmFont.caption())
                        .foregroundColor(mqtt.status == .connected ? t.success : t.textTertiary)
                        .padding(.top, 12)

                    Button("保存并重连") { save() }
                        .buttonStyle(DmPrimaryButtonStyle(height: 48))
                        .padding(.top, 4)
                    Button("测试连接") { save() }
                        .buttonStyle(DmSecondaryButtonStyle(height: 48))
                }
                .padding(16)
            }
        }
        .background(t.bg)
        .navigationBarHidden(true)
        .onAppear(perform: load)
    }

    private var passwordField: some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionLabel("密码")
            HStack(spacing: 8) {
                Group {
                    if showPassword {
                        TextField("", text: $password)
                    } else {
                        SecureField("", text: $password)
                    }
                }
                .font(DmFont.body()).foregroundColor(t.textPrimary)
                .autocapitalization(.none).disableAutocorrection(true)
                .padding(.horizontal, 12).frame(height: 44)
                .background(t.surfaceSunken)
                .clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))

                Button(showPassword ? "隐藏" : "显示") { showPassword.toggle() }
                    .font(DmFont.micro()).foregroundColor(t.textSecondary)
                    .frame(width: 44, height: 44)
            }
        }
    }

    private func field(_ label: String, text: Binding<String>, hint: String,
                       keyboard: UIKeyboardType = .default) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionLabel(label)
            TextField(hint, text: text)
                .font(DmFont.body()).foregroundColor(t.textPrimary)
                .keyboardType(keyboard)
                .autocapitalization(.none).disableAutocorrection(true)
                .padding(.horizontal, 12).frame(height: 44)
                .background(t.surfaceSunken)
                .clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))
        }
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text).font(DmFont.micro()).foregroundColor(t.textTertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func toggleRow(_ title: String, _ binding: Binding<Bool>, subtitle: String? = nil) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(DmFont.body()).foregroundColor(t.textPrimary)
                if let subtitle {
                    Text(subtitle).font(DmFont.micro()).foregroundColor(t.textTertiary)
                }
            }
            Spacer()
            Toggle("", isOn: binding).labelsHidden().tint(t.accent)
        }
        .frame(minHeight: 56)
    }

    private func load() {
        host = mqtt.broker
        user = mqtt.username
        topicSub = mqtt.topic
    }

    private func save() {
        mqtt.broker = host
        mqtt.username = user
        mqtt.password = password
        mqtt.topic = topicSub
        mqtt.connect()
    }
}
