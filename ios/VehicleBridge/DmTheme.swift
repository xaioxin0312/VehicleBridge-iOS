import SwiftUI

/// Keep the iOS version shown in settings/about tied to the installed bundle.
enum DmAppInfo {
    static var version: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "--"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "--"
        return "\(version) (Build \(build))"
    }

    static let releaseNotes = "• 云车况请求修正：按服务端返回值保留数字型 energyType 与 tboxVersion，避免 iOS 请求携带默认车辆参数。\n\n• 扫码通道修正：getToken 现在会写回服务端返回的 appVersion、softType、terminalType，车况请求不再固定使用本地默认版本号。\n\n• 车况轮询补齐陈旧快照处理：服务端返回比已有读数更早的快照时，丢弃并换新串号重触发一次（与安卓行为一致）。\n\n• 修正车辆资料解析：不再把数值字段误当作车型，车型/品牌/车牌按协议精确键取值并校验。\n\n• 云端读数缺少上报时间时不再整条丢弃，改为保留并标注“收到于 本机时间”。\n\n• 车况失败时显示服务端原文与两步回退结果，不再只给出“未识别的云端提示”。\n\n• 设置、关于和钥匙页同步显示版本号和构建号。"
}

// MARK: - 迪联管家设计系统（双主题）
// 浅色取自 res/values/colors.xml，深色取自 res/values-night/colors.xml，
// 圆角/字号/间距取自 dimens.xml。数值均为 1:1 还原。

/// 主题模式：跟随系统 / 强制浅色 / 强制深色（对应原 App 用户页「主题」设置）
enum DmThemeMode: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }
}

/// 可主题化的颜色对（light, dark）
struct DmColorPair {
    let light: UInt32
    let dark: UInt32
    func resolve(_ isDark: Bool) -> Color { Color(hex: isDark ? dark : light) }
}

enum DmPalette {
    // 品牌
    static let accent = DmColorPair(light: 0x2e6be6, dark: 0x4c8dff)
    static let accentTop = DmColorPair(light: 0x4c82ea, dark: 0x4c82ea)
    static let accentBottom = DmColorPair(light: 0x2a62d8, dark: 0x2a62d8)
    static let accentSoft = DmColorPair(light: 0xe9f0fe, dark: 0x17233a)
    static let accentText = DmColorPair(light: 0x1b4fbf, dark: 0x93b7ff)
    static let accentBorder = DmColorPair(light: 0xafc6f5, dark: 0x2e4570)

    // 背景 / 表面
    static let bg = DmColorPair(light: 0xf1f4f6, dark: 0x121417)
    static let surface = DmColorPair(light: 0xffffff, dark: 0x1b1f23)
    static let surfaceSunken = DmColorPair(light: 0xe7ebee, dark: 0x15181b)
    static let cardTop = DmColorPair(light: 0xffffff, dark: 0x212730)
    static let cardBottom = DmColorPair(light: 0xf5f8fc, dark: 0x171b20)

    // 边框
    static let border = DmColorPair(light: 0xe3e9ee, dark: 0x242b32)
    static let borderStrong = DmColorPair(light: 0xb9c2c9, dark: 0x3c454e)
    static let divider = DmColorPair(light: 0xe8edf0, dark: 0x22282e)

    // 文本
    static let textPrimary = DmColorPair(light: 0x1b2126, dark: 0xeceff2)
    static let textSecondary = DmColorPair(light: 0x4c565f, dark: 0xa8b2bc)
    static let textTertiary = DmColorPair(light: 0x6e7982, dark: 0x76828d)
    static let textDisabled = DmColorPair(light: 0x9aa4ac, dark: 0x4e5861)

    // 语义
    static let success = DmColorPair(light: 0x1e7d3c, dark: 0x5fcb7b)
    static let successSoft = DmColorPair(light: 0xe1f2e6, dark: 0x14291b)
    static let warning = DmColorPair(light: 0x8a6200, dark: 0xe5b54b)
    static let warningSoft = DmColorPair(light: 0xf6efd8, dark: 0x2e2710)
    static let danger = DmColorPair(light: 0xb42318, dark: 0xf4796b)
    static let dangerSoft = DmColorPair(light: 0xfbeae8, dark: 0x331b17)
    static let offline = DmColorPair(light: 0x5d6971, dark: 0x8e9aa5)
    static let offlineSoft = DmColorPair(light: 0xeaeef1, dark: 0x232a30)
    static let data = DmColorPair(light: 0x0f7b8a, dark: 0x6fd3e0)
    static let dataSoft = DmColorPair(light: 0xe2f1f3, dark: 0x132528)

