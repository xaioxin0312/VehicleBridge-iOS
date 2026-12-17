import SwiftUI

// MARK: - ????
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
    @State private var showPassword = false
    @State private var showPairing = false
    @State private var showDetails = false
    @State private var showLocal = false

    var body: some View {
        VStack(spacing: 0) {
            DmTopBar(title: "????", onBack: { dismiss() })
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Button("?????????") { showPairing = true }
                        .buttonStyle(DmPrimaryButtonStyle(height: 48))
                    if let pairing = mqtt.pairing {
                        DmCardBox(padding: 14) {
                            VStack(alignment: .leading, spacing: 10) {
                                HeadUnitPairingSummary(pairing: pairing)
                                Button("????????") { mqtt.connectPairing() }
                                    .buttonStyle(DmPrimaryButtonStyle(height: 44))
                            }
                        }
                    }
                    Text(mqtt.pairingNote).font(DmFont.micro()).foregroundColor(t.textTertiary)

                    DmSectionHeader(title: "????")
                    field("???????", text: $host, hint: "mqtts://??:8883 ? wss://??/mqtt")
                    Text("?? MQTT TLS ??? WebSocket??????????????????????")
                        .font(DmFont.micro()).foregroundColor(t.textTertiary)
                    field("?? ID", text: $vehicleID, hint: "????????? ID ??")
                    field("??????", text: $topic, hint: "???? vehiclebridge/??ID/state")
                    field("???", text: $user, hint: "MQTT ???????")
                    VStack(alignment: .leading, spacing: 4) {
                        Text("??").font(DmFont.micro()).foregroundColor(t.textTertiary)
                        HStack(spacing: 8) {
                            Group {
                                if showPassword { TextField("??????", text: $password) }
                                else { SecureField("??????", text: $password) }
                            }
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .font(DmFont.body()).foregroundColor(t.textPrimary)
                            .padding(.horizontal, 12).frame(height: 44)
                            .background(t.surfaceSunken).clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))
                            Button(showPassword ? "??" : "??") { showPassword.toggle() }
                                .font(DmFont.caption()).foregroundColor(t.textSecondary)
                        }
                    }
                    Button("???????") { connectManually() }
                        .buttonStyle(DmPrimaryButtonStyle(height: 48))

                    DmSectionHeader(title: "????")
                    Text(mqtt.status.text).font(DmFont.body())
                        .foregroundColor(mqtt.status == .connected ? t.success : t.textSecondary)
                    if !mqtt.phase.isEmpty {
                        Text(mqtt.phase).font(DmFont.micro()).foregroundColor(t.textTertiary)
                    }
                    if !mqtt.error.isEmpty {
                        Text(mqtt.redacted(mqtt.error)).font(DmFont.caption()).foregroundColor(t.warning)
                            .textSelection(.enabled)
                    }
                    Button("?? MQTT") { mqtt.mqtt.close() }
                        .buttonStyle(DmSecondaryButtonStyle(height: 44))
                    Button("?????????") { showDetails = true }
                        .buttonStyle(DmSecondaryButtonStyle(height: 44))
                    Button("TCP / UDP ?????") { showLocal = true }
                        .buttonStyle(DmSecondaryButtonStyle(height: 44))
                    Text(local.status).font(DmFont.micro()).foregroundColor(t.textTertiary)
                }.padding(16)
            }
        }
        .background(t.bg).navigationBarHidden(true)
        .onAppear {
            host = mqtt.broker; vehicleID = mqtt.vehicleId
            user = mqtt.username; password = mqtt.password; topic = mqtt.topic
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
        mqtt.connect()
    }
}
