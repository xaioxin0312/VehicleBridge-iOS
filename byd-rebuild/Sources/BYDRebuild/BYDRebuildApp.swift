import SwiftUI
import UIKit

@main
struct BYDRebuildApp: App {
    @StateObject private var model = VehicleViewModel(service: DemoVehicleService())

    var body: some Scene {
        WindowGroup {
            DashboardView()
                .environmentObject(model)
                .preferredColorScheme(.dark)
                .tint(AppPalette.blue)
                .alert("操作提示", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
                    Button("知道了", role: .cancel) { model.message = nil }
                } message: { Text(model.message ?? "") }
        }
    }
}

enum AppPalette {
    static let background = Color(hex: 0x090A0E)
    static let card = Color(hex: 0x15171F)
    static let cardRaised = Color(hex: 0x1A1D27)
    static let stroke = Color(hex: 0x282B37)
    static let text = Color(hex: 0xF5F6FA)
    static let muted = Color(hex: 0x858A99)
    static let blue = Color(hex: 0x3478F6)
    static let green = Color(hex: 0x34B779)
    static let orange = Color(hex: 0xF5A623)
}

private extension Color {
    init(hex: UInt) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xff) / 255, green: Double((hex >> 8) & 0xff) / 255, blue: Double(hex & 0xff) / 255, opacity: 1)
    }
}

enum AppPage: Hashable { case tire, themes, account, signIn, control }

struct DashboardView: View {
    @EnvironmentObject private var model: VehicleViewModel
    @State private var path: [AppPage] = []

    var body: some View {
        NavigationStack(path: $path) {
            HomeDashboard(path: $path)
                .navigationBarHidden(true)
                .navigationDestination(for: AppPage.self) { page in
                    switch page {
                    case .tire: TireDoorView()
                    case .themes: ThemePickerView()
                    case .account: AccountConfigView()
                    case .signIn: SignInView()
                    case .control: ControlView()
                    }
                }
        }
        .background(AppPalette.background.ignoresSafeArea())
    }
}

