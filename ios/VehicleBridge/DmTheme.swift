import SwiftUI

// MARK: - 迪联管家设计系统（从 APK colors.xml / dimens.xml / drawable 1:1 还原）
// 来源：com.miktone.dmqtt 1.26.1208 解码后的资源。

enum DmColor {
    // 品牌
    static let accent = Color(hex: 0x2e6be6)
    static let accentTop = Color(hex: 0x4c82ea)
    static let accentBottom = Color(hex: 0x2a62d8)
    static let accentSoft = Color(hex: 0xe9f0fe)
    static let accentText = Color(hex: 0x1b4fbf)
    static let accentBorder = Color(hex: 0xafc6f5)

    // 背景 / 表面
    static let bg = Color(hex: 0xf1f4f6)
    static let surface = Color(hex: 0xffffff)
    static let surfaceSunken = Color(hex: 0xe7ebee)
    static let cardTop = Color(hex: 0xffffff)
    static let cardBottom = Color(hex: 0xf5f8fc)

    // 边框 / 分割
    static let border = Color(hex: 0xe3e9ee)
    static let borderStrong = Color(hex: 0xb9c2c9)
    static let divider = Color(hex: 0xe8edf0)

    // 文本
    static let textPrimary = Color(hex: 0x1b2126)
    static let textSecondary = Color(hex: 0x4c565f)
    static let textTertiary = Color(hex: 0x6e7982)
    static let textDisabled = Color(hex: 0x9aa4ac)
    static let textInverse = Color.white

    // 语义
    static let success = Color(hex: 0x1e7d3c)
    static let successSoft = Color(hex: 0xe1f2e6)
    static let warning = Color(hex: 0x8a6200)
    static let warningSoft = Color(hex: 0xf6efd8)
    static let danger = Color(hex: 0xb42318)
    static let dangerSoft = Color(hex: 0xfbeae8)
    static let offline = Color(hex: 0x5d6971)
    static let offlineSoft = Color(hex: 0xeaeef1)
    static let data = Color(hex: 0x0f7b8a)
    static let dataSoft = Color(hex: 0xe2f1f3)

    // 按钮 / 芯片
    static let btnTop = Color(hex: 0xffffff)
    static let btnBottom = Color(hex: 0xf1f5fb)
    static let keyBg = Color(hex: 0xf7f9fc)
    static let ripple = Color(hex: 0x1b2126).opacity(0.12)
}

enum DmRadius {
    static let sm: CGFloat = 8
    static let md: CGFloat = 10
    static let lg: CGFloat = 14
    static let xl: CGFloat = 20
}

enum DmFont {
    static func display(_ w: Font.Weight = .bold) -> Font { .system(size: 40, weight: w) }
    static func h1(_ w: Font.Weight = .bold) -> Font { .system(size: 28, weight: w) }
    static func h2(_ w: Font.Weight = .bold) -> Font { .system(size: 22, weight: w) }
    static func h3(_ w: Font.Weight = .bold) -> Font { .system(size: 18, weight: w) }
    static func body(_ w: Font.Weight = .regular) -> Font { .system(size: 15, weight: w) }
    static func caption(_ w: Font.Weight = .regular) -> Font { .system(size: 13, weight: w) }
    static func micro(_ w: Font.Weight = .regular) -> Font { .system(size: 11, weight: w) }
}

enum DmSpace {
    static let s1: CGFloat = 4
    static let s2: CGFloat = 8
    static let s3: CGFloat = 12
    static let s4: CGFloat = 16
    static let s5: CGFloat = 20
    static let s6: CGFloat = 24
    static let s8: CGFloat = 32
}

extension Color {
    init(hex: UInt32) {
        let r = Double((hex >> 16) & 0xff) / 255
        let g = Double((hex >> 8) & 0xff) / 255
        let b = Double(hex & 0xff) / 255
        self.init(red: r, green: g, blue: b)
    }
}

// MARK: - 卡片样式（dm_card：白→浅蓝渐变 + 圆角14 + 0.75dp 描边）
struct DmCard: ViewModifier {
    var padding: CGFloat = DmSpace.s4
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                LinearGradient(colors: [DmColor.cardTop, DmColor.cardBottom],
                               startPoint: .top, endPoint: .bottom)
            )
            .clipShape(RoundedRectangle(cornerRadius: DmRadius.lg))
            .overlay(RoundedRectangle(cornerRadius: DmRadius.lg).strokeBorder(DmColor.border, lineWidth: 0.75))
    }
}

extension View {
    func dmCard(padding: CGFloat = DmSpace.s4) -> some View { modifier(DmCard(padding: padding)) }
}

// MARK: - 主按钮（dm_btn_primary：蓝渐变 + 圆角10）
struct DmPrimaryButtonStyle: ButtonStyle {
    var height: CGFloat = 44
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(DmFont.body(.bold))
            .foregroundColor(DmColor.textInverse)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(
                LinearGradient(colors: [DmColor.accentTop, DmColor.accentBottom],
                               startPoint: .top, endPoint: .bottom)
            )
            .clipShape(RoundedRectangle(cornerRadius: DmRadius.md))
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

// MARK: - 次按钮（dm_btn_secondary：白渐变 + 描边 + 圆角10）
struct DmSecondaryButtonStyle: ButtonStyle {
    var height: CGFloat = 44
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(DmFont.body(.bold))
            .foregroundColor(DmColor.textPrimary)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(
                LinearGradient(colors: [DmColor.btnTop, DmColor.btnBottom],
                               startPoint: .top, endPoint: .bottom)
            )
            .clipShape(RoundedRectangle(cornerRadius: DmRadius.md))
            .overlay(RoundedRectangle(cornerRadius: DmRadius.md).strokeBorder(DmColor.border, lineWidth: 0.75))
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

// MARK: - 芯片（胶囊：文字 + 底色）
struct DmChip: View {
    let text: String
    var fg: Color = DmColor.textSecondary
    var bg: Color = DmColor.offlineSoft
    var fontSize: Font = DmFont.micro()
    var height: CGFloat = 26
    var body: some View {
        Text(text)
            .font(fontSize)
            .foregroundColor(fg)
            .padding(.horizontal, 10)
            .frame(height: height)
            .background(bg)
            .clipShape(Capsule())
    }
}

// MARK: - 顶部栏（返回 + 标题 + 右侧动作）
struct DmTopBar: View {
    let title: String
    var titleSize: Font = DmFont.h3(.bold)
    var onBack: (() -> Void)?
    @ViewBuilder var trailing: () -> AnyView
    var body: some View {
        HStack(spacing: 0) {
            if let onBack {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(DmColor.textPrimary)
                        .frame(width: 44, height: 44)
                }
            }
            Text(title).font(titleSize).foregroundColor(DmColor.textPrimary)
            Spacer()
            trailing()
        }
        .frame(height: 56)
        .padding(.leading, onBack == nil ? 16 : 8)
        .padding(.trailing, 16)
    }
}

// MARK: - 设置行（开关项）
struct DmSwitchRow: View {
    let title: String
    let subtitle: String?
    @Binding var isOn: Bool
    var body: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(DmFont.body()).foregroundColor(DmColor.textPrimary)
                if let subtitle {
                    Text(subtitle).font(DmFont.micro()).foregroundColor(DmColor.textTertiary)
                }
            }
            Spacer()
            Toggle("", isOn: $isOn).labelsHidden().tint(DmColor.accent)
        }
        .frame(minHeight: 56)
    }
}
