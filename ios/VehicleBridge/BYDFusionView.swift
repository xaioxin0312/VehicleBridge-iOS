import SwiftUI

/// Screenshot-aligned BYD 控车首页。数据仍来自现有 MQTT/云控解析层，控制详情通过“更多控制”进入原执行页。
@MainActor
struct BYDFusionView: View {
    @ObservedObject var mqtt: VehicleViewModel
    @ObservedObject var ble: BLEDiagnosticsManager
    @ObservedObject var key: VehicleKeyModel
    @ObservedObject var local: LocalVehicleModel
    @State private var showAdvanced = false
    @State private var showBle = false
    @State private var showLocal = false

    private var snapshot: DmVehicleSnapshot { mqtt.state.map(DmVehicleSnapshot.from) ?? .empty }
    private var vehicleName: String { mqtt.pairing?.vehicleId ?? "宋 PLUS DM-i" }
    private var totalRange: Int? {
        let a = snapshot.rangeKm ?? 0, b = snapshot.fuelRangeKm ?? 0
        guard a > 0 || b > 0 else { return nil }
        return Int(a + b)
    }
    private var freshness: String {
        guard let date = mqtt.receivedAt else { return "等待车况" }
        let seconds = max(0, Int(Date().timeIntervalSince(date)))
        return seconds < 60 ? "刚刚更新" : "\(seconds / 60)分钟前更新"
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 18) {
                        header
                        energyPanel
                        statusLine
                        carHero
                        controlGrid
                        lowerCards
                        Button("进入完整云控与车况") { showAdvanced = true }
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity).padding(.vertical, 15)
                            .background(Color.blue.opacity(0.85), in: RoundedRectangle(cornerRadius: 16))
                    }
                    .padding(.horizontal, 16).padding(.bottom, 28)
                }
            }
            .navigationBarHidden(true)
            .preferredColorScheme(.dark)
            .sheet(isPresented: $showAdvanced) { DmVehicleView(mqtt: mqtt, local: local, key: key) }
            .sheet(isPresented: $showBle) { DmBleView(key: key, ble: ble, mqtt: mqtt, local: local) }
            .sheet(isPresented: $showLocal) { LocalVehicleView(model: local, pairing: mqtt.pairing) }
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(vehicleName).font(.system(size: 28, weight: .bold))
                Text(mqtt.state == nil ? "未连接车辆" : "车辆在线")
                    .font(.system(size: 13)).foregroundStyle(mqtt.state == nil ? .gray : .green)
            }
            Spacer()
            headerIcon("paintpalette.fill") { }
            headerIcon("arrow.clockwise") { mqtt.querySnapshot() }
            headerIcon("thermometer.medium") { showAdvanced = true }
            headerIcon("person.crop.circle") { showAdvanced = true }
        }
        .foregroundStyle(.white).padding(.top, 8)
    }

    private func headerIcon(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 18, weight: .semibold))
                .frame(width: 45, height: 45).background(Color(white: 0.09), in: Circle())
        }
    }

    private var energyPanel: some View {
        HStack(alignment: .center, spacing: 18) {
            VStack(alignment: .leading, spacing: 0) {
                Text(totalRange.map(String.init) ?? "--").font(.system(size: 68, weight: .bold, design: .rounded))
                Text("km").font(.system(size: 26, weight: .medium)).foregroundStyle(.gray)
                Text("综合续航").font(.system(size: 15)).foregroundStyle(.gray).padding(.top, 2)
            }
            VStack(spacing: 16) {
                energyRow(icon: "battery.100percent", value: snapshot.soc, range: snapshot.rangeKm, color: .green)
                energyRow(icon: "fuelpump.fill", value: snapshot.fuelPct, range: snapshot.fuelRangeKm, color: .cyan)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 5)
    }

    private func energyRow(icon: String, value: Double?, range: Double?, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: icon).foregroundStyle(color).font(.system(size: 22))
                Text(value.map { "\(Int($0))%" } ?? "--").font(.system(size: 24, weight: .semibold))
                Text(range.map { "\(Int($0))km" } ?? "--").foregroundStyle(.gray).font(.system(size: 18))
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color(white: 0.15))
                    Capsule().fill(color).frame(width: proxy.size.width * min(max((value ?? 0) / 100, 0), 1))
                }
            }.frame(height: 9)
        }
    }

    private var statusLine: some View {
        HStack(spacing: 10) {
            Text(snapshot.engineOn == true ? "已启动" : "已熄火").foregroundStyle(.white)
            pill(snapshot.locked == true ? "已落锁" : "未锁定", color: snapshot.locked == true ? .green : .orange)
            pill(snapshot.insideTempC.map { "车内 \(Int($0))°C" } ?? "车内 --°C", color: .gray)
            pill(freshness, color: .gray)
        }.font(.system(size: 14)).lineLimit(1)
    }

    private func pill(_ text: String, color: Color) -> some View {
        HStack(spacing: 5) { Circle().fill(color).frame(width: 7, height: 7); Text(text) }
            .padding(.horizontal, 12).padding(.vertical, 9).background(Color(white: 0.1), in: Capsule())
    }

    private var carHero: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: [Color(red: 0.02, green: 0.12, blue: 0.24), Color(red: 0.01, green: 0.02, blue: 0.07)], startPoint: .top, endPoint: .bottom)
            Image(systemName: "car.side.fill").font(.system(size: 145)).foregroundStyle(.white.opacity(0.82))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            Text("BYD 车辆状态").font(.system(size: 13, weight: .medium)).foregroundStyle(.white.opacity(0.7)).padding(14)
        }
        .frame(height: 220).clipShape(RoundedRectangle(cornerRadius: 22))
    }

    private var controlGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
            controlTile("解锁车门", "lock.open.fill") { showAdvanced = true }
            controlTile("车窗控制", "rectangle.on.rectangle") { showAdvanced = true }
            controlTile("闪灯寻车", "lightbulb.max.fill") { showAdvanced = true }
            controlTile("开启后备箱", "car.rear") { showAdvanced = true }
        }
    }

    private func controlTile(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 10) { Image(systemName: icon).font(.system(size: 25)); Text(title).font(.system(size: 13, weight: .medium)) }
                .foregroundStyle(.white).frame(maxWidth: .infinity).frame(height: 96)
                .background(Color(white: 0.085), in: RoundedRectangle(cornerRadius: 18))
        }
    }

    private var lowerCards: some View {
        HStack(spacing: 12) {
            Button { showAdvanced = true } label: {
                VStack(alignment: .leading, spacing: 10) {
                    HStack { Image(systemName: "fan.fill").foregroundStyle(.cyan); Text("远程空调").font(.headline); Spacer() }
                    Text("24°C").font(.system(size: 31, weight: .bold)); Text("点击进入空调控制").font(.caption).foregroundStyle(.gray)
                }.foregroundStyle(.white).frame(maxWidth: .infinity, alignment: .leading).padding(16).background(Color(white: 0.085), in: RoundedRectangle(cornerRadius: 18))
            }
            Button { showBle = true } label: {
                VStack(alignment: .leading, spacing: 10) {
                    HStack { Image(systemName: "antenna.radiowaves.left.and.right").foregroundStyle(.green); Text("蓝牙钥匙").font(.headline); Spacer() }
                    Text(key.scanning ? "扫描中" : "未扫描").font(.system(size: 24, weight: .bold)); Text("走近解锁 / 离开落锁").font(.caption).foregroundStyle(.gray)
                }.foregroundStyle(.white).frame(maxWidth: .infinity, alignment: .leading).padding(16).background(Color(white: 0.085), in: RoundedRectangle(cornerRadius: 18))
            }
        }
    }
}