struct HomeDashboard: View {
    @EnvironmentObject private var model: VehicleViewModel
    @Binding var path: [AppPage]
    @State private var climateOn = true
    @State private var temperature = 24

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 18) {
                header
                rangePanel
                vehicleHero
                quickActions
                climateAndMap
                statusTiles
                energyRow
                Color.clear.frame(height: 4)
            }
            .padding(.horizontal, 24)
            .padding(.top, 10)
            .padding(.bottom, 8)
        }
        .background(AppPalette.background)
        .safeAreaInset(edge: .bottom, spacing: 0) { bottomDock }
    }

    private var header: some View {
        VStack(spacing: 23) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("周一  20:46:19").font(.system(size: 15, weight: .semibold, design: .rounded))
                    Text("12/21  ·  冬月十三").font(.system(size: 12, weight: .medium)).foregroundStyle(AppPalette.muted)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 0) {
                    Text("0.0K/s").font(.system(size: 14, weight: .semibold, design: .rounded))
                    Label("76%", systemImage: "wifi").font(.system(size: 13, weight: .bold)).foregroundStyle(AppPalette.green)
                    Text("-2.61A  33.8°").font(.system(size: 10, weight: .medium)).foregroundStyle(AppPalette.muted)
                }
            }
            HStack(spacing: 12) {
                Text("汉 DM-i")
                    .font(.system(size: 29, weight: .semibold))
                    .foregroundStyle(AppPalette.text)
                Spacer()
                RoundIconButton(symbol: "paintpalette", action: { path.append(.themes) })
                RoundIconButton(symbol: "arrow.clockwise", action: { model.refresh() })
                RoundIconButton(symbol: "gauge.with.dots.needle.67percent", action: { path.append(.tire) })
                RoundIconButton(symbol: "person.crop.circle", action: { path.append(.account) })
            }
        }
    }

    private var rangePanel: some View {
        HStack(alignment: .center, spacing: 18) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("892").font(.system(size: 58, weight: .bold, design: .rounded)).tracking(-2)
                    Text("km").font(.system(size: 22, weight: .medium)).foregroundStyle(AppPalette.muted)
                }
                Text("综合续航").font(.system(size: 16)).foregroundStyle(AppPalette.muted)
            }
            VStack(alignment: .leading, spacing: 11) {
                RangeMeter(icon: "battery.75", value: "88%", detail: "106km", progress: 0.88, tint: AppPalette.green)
                RangeMeter(icon: "fuelpump.fill", value: "46%", detail: "786km", progress: 0.46, tint: Color(hex: 0x40B9EC))
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.top, 3)
    }

    private var vehicleHero: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 9) {
                Text("已熄火").foregroundStyle(AppPalette.muted)
                StatusPill(text: "已落锁", dot: AppPalette.green)
                StatusPill(text: "车内 22°C")
                StatusPill(text: "刚刚更新")
            }
            .font(.system(size: 14, weight: .medium))
            Image("VehicleHero")
                .resizable()
                .scaledToFill()
                .frame(height: 195)
                .clipped()
                .overlay(alignment: .bottom) {
                    LinearGradient(colors: [.clear, AppPalette.background.opacity(0.4)], startPoint: .center, endPoint: .bottom)
                }
                .clipShape(RoundedRectangle(cornerRadius: 18))
                .accessibilityLabel("深色汉 DM-i 车辆")
        }
    }

    private var quickActions: some View {
        HStack(spacing: 10) {
            QuickTile(title: "解锁车门", icon: "lock.open.fill") { model.perform(.unlock) }
            QuickTile(title: "车窗控制", icon: "rectangle.split.2x2") { path.append(.control) }
            QuickTile(title: "闪灯寻车", icon: "headlight.high.beam.fill") { model.perform(.findVehicle) }
            QuickTile(title: "开启后备箱", icon: "car.rear.and.tire.marks.open") { model.perform(.unlock) }
        }
    }

    private var climateAndMap: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    Button { temperature = max(16, temperature - 1) } label: { Image(systemName: "minus").font(.system(size: 15, weight: .bold)).frame(width: 38, height: 38).background(AppPalette.cardRaised, in: Circle()) }
                    Text("\(temperature)°C").font(.system(size: 25, weight: .bold, design: .rounded))
                    Button { temperature = min(30, temperature + 1) } label: { Image(systemName: "plus").font(.system(size: 15, weight: .bold)).frame(width: 38, height: 38).background(AppPalette.cardRaised, in: Circle()) }
                }
                Spacer()
                Text("远程空调").font(.system(size: 15, weight: .medium)).foregroundStyle(AppPalette.muted)
                Text("25 分钟").font(.system(size: 13)).foregroundStyle(AppPalette.muted)
            }
            .overlay(alignment: .bottomTrailing) {
                Button { climateOn.toggle(); model.perform(.climate, temperature: temperature) } label: {
                    Image(systemName: "fanblades.fill").font(.system(size: 20, weight: .semibold)).foregroundStyle(Color(hex: 0x53C7EE))
                        .frame(width: 48, height: 48).background(AppPalette.blue.opacity(0.35), in: Circle())
                }
                .padding(.bottom, -2)
            }
            .padding(17)
            .frame(maxWidth: .infinity, minHeight: 145, alignment: .leading)
            .background(AppPalette.card, in: RoundedRectangle(cornerRadius: 24))
            .overlay(RoundedRectangle(cornerRadius: 24).stroke(AppPalette.stroke, lineWidth: 1))

            Button { model.message = "演示地图：定位服务未连接" } label: {
                ZStack(alignment: .bottomLeading) {
                    MapPattern()
                    LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .center, endPoint: .bottom)
                    VStack(alignment: .leading, spacing: 5) {
                        Label("山顶广场", systemImage: "mappin.and.ellipse").font(.system(size: 16, weight: .bold))
                        Text("点击获取定位").font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
                    }
                    .padding(14)
                }
                .frame(maxWidth: .infinity, minHeight: 145)
                .clipShape(RoundedRectangle(cornerRadius: 24))
                .overlay(RoundedRectangle(cornerRadius: 24).stroke(AppPalette.stroke, lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
    }

    private var statusTiles: some View {
        HStack(spacing: 12) {
            StatusTile(icon: "flame.fill", iconColor: AppPalette.orange, title: "座椅通风 / 加热", detail: "前排主副驾 · 方向盘") { path.append(.control) }
            StatusTile(icon: "gauge.with.dots.needle.67percent", iconColor: AppPalette.green, title: "胎压与车门", detail: "四门已关 · 胎压正常") { path.append(.tire) }
        }
    }

    private var energyRow: some View {
        Button { model.message = "近 50km：12.4 度 + 1.6 升 / 百公里" } label: {
            HStack(spacing: 14) {
                Image(systemName: "chart.xyaxis.line")
                    .font(.system(size: 21, weight: .semibold)).foregroundStyle(AppPalette.green)
                    .frame(width: 52, height: 52).background(AppPalette.green.opacity(0.14), in: RoundedRectangle(cornerRadius: 16))
                VStack(alignment: .leading, spacing: 4) {
                    Text("能耗曲线与行动足迹").font(.system(size: 17, weight: .semibold)).foregroundStyle(AppPalette.text)
                    Text("近 50km：12.4度 + 1.6升/百公里 · 0…").font(.system(size: 13)).foregroundStyle(AppPalette.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 14, weight: .semibold)).foregroundStyle(AppPalette.muted)
            }
            .padding(15)
            .background(AppPalette.card, in: RoundedRectangle(cornerRadius: 23))
            .overlay(RoundedRectangle(cornerRadius: 23).stroke(AppPalette.stroke, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private var bottomDock: some View {
        HStack(spacing: 6) {
            Button { path.append(.control) } label: {
                Label("控车", systemImage: "car.side.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .foregroundStyle(.white)
                    .background(AppPalette.blue.opacity(0.34), in: Capsule())
                    .overlay(Capsule().stroke(AppPalette.blue.opacity(0.9), lineWidth: 1.2))
            }
            Button { path.append(.signIn) } label: {
                Label("签到", systemImage: "checkmark.square.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .foregroundStyle(AppPalette.muted)
            }
        }
        .padding(7)
        .frame(maxWidth: 310)
        .background(AppPalette.card.opacity(0.96), in: Capsule())
        .overlay(Capsule().stroke(AppPalette.stroke, lineWidth: 1))
        .padding(.horizontal, 20)
        .padding(.top, 9)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity)
        .background(LinearGradient(colors: [AppPalette.background.opacity(0), AppPalette.background], startPoint: .top, endPoint: .bottom))
    }
}

struct RangeMeter: View {
    let icon: String; let value: String; let detail: String; let progress: CGFloat; let tint: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                Image(systemName: icon).foregroundStyle(tint).font(.system(size: 17, weight: .semibold))
                Text(value).font(.system(size: 17, weight: .bold))
                Text(detail).font(.system(size: 14)).foregroundStyle(AppPalette.muted)
            }
            GeometryReader { proxy in
                Capsule().fill(Color.white.opacity(0.1)).overlay(alignment: .leading) { Capsule().fill(tint).frame(width: proxy.size.width * progress) }
            }
            .frame(height: 6)
        }
    }
}

struct StatusPill: View {
    var text: String
    var dot: Color? = nil
    var body: some View {
        HStack(spacing: 6) {
            if let dot { Circle().fill(dot).frame(width: 7, height: 7) }
            Text(text)
        }
        .padding(.horizontal, 11).padding(.vertical, 7)
        .background(AppPalette.cardRaised, in: Capsule())
        .overlay(Capsule().stroke(AppPalette.stroke, lineWidth: 1))
        .foregroundStyle(AppPalette.muted)
    }
}

struct RoundIconButton: View {
    let symbol: String; let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Color(hex: 0xD1D3DA))
                .frame(width: 43, height: 43).background(AppPalette.cardRaised, in: Circle())
        }
        .buttonStyle(.plain)
    }
}

