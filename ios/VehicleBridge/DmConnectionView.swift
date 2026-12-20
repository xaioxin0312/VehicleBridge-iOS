import SwiftUI

// MARK: - 连接设置
@MainActor
struct DmConnectionView: View {
    @Environment(\.dm) private var t
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var mqtt: VehicleViewModel
    @ObservedObject var local: LocalVehicleModel
    @State private var host = ""
    @State private var vehicleID = ""
    @State private var user = ""
    @State private var password = ""
    @State private var topic = ""
    @State private var clientId = ""
    @State private var certificatePEM = ""
    @State private var showPassword = false
    @State private var showPairing = false
    @State private var showDetails = false
    @State private var showLocal = false

    var body: some View {
        VStack(spacing: 0) {
            DmTopBar(title: "连接设置", onBack: { dismiss() })
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Button("导入车机配对二维码") { showPairing = true }
                        .buttonStyle(DmPrimaryButtonStyle(height: 48))
                    if let pairing = mqtt.pairing {
                        DmCardBox(padding: 14) {
                            VStack(alignment: .leading, spacing: 10) {
                                HeadUnitPairingSummary(pairing: pairing)
                                Button("连接已导入配置") { mqtt.connectPairing() }
                                    .buttonStyle(DmPrimaryButtonStyle(height: 44))
                            }
                        }
                    }
                    Text(mqtt.pairingNote).font(DmFont.micro()).foregroundColor(t.textTertiary)

                    DmSectionHeader(title: "MQTT 配置")
                    field("服务器地址", text: $host, hint: "mqtts://broker.example:8883 或 wss://broker.example/mqtt")
                    Text("手动连接支持可选 PEM 证书（自签/私有 CA 锚点）与自定义 Client ID（留空自动生成）；更多高级传输字段未在此页暴露。")
                        .font(DmFont.micro()).foregroundColor(t.textTertiary)
                    field("车辆 ID", text: $vehicleID, hint: "车机配对配置中的车辆 ID")
                    field("订阅主题", text: $topic, hint: "如 vehiclebridge/车辆ID/state")
                    field("Client ID（可选）", text: $clientId, hint: "留空时自动生成")
                    field("用户名", text: $user, hint: "MQTT 账号用户名")
                    VStack(alignment: .leading, spacing: 4) {
                        Text("密码").font(DmFont.micro()).foregroundColor(t.textTertiary)
                        HStack(spacing: 8) {
                            Group {
                                if showPassword { TextField("MQTT 密码", text: $password) }
                                else { SecureField("MQTT 密码", text: $password) }
                            }
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .font(DmFont.body()).foregroundColor(t.textPrimary)
                            .padding(.horizontal, 12).frame(height: 44)
                            .background(t.surfaceSunken).clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))
                            Button(showPassword ? "隐藏" : "显示") { showPassword.toggle() }
                                .font(DmFont.caption()).foregroundColor(t.textSecondary)
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("SSL 证书（PEM，可选）").font(DmFont.micro()).foregroundColor(t.textTertiary)
                            Spacer()
                            if !certificatePEM.isEmpty {
                                Button("清除") { certificatePEM = "" }
                                    .font(DmFont.micro()).foregroundColor(t.textSecondary)
                            }
                        }
                        TextEditor(text: $certificatePEM)
                            .font(.system(size: 12, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .frame(height: 88)
                            .padding(6)
                            .background(t.surfaceSunken)
                            .clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))
                        Text("粘贴完整 BEGIN/END CERTIFICATE 块（可多张）；留空使用系统信任。")
                            .font(DmFont.micro()).foregroundColor(t.textTertiary)
                    }
                    Button("连接 MQTT") { connectManually() }
                        .buttonStyle(DmPrimaryButtonStyle(height: 48))

                    DmSectionHeader(title: "连接状态")
                    Text(mqtt.status.text).font(DmFont.body())
                        .foregroundColor(mqtt.status == .connected ? t.success : t.textSecondary)
                    if !mqtt.phase.isEmpty {
                        Text(mqtt.phase).font(DmFont.micro()).foregroundColor(t.textTertiary)
                    }
                    if !mqtt.error.isEmpty {
                        Text(mqtt.redacted(mqtt.error)).font(DmFont.caption()).foregroundColor(t.warning)
                            .textSelection(.enabled)
                    }
                    Button("断开 MQTT") { mqtt.mqtt.close() }
                        .buttonStyle(DmSecondaryButtonStyle(height: 44))
                    Button("MQTT 详细信息") { showDetails = true }
                        .buttonStyle(DmSecondaryButtonStyle(height: 44))
                    Button("TCP / UDP 局域网设置") { showLocal = true }
                        .buttonStyle(DmSecondaryButtonStyle(height: 44))
                    Text(local.status).font(DmFont.micro()).foregroundColor(t.textTertiary)
                }.padding(16)
            }
        }
        .background(t.bg).navigationBarHidden(true)
        .onAppear {
            host = mqtt.broker; vehicleID = mqtt.vehicleId
            user = mqtt.username; password = mqtt.password; topic = mqtt.topic
            clientId = mqtt.clientId
            certificatePEM = mqtt.tlsCertificatePEM
        }
        .sheet(isPresented: $showPairing) { HeadUnitPairingView(model: mqtt) }
        .sheet(isPresented: $showDetails) { MQTTView(model: mqtt, onClose: { showDetails = false }) }
        .navigationDestination(isPresented: $showLocal) { LocalVehicleView(model: local, pairing: mqtt.pairing) }
    }

    private func field(_ title: String, text: Binding<String>, hint: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(DmFont.micro()).foregroundColor(t.textTertiary)
            TextField(hint, text: text)
                .font(DmFont.body()).foregroundColor(t.textPrimary)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .padding(.horizontal, 12).frame(height: 44)
                .background(t.surfaceSunken).clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))
        }
    }

    private func connectManually() {
        mqtt.broker = host; mqtt.vehicleId = vehicleID
        mqtt.username = user; mqtt.password = password; mqtt.topic = topic
        mqtt.clientId = clientId
        mqtt.tlsCertificatePEM = certificatePEM
        mqtt.connect()
    }
}
