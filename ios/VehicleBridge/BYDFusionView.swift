import SwiftUI

/// Unified entry point for capabilities recovered from BYD 控车 and BYDAuto.
/// The existing VehicleBridge models remain the execution layer so this overlay
/// is buildable without the original proprietary source project.
@MainActor
struct BYDFusionView: View {
    @ObservedObject var mqtt: VehicleViewModel
    @ObservedObject var ble: BLEDiagnosticsManager
    @ObservedObject var key: VehicleKeyModel
    @ObservedObject var local: LocalVehicleModel
    @State private var section = 0

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("功能", selection: $section) {
                    Text("云控/车况").tag(0)
                    Text("蓝牙钥匙").tag(1)
                    Text("局域网").tag(2)
                    Text("能力说明").tag(3)
                }
                .pickerStyle(.segmented)
                .padding()
                Group {
                    switch section {
                    case 0: DmVehicleView(isSelected: true, mqtt: mqtt, local: local, key: key)
                    case 1: DmBleView(key: key, ble: ble, mqtt: mqtt, local: local)
                    case 2: LocalVehicleView(model: local, pairing: mqtt.pairing)
                    default: capabilitySummary
                    }
                }
            }
            .navigationTitle("BYD 控车融合")
        }
    }

    private var capabilitySummary: some View {
        List {
            Section("已接入") {
                Label("BYDAuto 云端登录、车辆列表、车况与远程控制", systemImage: "cloud.fill")
                Label("BYD 控车蓝牙钥匙、RSSI/接近自动化与 GATT 诊断", systemImage: "antenna.radiowaves.left.and.right")
                Label("车机 MQTT/TCP/UDP 车况通道与回执证据", systemImage: "network")
                Label("钥匙材料、Keychain 保存和显式授权流程", systemImage: "key.fill")
            }
            Section("构建状态") {
                Text("此入口使用 vehicle-bridge 的可编译执行层；原两个 IPA 的私有二进制没有被直接重签或拼接。BLE 认证参数继续由真车配对流程提供，不在包内伪造。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