struct QuickTile: View {
    let title: String; let icon: String; let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 23, weight: .regular))
                Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1).minimumScaleFactor(0.75)
            }
            .foregroundStyle(AppPalette.text)
            .frame(maxWidth: .infinity, minHeight: 86)
            .background(AppPalette.card, in: RoundedRectangle(cornerRadius: 21))
            .overlay(RoundedRectangle(cornerRadius: 21).stroke(AppPalette.stroke, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

struct StatusTile: View {
    let icon: String; let iconColor: Color; let title: String; let detail: String; let action: () -> Void
    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 12) {
                Image(systemName: icon).font(.system(size: 21, weight: .semibold)).foregroundStyle(iconColor)
                Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(AppPalette.text).lineLimit(1).minimumScaleFactor(0.8)
                Text(detail).font(.system(size: 12)).foregroundStyle(AppPalette.muted).lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 115, alignment: .leading)
            .padding(16)
            .background(AppPalette.card, in: RoundedRectangle(cornerRadius: 23))
            .overlay(RoundedRectangle(cornerRadius: 23).stroke(AppPalette.stroke, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

struct MapPattern: View {
    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color(hex: 0x253342)
                Path { p in
                    let w = proxy.size.width, h = proxy.size.height
                    for i in 1..<7 { let x = w * CGFloat(i) / 7; p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x - 18, y: h)) }
                    for i in 1..<6 { let y = h * CGFloat(i) / 6; p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: w, y: y + 8)) }
                    p.move(to: CGPoint(x: w * 0.68, y: 0)); p.addLine(to: CGPoint(x: w * 0.48, y: h))
                }.stroke(Color(hex: 0x607785).opacity(0.55), lineWidth: 2)
                Path { p in p.move(to: CGPoint(x: proxy.size.width * 0.5, y: 0)); p.addLine(to: CGPoint(x: proxy.size.width * 0.62, y: proxy.size.height * 0.55)); p.addLine(to: CGPoint(x: proxy.size.width * 0.48, y: proxy.size.height)) }
                    .stroke(AppPalette.green, style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [5, 4]))
                Image(systemName: "mappin.circle.fill").font(.system(size: 21)).foregroundStyle(AppPalette.green).position(x: proxy.size.width * 0.6, y: proxy.size.height * 0.42)
            }
        }
    }
}

