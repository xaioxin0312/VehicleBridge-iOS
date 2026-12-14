import SwiftUI

// MARK: - 主题化组件（dm_card / dm_btn_primary / dm_btn_secondary / chip / topbar）

/// 卡片：白/深渐变 + 圆角14 + 0.75pt 描边（对应 drawable/dm_card.xml）
struct DmCardBox<Content: View>: View {
    @Environment(\.dm) private var t
    var padding: CGFloat = DmSpace.s4
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .background(
                LinearGradient(colors: [t.cardTop, t.cardBottom], startPoint: .top, endPoint: .bottom)
            )
            .clipShape(RoundedRectangle(cornerRadius: DmRadius.lg))
            .overlay(
                RoundedRectangle(cornerRadius: DmRadius.lg)
                    .strokeBorder(t.border, lineWidth: 0.75)
            )
    }
}

/// 卡片背景修饰器（等价 DmCardBox，供既有代码使用）
struct DmCardModifier: ViewModifier {
    @Environment(\.dm) private var t
    var padding: CGFloat = DmSpace.s4
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                LinearGradient(colors: [t.cardTop, t.cardBottom], startPoint: .top, endPoint: .bottom)
            )
            .clipShape(RoundedRectangle(cornerRadius: DmRadius.lg))
            .overlay(
                RoundedRectangle(cornerRadius: DmRadius.lg)
                    .strokeBorder(t.border, lineWidth: 0.75)
            )
    }
}

extension View {
    func dmCard(padding: CGFloat = DmSpace.s4) -> some View { modifier(DmCardModifier(padding: padding)) }
}

/// 主按钮（蓝渐变，圆角10）
struct DmPrimaryButtonStyle: ButtonStyle {
    @Environment(\.dm) private var t
    var height: CGFloat = 44
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(DmFont.body(.bold))
            .foregroundColor(.white)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(
                LinearGradient(colors: [t.accentTop, t.accentBottom], startPoint: .top, endPoint: .bottom)
            )
            .clipShape(RoundedRectangle(cornerRadius: DmRadius.md))
            .opacity(configuration.isPressed ? 0.82 : 1)
    }
}

/// 次按钮（表面渐变 + 描边，圆角10）
struct DmSecondaryButtonStyle: ButtonStyle {
    @Environment(\.dm) private var t
    var height: CGFloat = 44
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(DmFont.body(.bold))
            .foregroundColor(t.textPrimary)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(
                LinearGradient(colors: [t.btnTop, t.btnBottom], startPoint: .top, endPoint: .bottom)
            )
            .clipShape(RoundedRectangle(cornerRadius: DmRadius.md))
            .overlay(
                RoundedRectangle(cornerRadius: DmRadius.md)
                    .strokeBorder(t.border, lineWidth: 0.75)
            )
            .opacity(configuration.isPressed ? 0.82 : 1)
    }
}

/// 芯片（胶囊）
struct DmChip: View {
    @Environment(\.dm) private var t
    let text: String
    var fg: Color? = nil
    var bg: Color? = nil
    var fontSize: Font = DmFont.micro()
    var height: CGFloat = 26

    var body: some View {
        Text(text)
            .font(fontSize)
            .foregroundColor(fg ?? t.textSecondary)
            .padding(.horizontal, 9)
            .frame(height: height)
            .background(bg ?? t.offlineSoft)
            .clipShape(Capsule())
    }
}

/// 顶部栏（返回 + 标题 + 右侧动作）
struct DmTopBar<Trailing: View>: View {
    @Environment(\.dm) private var t
    let title: String
    var titleFont: Font = DmFont.h3(.bold)
    var onBack: (() -> Void)? = nil
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 0) {
            if let onBack {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(t.textPrimary)
                        .frame(width: 44, height: 44)
                }
            }
            Text(title).font(titleFont).foregroundColor(t.textPrimary).lineLimit(1)
            Spacer(minLength: 8)
            trailing()
        }
        .frame(height: 56)
        .padding(.leading, onBack == nil ? 16 : 8)
        .padding(.trailing, 16)
    }
}

extension DmTopBar where Trailing == EmptyView {
    init(title: String, titleFont: Font = DmFont.h3(.bold), onBack: (() -> Void)? = nil) {
        self.init(title: title, titleFont: titleFont, onBack: onBack) { EmptyView() }
    }
}

/// 设置行：图标 + 标题 + 右侧值/箭头
struct DmSettingRow: View {
    let icon: String
    let title: String
    var detail: String? = nil
    var detailColor: Color? = nil
    var showChevron: Bool = true
    var action: (() -> Void)? = nil

    var body: some View {
        Button {
            action?()
        } label: {
            DmSettingRowLabel(icon: icon, title: title, detail: detail,
                              detailColor: detailColor, showChevron: showChevron)
        }
        .buttonStyle(.plain)
    }
}

/// A noninteractive row label can also be used by ShareLink.
struct DmSettingRowLabel: View {
    @Environment(\.dm) private var t
    let icon: String
    let title: String
    var detail: String? = nil
    var detailColor: Color? = nil
    var showChevron: Bool = true

    var body: some View {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 16))
                    .foregroundColor(t.textSecondary)
                    .frame(width: 24)
                Text(title).font(DmFont.body()).foregroundColor(t.textPrimary)
                Spacer()
                if let detail {
                    Text(detail).font(DmFont.caption())
                        .foregroundColor(detailColor ?? t.textTertiary)
                }
                if showChevron {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(t.textTertiary)
                }
            }
            .frame(minHeight: 52)
            .contentShape(Rectangle())
    }
}

/// 开关行
struct DmSwitchRow: View {
    @Environment(\.dm) private var t
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(DmFont.body()).foregroundColor(t.textPrimary)
                if let subtitle {
                    Text(subtitle).font(DmFont.micro()).foregroundColor(t.textTertiary)
                }
            }
            Spacer()
            Toggle("", isOn: $isOn).labelsHidden().tint(t.accent)
        }
        .frame(minHeight: 52)
    }
}

/// 分组标题
struct DmSectionHeader: View {
    @Environment(\.dm) private var t
    let title: String
    var body: some View {
        Text(title)
            .font(DmFont.micro())
            .foregroundColor(t.textTertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
            .padding(.top, 8)
    }
}
