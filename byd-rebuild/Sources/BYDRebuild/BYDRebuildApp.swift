import SwiftUI

@main
struct BYDRebuildApp: App {
    @StateObject private var model = VehicleViewModel(service: DemoVehicleService())

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environmentObject(model)
                .tint(AppPalette.blue)
                .alert("操作提示", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
                    Button("知道了", role: .cancel) { model.message = nil }
                } message: { Text(model.message ?? "") }
        }
    }
}

enum AppPalette {
    static let blue = Color(red: 0.08, green: 0.39, blue: 0.78)
    static let ink = Color(red: 0.10, green: 0.15, blue: 0.22)
    static let muted = Color(red: 0.43, green: 0.48, blue: 0.55)
    static let canvas = Color(red: 0.95, green: 0.96, blue: 0.98)
    static let card = Color.white
    static let green = Color(red: 0.10, green: 0.62, blue: 0.43)
}

struct RootTabView: View {
    var body: some View {
        TabView {
            DashboardView()
                .tabItem { Label("首页", systemImage: "house.fill") }
            ControlView()
                .tabItem { Label("控车", systemImage: "car.side.fill") }
            VehicleInfoView()
                .tabItem { Label("车况", systemImage: "waveform.path.ecg") }
            AccountView()
                .tabItem { Label("我的", systemImage: "person.crop.circle") }
        }
        .background(AppPalette.canvas)
    }
}

struct DashboardView: View {
    @EnvironmentObject private var model: VehicleViewModel

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    vehicleHeader
                    quickActions
                    checkInCard
                    statusSummary
                }
                .padding(16)
            }
            .background(AppPalette.canvas)
            .navigationTitle("车辆服务")
            .toolbar { ToolbarItem(placement: .topBarTrailing) {
                Button { model.refresh() } label: { Image(systemName: "arrow.clockwise") }
            }}
        }
    }

    private var vehicleHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text(model.vehicle.name).font(.title3.bold())
                    Text(model.vehicle.maskedPlate).font(.subheadline).foregroundStyle(AppPalette.muted)
                }
                Spacer()
                Image(systemName: "chevron.down.circle.fill")
                    .font(.title2).foregroundStyle(AppPalette.blue)
            }
            RoundedRectangle(cornerRadius: 18)
                .fill(LinearGradient(colors: [Color.white, Color(red: 0.88, green: 0.93, blue: 0.98)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(height: 145)
                .overlay {
                    Image(systemName: "car.side.fill")
                        .resizable().scaledToFit().frame(width: 210, height: 95)
                        .foregroundStyle(AppPalette.blue.opacity(0.76))
                }
            HStack {
                Label("续航 \(model.vehicle.rangeKm) km", systemImage: "battery.75")
                Spacer()
                Label("电量 \(model.vehicle.batteryPercent)%", systemImage: "bolt.fill")
            }
            .font(.footnote.weight(.medium)).foregroundStyle(AppPalette.ink)
        }
        .padding(16).background(AppPalette.card, in: RoundedRectangle(cornerRadius: 22))
    }

    private var quickActions: some View {
        HStack(spacing: 10) {
            QuickAction(title: "解锁", icon: "lock.open") { model.perform(.unlock) }
            QuickAction(title: "上锁", icon: "lock.fill") { model.perform(.lock) }
            QuickAction(title: "空调", icon: "fanblades.fill") { model.perform(.climate) }
            QuickAction(title: "寻车", icon: "speaker.wave.2.fill") { model.perform(.findVehicle) }
        }
    }

    private var checkInCard: some View {
        HStack(spacing: 14) {
            Image(systemName: "calendar.badge.checkmark").font(.title2).foregroundStyle(AppPalette.blue)
            VStack(alignment: .leading, spacing: 4) {
                Text("每日签到").font(.headline)
                Text("签到与积分数据接入后显示").font(.caption).foregroundStyle(AppPalette.muted)
            }
            Spacer()
            Button("签到") { model.message = "演示界面：签到服务尚未接入" }
                .buttonStyle(.borderedProminent)
        }
        .padding(16).background(AppPalette.card, in: RoundedRectangle(cornerRadius: 18))
    }

    private var statusSummary: some View {
        HStack(spacing: 12) {
            MetricCard(title: "平均能耗", value: "--", unit: "kWh/100km", icon: "bolt")
            MetricCard(title: "今日行程", value: "--", unit: "km", icon: "point.topleft.down.to.point.bottomright.curvepath")
        }
    }
}