struct ThemePickerView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selected = "暗夜摄影棚"
    private let themes = [("暮色山湖", "通顶暮色天空 · 山湖霞光"), ("暗夜摄影棚", "经典黑曜极简 · 棚拍光影")]
    var body: some View {
        ZStack {
            AppPalette.background.ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(spacing: 22) {
                    VehiclePreview(height: 270)
                    HStack { Text("已熄火").foregroundStyle(AppPalette.muted); StatusPill(text: "已落锁", dot: AppPalette.green); StatusPill(text: "车内 22°C"); StatusPill(text: "刚刚更新") }.font(.system(size: 13))
                    Text("车控皮肤主题").font(.system(size: 25, weight: .bold)).padding(.top, 4)
                    ForEach(themes, id: \.0) { theme in
                        let name = theme.0
                        let subtitle = theme.1
                        Button { selected = name } label: {
                            HStack(spacing: 16) {
                                Image("VehicleHero").resizable().scaledToFill().frame(width: 120, height: 92).clipped().clipShape(RoundedRectangle(cornerRadius: 18))
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack(spacing: 8) {
                                        Text(name).font(.system(size: 18, weight: .bold))
                                        if selected == name { Text("使用中").font(.system(size: 12, weight: .semibold)).foregroundStyle(AppPalette.blue).padding(.horizontal, 9).padding(.vertical, 5).background(AppPalette.blue.opacity(0.14), in: Capsule()) }
                                    }
                                    Text(subtitle + "…").font(.system(size: 14)).foregroundStyle(AppPalette.muted).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                Image(systemName: selected == name ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 25)).foregroundStyle(selected == name ? AppPalette.blue : AppPalette.muted)
                            }
                            .padding(14).background(AppPalette.card, in: RoundedRectangle(cornerRadius: 24))
                            .overlay(RoundedRectangle(cornerRadius: 24).stroke(selected == name ? AppPalette.blue : AppPalette.stroke, lineWidth: selected == name ? 1.5 : 1))
                        }.buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 24).padding(.bottom, 30)
            }
        }
        .safeAreaInset(edge: .top) {
            HStack { Text("车控皮肤主题").font(.system(size: 20, weight: .semibold)); Spacer(); Button("完成") { dismiss() }.font(.system(size: 17, weight: .semibold)) }
                .foregroundStyle(AppPalette.text).padding(.horizontal, 24).padding(.vertical, 12).background(AppPalette.background)
        }
        .toolbar(.hidden, for: .navigationBar)
    }
}