    // 按钮 / 芯片
    static let btnTop = DmColorPair(light: 0xffffff, dark: 0x272e36)
    static let btnBottom = DmColorPair(light: 0xf1f5fb, dark: 0x1a1f25)
    static let keyBg = DmColorPair(light: 0xf7f9fc, dark: 0x1f252c)
}

/// 当前主题的解析结果，由环境注入。
struct DmTheme {
    let isDark: Bool
    var bg: Color { DmPalette.bg.resolve(isDark) }
    var surface: Color { DmPalette.surface.resolve(isDark) }
    var surfaceSunken: Color { DmPalette.surfaceSunken.resolve(isDark) }
    var cardTop: Color { DmPalette.cardTop.resolve(isDark) }
    var cardBottom: Color { DmPalette.cardBottom.resolve(isDark) }
    var border: Color { DmPalette.border.resolve(isDark) }
    var borderStrong: Color { DmPalette.borderStrong.resolve(isDark) }
    var divider: Color { DmPalette.divider.resolve(isDark) }
    var accent: Color { DmPalette.accent.resolve(isDark) }
    var accentTop: Color { DmPalette.accentTop.resolve(isDark) }
    var accentBottom: Color { DmPalette.accentBottom.resolve(isDark) }
    var accentSoft: Color { DmPalette.accentSoft.resolve(isDark) }
    var accentText: Color { DmPalette.accentText.resolve(isDark) }
    var textPrimary: Color { DmPalette.textPrimary.resolve(isDark) }
    var textSecondary: Color { DmPalette.textSecondary.resolve(isDark) }
    var textTertiary: Color { DmPalette.textTertiary.resolve(isDark) }
    var textDisabled: Color { DmPalette.textDisabled.resolve(isDark) }
    var success: Color { DmPalette.success.resolve(isDark) }
    var successSoft: Color { DmPalette.successSoft.resolve(isDark) }
    var warning: Color { DmPalette.warning.resolve(isDark) }
    var warningSoft: Color { DmPalette.warningSoft.resolve(isDark) }
    var danger: Color { DmPalette.danger.resolve(isDark) }
    var dangerSoft: Color { DmPalette.dangerSoft.resolve(isDark) }
    var offline: Color { DmPalette.offline.resolve(isDark) }
    var offlineSoft: Color { DmPalette.offlineSoft.resolve(isDark) }
    var data: Color { DmPalette.data.resolve(isDark) }
    var btnTop: Color { DmPalette.btnTop.resolve(isDark) }
    var btnBottom: Color { DmPalette.btnBottom.resolve(isDark) }
    var keyBg: Color { DmPalette.keyBg.resolve(isDark) }
    var textInverse: Color { isDark ? Color(hex: 0x121417) : .white }
}

private struct DmThemeKey: EnvironmentKey {
    static let defaultValue = DmTheme(isDark: false)
}

extension EnvironmentValues {
    var dm: DmTheme {
        get { self[DmThemeKey.self] }
        set { self[DmThemeKey.self] = newValue }
    }
}

/// 兼容旧代码的静态颜色（浅色基准）。新代码请用 @Environment(\.dm)。
enum DmColor {
    static let accent = Color(hex: 0x2e6be6)
    static let accentSoft = Color(hex: 0xe9f0fe)
    static let accentText = Color(hex: 0x1b4fbf)
    static let bg = Color(hex: 0xf1f4f6)
    static let surface = Color(hex: 0xffffff)
    static let surfaceSunken = Color(hex: 0xe7ebee)
    static let border = Color(hex: 0xe3e9ee)
    static let divider = Color(hex: 0xe8edf0)
    static let textPrimary = Color(hex: 0x1b2126)
    static let textSecondary = Color(hex: 0x4c565f)
    static let textTertiary = Color(hex: 0x6e7982)
    static let textDisabled = Color(hex: 0x9aa4ac)
    static let textInverse = Color.white
    static let success = Color(hex: 0x1e7d3c)
    static let successSoft = Color(hex: 0xe1f2e6)
    static let warning = Color(hex: 0x8a6200)
    static let warningSoft = Color(hex: 0xf6efd8)
    static let danger = Color(hex: 0xb42318)
    static let offline = Color(hex: 0x5d6971)
    static let offlineSoft = Color(hex: 0xeaeef1)
    static let data = Color(hex: 0x0f7b8a)
    static let btnTop = Color(hex: 0xffffff)
    static let btnBottom = Color(hex: 0xf1f5fb)
    static let keyBg = Color(hex: 0xf7f9fc)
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