struct ControlView: View {
    @EnvironmentObject private var model: VehicleViewModel
    @State private var temperature = 24.0

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    HStack {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("远程控车").font(.title2.bold())
                            Text("\(model.vehicle.name) · \(model.vehicle.status)").font(.subheadline).foregroundStyle(AppPalette.muted)
                        }
                        Spacer()
                        Image(systemName: "car.side.rear.open.fill").font(.largeTitle).foregroundStyle(AppPalette.blue)
                    }
                    .padding(18).background(.white, in: RoundedRectangle(cornerRadius: 20))

                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                        ControlTile(title: "车门解锁", icon: "lock.open", tint: AppPalette.blue) { model.perform(.unlock) }
                        ControlTile(title: "车门上锁", icon: "lock.fill", tint: AppPalette.ink) { model.perform(.lock) }
                        ControlTile(title: "座椅通风", icon: "wind", tint: AppPalette.blue) { model.perform(.ventilate) }
                        ControlTile(title: "车窗", icon: "rectangle.inset.filled", tint: AppPalette.blue) { model.perform(.windows) }
                    }
                    VStack(alignment: .leading, spacing: 14) {
                        HStack { Label("空调", systemImage: "fanblades.fill").font(.headline); Spacer(); Text("\(Int(temperature))°").font(.title2.bold()).foregroundStyle(AppPalette.blue) }
                        Slider(value: $temperature, in: 16...30, step: 1)
                        Button { model.perform(.climate, temperature: Int(temperature)) } label: {
                            Label("启动空调", systemImage: "power").frame(maxWidth: .infinity)
                        }.buttonStyle(.borderedProminent)
                    }
                    .padding(18).background(.white, in: RoundedRectangle(cornerRadius: 20))
                    Label("当前为界面演示模式，按钮不会向车辆发送指令。", systemImage: "info.circle")
                        .font(.caption).foregroundStyle(AppPalette.muted).frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(16)
            }
            .background(AppPalette.canvas)
            .navigationTitle("控车")
        }
    }
}

struct VehicleInfoView: View {
    @EnvironmentObject private var model: VehicleViewModel
    var body: some View {
        NavigationStack {
            List {
                Section("车辆状态") {
                    LabeledContent("车辆", value: model.vehicle.name)
                    LabeledContent("续航", value: "\(model.vehicle.rangeKm) km")
                    LabeledContent("电量", value: "\(model.vehicle.batteryPercent)%")
                    LabeledContent("车门", value: "数据接入后显示")
                }
                Section("能耗与足迹") {
                    Label("能耗趋势", systemImage: "chart.xyaxis.line")
                    Label("行驶记录", systemImage: "map")
                    Label("车辆定位", systemImage: "location")
                }
            }
            .navigationTitle("车况")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("刷新") { model.refresh() } } }
        }
    }
}

struct AccountView: View {
    var body: some View {
        NavigationStack {
            List {
                Section { Label("车辆与账号", systemImage: "person.crop.circle"); Label("签到与积分", systemImage: "gift") }
                Section("设置") { Label("通知", systemImage: "bell"); Label("关于", systemImage: "info.circle") }
                Section { Text("BYDUI 参考重建 · 独立演示工程").font(.footnote).foregroundStyle(AppPalette.muted) }
            }.navigationTitle("我的")
        }
    }
}

struct QuickAction: View {
    let title: String
    let icon: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(spacing: 8) { Image(systemName: icon).font(.title3); Text(title).font(.caption.weight(.medium)) }
                .frame(maxWidth: .infinity).frame(height: 72)
                .foregroundStyle(AppPalette.blue).background(.white, in: RoundedRectangle(cornerRadius: 16))
        }.buttonStyle(.plain)
    }
}

struct ControlTile: View {
    let title: String
    let icon: String
    let tint: Color
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 16) {
                Image(systemName: icon).font(.title2).foregroundStyle(tint)
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(AppPalette.ink)
            }
            .frame(maxWidth: .infinity, minHeight: 98, alignment: .leading).padding(16)
            .background(.white, in: RoundedRectangle(cornerRadius: 18))
        }.buttonStyle(.plain)
    }
}

struct MetricCard: View {
    let title: String
    let value: String
    let unit: String
    let icon: String
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon).font(.caption).foregroundStyle(AppPalette.muted)
            HStack(alignment: .firstTextBaseline, spacing: 4) { Text(value).font(.title2.bold()); Text(unit).font(.caption).foregroundStyle(AppPalette.muted) }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(15)
        .background(.white, in: RoundedRectangle(cornerRadius: 18))
    }
}