struct VehiclePreview: View {
    var height: CGFloat = 190
    var body: some View {
        Image("VehicleHero").resizable().scaledToFill().frame(height: height).clipped()
            .overlay(LinearGradient(colors: [AppPalette.background.opacity(0.15), .clear, AppPalette.background.opacity(0.45)], startPoint: .top, endPoint: .bottom))
            .clipShape(RoundedRectangle(cornerRadius: 22))
    }
}

struct TireDoorView: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ZStack {
            AppPalette.background.ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(spacing: 22) {
                    StatusPill(text: "状态正常 · 四门四窗已关闭 · 已落锁", dot: AppPalette.green).font(.system(size: 15, weight: .medium)).padding(.top, 10)
                    ZStack {
                        RoundedRectangle(cornerRadius: 34).fill(AppPalette.card).overlay(RoundedRectangle(cornerRadius: 34).stroke(AppPalette.stroke, lineWidth: 1))
                        RoundedRectangle(cornerRadius: 28).fill(Color(hex: 0x171A22)).padding(24)
                        Image(systemName: "car.side.fill").resizable().scaledToFit().frame(width: 210, height: 260).rotationEffect(.degrees(90)).foregroundStyle(Color(hex: 0x343944)).shadow(color: .black.opacity(0.4), radius: 20)
                        VStack {
                            HStack { PressureCard(title: "左前轮", bar: "2.50 bar", kpa: "250 kPa · 正常"); Spacer(minLength: 120); PressureCard(title: "右前轮", bar: "2.50 bar", kpa: "250 kPa · 正常") }
                            Spacer(minLength: 130)
                            HStack { PressureCard(title: "左后轮", bar: "2.40 bar", kpa: "240 kPa · 正常"); Spacer(minLength: 120); PressureCard(title: "右后轮", bar: "2.40 bar", kpa: "240 kPa · 正常") }
                        }.padding(18)
                    }
                    .frame(height: 470)
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 14) {
                        DoorInfo(icon: "car.side.fill", title: "四门状态", value: "全部已关")
                        DoorInfo(icon: "rectangle.split.2x2", title: "车窗与天窗", value: "全部已关")
                        DoorInfo(icon: "car.rear.and.tire.marks.open", title: "后备箱 / 前舱盖", value: "均已关闭")
                        DoorInfo(icon: "battery.100percent", title: "12V 蓄电池", value: "13.8 V · 正常")
                    }
                    HStack { Text("总里程"); Text("32,480 km").foregroundStyle(AppPalette.text); Spacer(); Text("车内 22°C · 车外 16°C") }
                        .font(.system(size: 15, weight: .medium)).foregroundStyle(AppPalette.muted)
                        .padding(20).background(AppPalette.card, in: Capsule()).overlay(Capsule().stroke(AppPalette.stroke, lineWidth: 1))
                }.padding(.horizontal, 24).padding(.bottom, 28)
            }
        }
        .safeAreaInset(edge: .top) {
            HStack { Button("关闭") { dismiss() }.foregroundStyle(AppPalette.muted); Spacer(); Text("胎压与车门").font(.system(size: 20, weight: .semibold)); Spacer(); Button("刷新") {}.foregroundStyle(AppPalette.blue) }
                .font(.system(size: 17, weight: .medium)).padding(.horizontal, 24).padding(.vertical, 12).background(AppPalette.background)
        }
        .toolbar(.hidden, for: .navigationBar)
    }
}

struct PressureCard: View {
    let title: String; let bar: String; let kpa: String
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.system(size: 16)).foregroundStyle(AppPalette.muted)
            Text(bar).font(.system(size: 20, weight: .bold, design: .rounded)).foregroundStyle(AppPalette.text)
            Text(kpa).font(.system(size: 13, weight: .semibold)).foregroundStyle(AppPalette.green).lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(14).frame(width: 132, alignment: .leading).background(AppPalette.cardRaised, in: RoundedRectangle(cornerRadius: 22)).overlay(RoundedRectangle(cornerRadius: 22).stroke(AppPalette.stroke, lineWidth: 1))
    }
}

struct DoorInfo: View {
    let icon: String; let title: String; let value: String
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 24)).foregroundStyle(AppPalette.muted)
            VStack(alignment: .leading, spacing: 5) { Text(title).font(.system(size: 14)).foregroundStyle(AppPalette.muted); Text(value).font(.system(size: 17, weight: .semibold)).foregroundStyle(AppPalette.green).lineLimit(1).minimumScaleFactor(0.75) }
            Spacer(minLength: 0)
        }
        .padding(16).frame(minHeight: 88).background(AppPalette.card, in: RoundedRectangle(cornerRadius: 22)).overlay(RoundedRectangle(cornerRadius: 22).stroke(AppPalette.stroke, lineWidth: 1))
    }
}

struct AccountConfigView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var mode = "账号密码"
    @State private var phone = ""
    @State private var password = ""
    @State private var pin = ""
    @State private var note = ""
    @State private var brand = "比亚迪王朝网"
    private let modes = ["账号密码", "手表会话", "演示模式", "自定义"]
    var body: some View {
        ZStack {
            AppPalette.background.ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 23) {
                    sectionLabel("连接方式")
                    VStack(spacing: 14) {
                        HStack(spacing: 3) {
                            ForEach(modes, id: \.self) { item in
                                Button { mode = item } label: {
                                    Text(item).font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.75)
                                        .foregroundStyle(mode == item ? AppPalette.text : AppPalette.muted)
                                        .frame(maxWidth: .infinity).padding(.vertical, 11)
                                        .background(mode == item ? Color(hex: 0x5A5D66) : .clear, in: RoundedRectangle(cornerRadius: 11))
                                }.buttonStyle(.plain)
                            }
                        }.padding(4).background(Color(hex: 0x292B32), in: RoundedRectangle(cornerRadius: 15))
                        Text(mode == "账号密码" ? "使用比亚迪账号密码直接登录并签到（注意：密码登录会与官方 App 单端互踢）。" : "演示界面会保留页面和本地设置，不连接车辆或账号服务。")
                            .font(.system(size: 14)).foregroundStyle(AppPalette.muted).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(16).background(Color(hex: 0x202126), in: RoundedRectangle(cornerRadius: 18))

                    sectionLabel("比亚迪官方账号直连（KEYCHAIN 加密保存）")
                    VStack(spacing: 0) {
                        ConfigField(placeholder: "比亚迪登录手机号", text: $phone, keyboard: .phonePad)
                        Divider().overlay(AppPalette.stroke)
                        SecureField("比亚迪 App 登录密码", text: $password).font(.system(size: 16)).padding(.horizontal, 16).frame(height: 52)
                        Divider().overlay(AppPalette.stroke)
                        TextField("6 位远程控车密码 PIN（选填，留空则跳过）", text: $pin).keyboardType(.numberPad).font(.system(size: 16)).padding(.horizontal, 16).frame(height: 52)
                        Divider().overlay(AppPalette.stroke)
                        HStack { Text("默认品牌网别").foregroundStyle(AppPalette.text); Spacer(); Menu { Button("比亚迪王朝网") { brand = "比亚迪王朝网" }; Button("比亚迪海洋网") { brand = "比亚迪海洋网" } } label: { HStack(spacing: 6) { Text(brand).foregroundStyle(AppPalette.muted); Image(systemName: "chevron.up.chevron.down").font(.system(size: 11)) } } }
                            .font(.system(size: 15)).padding(.horizontal, 16).frame(height: 54)
                        Divider().overlay(AppPalette.stroke)
                        ConfigField(placeholder: "车辆 VIN（选填，留空登录时自动获取）", text: $note, keyboard: .default)
                        Button {} label: { Label("登录并同步车辆与积分", systemImage: "person.2.fill").font(.system(size: 16, weight: .semibold)).frame(maxWidth: .infinity).padding(.vertical, 14) }
                    }
                    .background(Color(hex: 0x202126), in: RoundedRectangle(cornerRadius: 18))
                    Text("注意：比亚迪账号密码登录属于单端互踢，登录此处会使官方比亚迪 App 暂时下线。如需与官方 App 同时在线，请切到「手表会话」模式。")
                        .font(.system(size: 13)).foregroundStyle(AppPalette.muted).padding(.horizontal, 4)

                    sectionLabel("显示与校准")
                    VStack(spacing: 0) {
                        ConfigField(placeholder: "账户备注（可选，例如：秦L DM-i）", text: $note, keyboard: .default)
                        Divider().overlay(AppPalette.stroke)
                        HStack { Text("可用积分显示"); Spacer(); Text("0 分") }.font(.system(size: 15)).padding(16)
                    }.background(Color(hex: 0x202126), in: RoundedRectangle(cornerRadius: 18))

                    sectionLabel("调试与安全")
                    VStack(spacing: 0) {
                        Button("重置今日签到状态（便于重新测试）") {}.frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(AppPalette.blue).padding(16)
                        Divider().overlay(AppPalette.stroke)
                        Button("退出登录并清除密码与令牌") {}.frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(Color(hex: 0xF36B65)).padding(16)
                    }.background(Color(hex: 0x202126), in: RoundedRectangle(cornerRadius: 18))
                }
                .font(.system(size: 15)).foregroundStyle(AppPalette.text).padding(.horizontal, 24).padding(.bottom, 35)
            }
        }
        .safeAreaInset(edge: .top) {
            HStack { Button("取消") { dismiss() }.foregroundStyle(AppPalette.blue); Spacer(); Text("账户配置").font(.system(size: 19, weight: .semibold)); Spacer(); Button("保存") { dismiss() }.foregroundStyle(AppPalette.blue) }
                .font(.system(size: 17, weight: .medium)).padding(.horizontal, 24).padding(.vertical, 12).background(AppPalette.background)
        }
        .toolbar(.hidden, for: .navigationBar)
    }
    private func sectionLabel(_ text: String) -> some View { Text(text).font(.system(size: 14, weight: .medium)).foregroundStyle(AppPalette.muted).padding(.horizontal, 4) }
}

struct ConfigField: View {
    let placeholder: String; @Binding var text: String; let keyboard: UIKeyboardType
    var body: some View { TextField(placeholder, text: $text).keyboardType(keyboard).font(.system(size: 16)).padding(.horizontal, 16).frame(height: 52) }
}

struct SignInView: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        ZStack {
            AppPalette.background.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    HStack { Image(systemName: "car.fill").font(.title2).foregroundStyle(AppPalette.blue); VStack(alignment: .leading) { Text("汉 DM-i · 2022 款").font(.system(size: 18, weight: .semibold)); Text("点此导入手表扫码会话").font(.system(size: 14)).foregroundStyle(AppPalette.muted) }; Spacer(); Text("未配置").foregroundStyle(AppPalette.orange).padding(10).background(AppPalette.cardRaised, in: Capsule()) }
                        .padding(18).background(AppPalette.card, in: RoundedRectangle(cornerRadius: 24))
                    VStack(alignment: .leading, spacing: 18) {
                        HStack { Text("每日签到").font(.system(size: 24, weight: .bold)); Spacer(); Text("未登录").foregroundStyle(AppPalette.orange).padding(9).background(AppPalette.cardRaised, in: Capsule()) }
                        DataLine(title: "可用积分", value: "0 分", valueColor: AppPalette.green)
                        DataLine(title: "今日签到", value: "未签到", valueColor: AppPalette.orange)
                        Text("最近签到：暂无签到记录").font(.system(size: 15)).foregroundStyle(AppPalette.muted)
                        Toggle("每日自动签到", isOn: .constant(true)).font(.system(size: 17, weight: .semibold)).tint(AppPalette.green)
                        Text("登录账户后，每天第一次打开 App（或快捷指令锁屏静默触发）自动签到一次；也可以手动点「立即签到」。").font(.system(size: 14)).foregroundStyle(AppPalette.muted)
                        Button {} label: { Text("立即签到").font(.system(size: 18, weight: .bold)).frame(maxWidth: .infinity).padding(.vertical, 17).background(AppPalette.blue, in: RoundedRectangle(cornerRadius: 22)) }
                    }
                    .padding(20).background(AppPalette.card, in: RoundedRectangle(cornerRadius: 25)).overlay(RoundedRectangle(cornerRadius: 25).stroke(AppPalette.stroke, lineWidth: 1))
                    VStack(alignment: .leading, spacing: 16) { HStack { Text("自动触发与微信推送").font(.system(size: 19, weight: .bold)); Spacer(); Text("已设置").foregroundStyle(AppPalette.green) }; DataLine(title: "微信推送", value: "未开启"); DataLine(title: "后台心跳", value: "等待系统调度"); Label("配置微信推送通知与快捷指令定时签到", systemImage: "bolt.fill").font(.system(size: 14)).foregroundStyle(AppPalette.muted) }
                        .padding(20).background(AppPalette.card, in: RoundedRectangle(cornerRadius: 24))
                }.padding(24)
            }
        }
        .safeAreaInset(edge: .top) { HStack { Button("关闭") { dismiss() }; Spacer(); Text("签到").font(.system(size: 20, weight: .semibold)); Spacer(); Text(" ") }.padding(.horizontal, 24).padding(.vertical, 12).background(AppPalette.background) }
        .toolbar(.hidden, for: .navigationBar)
    }
}

struct DataLine: View {
    let title: String; let value: String; var valueColor: Color = AppPalette.muted
    var body: some View { HStack { Text(title).foregroundStyle(AppPalette.muted); Spacer(); Text(value).fontWeight(.semibold).foregroundStyle(valueColor) }.font(.system(size: 16)).padding(.vertical, 8) }
}

struct ControlView: View {
    @EnvironmentObject private var model: VehicleViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var temperature = 24
    var body: some View {
        ZStack {
            AppPalette.background.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 16) {
                    VehiclePreview(height: 230)
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                        ControlCard(title: "车门解锁", icon: "lock.open.fill") { model.perform(.unlock) }
                        ControlCard(title: "车门上锁", icon: "lock.fill") { model.perform(.lock) }
                        ControlCard(title: "座椅通风", icon: "wind") { model.perform(.ventilate) }
                        ControlCard(title: "车窗控制", icon: "rectangle.split.2x2") { model.perform(.windows) }
                    }
                    VStack(alignment: .leading, spacing: 14) {
                        HStack { Text("远程空调").font(.system(size: 18, weight: .semibold)); Spacer(); Text("\(temperature)°C").font(.system(size: 22, weight: .bold)) }
                        HStack { Button { temperature = max(16, temperature - 1) } label: { Image(systemName: "minus.circle.fill") }; Slider(value: Binding(get: { Double(temperature) }, set: { temperature = Int($0) }), in: 16...30, step: 1); Button { temperature = min(30, temperature + 1) } label: { Image(systemName: "plus.circle.fill") } }.font(.title2)
                        Button("启动空调") { model.perform(.climate, temperature: temperature) }.buttonStyle(.borderedProminent).frame(maxWidth: .infinity)
                    }.padding(18).background(AppPalette.card, in: RoundedRectangle(cornerRadius: 22))
                    Text("演示页面：控车操作不会连接车辆服务。") .font(.system(size: 13)).foregroundStyle(AppPalette.muted)
                }.padding(24)
            }
        }
        .safeAreaInset(edge: .top) { HStack { Button("关闭") { dismiss() }; Spacer(); Text("控车").font(.system(size: 20, weight: .semibold)); Spacer(); Image(systemName: "ellipsis") }.padding(.horizontal, 24).padding(.vertical, 12).background(AppPalette.background) }
        .toolbar(.hidden, for: .navigationBar)
    }
}

struct ControlCard: View {
    let title: String; let icon: String; let action: () -> Void
    var body: some View { Button(action: action) { VStack(alignment: .leading, spacing: 14) { Image(systemName: icon).font(.title2).foregroundStyle(AppPalette.text); Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(AppPalette.text) }.frame(maxWidth: .infinity, minHeight: 100, alignment: .leading).padding(16).background(AppPalette.card, in: RoundedRectangle(cornerRadius: 22)) }.buttonStyle(.plain) }
}
