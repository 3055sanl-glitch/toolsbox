import SwiftUI
import AppKit

// MARK: - 页面骨架
//
// 全站只有一种页头：可选返回胶囊 + 标题（20）+ 副标题（12）+ 右侧动作。
// 以前每个页面各写一套（16/17/19/20 四种标题、30/32/46 三种顶部留白），
// 翻页时标题会"跳一下"，这是最伤整体感的地方。

struct PageHeader<Trailing: View>: View {
    var eyebrow: String? = nil
    let title: String
    var subtitle: String? = nil
    /// 标题前的图标瓦片（工具页、设置二级页用）。不传则不占位。
    var icon: Icon? = nil
    var tint: Color = Palette.accent
    /// 有返程时在标题上方给一个胶囊返回键（工具页、设置二级页用）。
    var backTitle: String? = nil
    var onBack: (() -> Void)? = nil
    var topInset: CGFloat = Metric.titlebarInset
    var showsDivider: Bool = false
    @ViewBuilder var trailing: () -> Trailing

    @Environment(\.layout) private var layout

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            if let onBack {
                BackChip(title: backTitle ?? "返回", action: onBack)
            }

            HStack(alignment: .center, spacing: Space.l) {
                if let icon {
                    ZStack {
                        RoundedRectangle(cornerRadius: Radius.tile, style: .continuous)
                            .fill(tint.opacity(0.14))
                        icon.body(size: 16).foregroundStyle(tint)
                    }
                    .frame(width: 36, height: 36)
                }
                VStack(alignment: .leading, spacing: Space.xs) {
                    if let eyebrow, !eyebrow.isEmpty {
                        Text(eyebrow)
                            .font(Type.micro)
                            .foregroundStyle(.tertiary)
                    }
                    Text(title)
                        .font(Type.title)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(Type.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: Space.m)
                trailing()
            }

            if showsDivider {
                Hairline()
            }
        }
        .padding(.horizontal, layout.pagePad)
        .padding(.top, topInset)
        .padding(.bottom, showsDivider ? 0 : Space.xl)
    }
}

extension PageHeader where Trailing == EmptyView {
    init(eyebrow: String? = nil,
         title: String,
         subtitle: String? = nil,
         icon: Icon? = nil,
         tint: Color = Palette.accent,
         backTitle: String? = nil,
         onBack: (() -> Void)? = nil,
         topInset: CGFloat = Metric.titlebarInset,
         showsDivider: Bool = false) {
        self.init(eyebrow: eyebrow, title: title, subtitle: subtitle,
                  icon: icon, tint: tint,
                  backTitle: backTitle, onBack: onBack,
                  topInset: topInset, showsDivider: showsDivider) { EmptyView() }
    }
}

/// 返回胶囊。
/// v6.28：hover 时箭头轻移 + 描边点亮，并支持 Esc 直接返回 —— 二级页最常用的动作
/// 不该只靠鼠标精准点到一颗小胶囊上。
struct BackChip: View {
    let title: String
    let action: () -> Void
    @State private var hot = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.xs) {
                Icon.back.body(size: 10)
                    .foregroundStyle(hot ? Palette.accent : Color.secondary)
                    .offset(x: hot ? -1.5 : 0)
                Text(title)
                    .font(Type.caption)
                    .foregroundStyle(hot ? Palette.accent : Color.secondary)
            }
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(Capsule().fill(Color.primary.opacity(hot ? 0.10 : 0.06)))
            .overlay(Capsule().strokeBorder(hot ? Palette.accent.opacity(0.30) : Color.clear, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.escape, modifiers: [])
        .animation(Motion.snap, value: hot)
        .onHover { hot = $0 }
        .help("返回（Esc）")
    }
}

/// 中栏列表头：标题 + 一行摘要 + 右侧小按钮。
struct ListHeader<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    var topInset: CGFloat = 12
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .center, spacing: Space.m) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Type.heading)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(Type.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: Space.xs)
            trailing()
        }
        .padding(.horizontal, Space.l)
        .padding(.top, topInset)
        .padding(.bottom, Space.m)
    }
}

extension ListHeader where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil, topInset: CGFloat = 12) {
        self.init(title: title, subtitle: subtitle, topInset: topInset) { EmptyView() }
    }
}

// MARK: - 分组

/// 分组标题（在卡片外面）。
struct SectionLabel<Trailing: View>: View {
    let text: String
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: Space.m) {
            Text(text)
                .font(Type.caption)
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            trailing()
        }
        .padding(.leading, 2)
    }
}

extension SectionLabel where Trailing == EmptyView {
    init(_ text: String) { self.init(text: text) { EmptyView() } }
}

/// 带标题的卡片：标题行（可带图标与右侧动作）+ 分隔线 + 内容。
struct SectionCard<Content: View, Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    var icon: Icon? = nil
    var tint: Color = Palette.accent
    var minHeight: CGFloat? = nil
    var padding: CGFloat = Space.card
    var spacing: CGFloat = Space.m
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var content: () -> Content

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Space.m) {
                if let icon {
                    icon.body(size: 13).foregroundStyle(tint).frame(width: 16)
                }
                Text(title).font(Type.subheading)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(Type.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: Space.s)
                trailing()
            }
            .padding(.bottom, spacing)

            Hairline()

            content()
                .padding(.top, spacing)
        }
        .padding(padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(minHeight: minHeight, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .fill(Palette.raised(scheme))
        )
        .overlay(
            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                .strokeBorder(Palette.cardStroke, lineWidth: 1)
        )
        .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.045), radius: 3, y: 1)
    }
}

extension SectionCard where Trailing == EmptyView {
    init(title: String,
         subtitle: String? = nil,
         icon: Icon? = nil,
         tint: Color = Palette.accent,
         minHeight: CGFloat? = nil,
         padding: CGFloat = Space.card,
         spacing: CGFloat = Space.m,
         @ViewBuilder content: @escaping () -> Content) {
        self.init(title: title, subtitle: subtitle, icon: icon, tint: tint,
                  minHeight: minHeight, padding: padding, spacing: spacing,
                  trailing: { EmptyView() }, content: content)
    }
}

/// 分组卡片：外部小标题 + 内部表单行，设置页统一用它。
struct GroupCard<Content: View>: View {
    let title: String
    var hint: String? = nil
    @ViewBuilder var content: () -> Content

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            SectionLabel(title)
            VStack(alignment: .leading, spacing: 0) { content() }
                .padding(.horizontal, Space.card)
                .padding(.vertical, Space.s)
                .background(
                    RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                        .fill(Palette.raised(scheme))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                        .strokeBorder(Palette.cardStroke, lineWidth: 1)
                )
            if let hint, !hint.isEmpty {
                Text(hint)
                    .font(Type.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.leading, 2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - 表单行
//
// 设置页的核心问题：标签宽度随文字长短变化，开关一列参差不齐。
// 统一成「固定标签列 + 控件列」，从左到右一条线。

struct FormRow<Control: View>: View {
    let label: String
    var hint: String? = nil
    var labelWidth: CGFloat = 132
    @ViewBuilder var control: () -> Control

    var body: some View {
        HStack(alignment: .center, spacing: Space.xl) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(Type.subheading)
                if let hint, !hint.isEmpty {
                    Text(hint)
                        .font(Type.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(width: labelWidth, alignment: .leading)

            control()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 9)
        .frame(minHeight: 40)
    }
}

/// 开关行：文字说明在左，开关定在最右侧，跟系统设置一致。
struct ToggleRow: View {
    let label: String
    var hint: String? = nil
    @Binding var isOn: Bool
    var disabled = false

    var body: some View {
        HStack(alignment: .center, spacing: Space.xl) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(Type.subheading)
                if let hint, !hint.isEmpty {
                    Text(hint)
                        .font(Type.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: Space.l)
            Toggle("", isOn: $isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
                .disabled(disabled)
        }
        .padding(.vertical, 9)
        .frame(minHeight: 40)
        .opacity(disabled ? 0.5 : 1)
    }
}

/// 行间分隔线：与卡片内边距对齐，不顶到卡片边缘。
struct RowDivider: View {
    var inset: CGFloat = 0
    var body: some View {
        Rectangle()
            .fill(Palette.hairline)
            .frame(height: 1)
            .padding(.leading, inset)
    }
}

// MARK: - 小部件

struct Hairline: View {
    var body: some View {
        Rectangle().fill(Palette.hairline).frame(height: 1)
    }
}

/// 卡片右上角的小动作：文字 + 箭头 + 悬停底色。
/// 原来这里是裸的蓝色文字，看不出能不能点；做成胶囊就明确了。
struct CardAction: View {
    let text: String
    var icon: Icon? = nil
    let action: () -> Void

    @State private var hot = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.xxs) {
                if let icon { icon.body(size: 9) }
                Text(text).font(Type.caption)
                Icon.chevron.body(size: 8)
            }
            .foregroundStyle(Palette.accent)
            .padding(.horizontal, Space.s)
            .frame(height: 20)
            .background(Capsule().fill(Palette.accent.opacity(hot ? 0.16 : 0.09)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hot = $0 }
    }
}

/// 小标签：平台名、条数、状态。
struct Chip: View {
    let text: String
    var tint: Color? = nil
    var filled = true

    var body: some View {
        Text(text)
            .font(Type.micro)
            .foregroundStyle(tint ?? Color.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Capsule().fill(filled
                    ? (tint ?? Color.primary).opacity(0.10)
                    : Color.clear)
            )
    }
}

/// 圆形数字角标。
struct CountBadge: View {
    let count: Int
    var tint: Color = Palette.danger

    var body: some View {
        Text("\(min(count, 99))")
            .font(Type.micro)
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .frame(minWidth: 16, minHeight: 15)
            .background(Capsule().fill(tint))
    }
}

/// 图标按钮：统一 26×26 点击区与悬停底色。
struct IconButton: View {
    let icon: Icon
    var size: CGFloat = 13
    var help: String = ""
    var active = false
    let action: () -> Void

    @State private var hot = false

    var body: some View {
        Button(action: action) {
            icon.body(size: size)
                .foregroundStyle(active ? Palette.accent : Color.secondary)
                .frame(width: 26, height: 26)
                .background(
                    RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                        .fill(hot ? Color.primary.opacity(0.08) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hot = $0 }
        .help(help)
    }
}

/// 进度/占用条。
struct MeterBar: View {
    let label: String
    let value: Double
    let text: String
    var tint: Color = Palette.accent
    var height: CGFloat = 5

    var body: some View {
        VStack(spacing: Space.s) {
            HStack(spacing: Space.m) {
                Text(label).font(Type.caption).foregroundStyle(.secondary)
                Spacer(minLength: Space.xs)
                Text(text).font(Type.caption).foregroundStyle(.primary)
                    .monospacedDigit()
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.07))
                    Capsule()
                        .fill(value > 0.85 ? Palette.danger : tint)
                        .frame(width: max(3, geo.size.width * min(max(value, 0), 1)))
                }
            }
            .frame(height: height)
        }
    }
}

/// 空态：图标 + 一句话 + 一句说明 + 可选动作。
struct EmptyState<Action: View>: View {
    let icon: Icon
    let title: String
    var detail: String? = nil
    @ViewBuilder var action: () -> Action

    var body: some View {
        VStack(spacing: Space.l) {
            ZStack {
                Circle().fill(Color.primary.opacity(0.05)).frame(width: 56, height: 56)
                icon.body(size: 22).foregroundStyle(.tertiary)
            }
            VStack(spacing: Space.xs) {
                Text(title).font(Type.subheading).foregroundStyle(.primary)
                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(Type.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            action()
        }
        .frame(maxWidth: 360)
        .frame(maxWidth: .infinity)
    }
}

extension EmptyState where Action == EmptyView {
    init(icon: Icon, title: String, detail: String? = nil) {
        self.init(icon: icon, title: title, detail: detail) { EmptyView() }
    }
}

/// 提示条：不是错误，也不该用弹窗打断。
struct Callout: View {
    let text: String
    var icon: Icon = .info
    var tint: Color = Palette.info

    var body: some View {
        HStack(alignment: .top, spacing: Space.m) {
            icon.body(size: 12).foregroundStyle(tint).padding(.top, 1)
            Text(text)
                .font(Type.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Space.l)
        .padding(.vertical, Space.m)
        .background(
            RoundedRectangle(cornerRadius: Radius.tile, style: .continuous)
                .fill(tint.opacity(0.09))
        )
    }
}

/// 分段控件：列表头、详情头都用同一种。
struct SegmentBar: View {
    let items: [String]
    let index: Int
    var compact = false
    var onSelect: (Int) -> Void

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(items.enumerated()), id: \.offset) { i, label in
                Button {
                    guard i != index else { return }
                    onSelect(i)
                } label: {
                    Text(label)
                        .font(.system(size: 12, weight: i == index ? .semibold : .regular))
                        .foregroundStyle(i == index ? Color.primary : Color.secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                                .fill(i == index ? Palette.raised(scheme) : Color.clear)
                                .shadow(color: .black.opacity(i == index ? 0.08 : 0),
                                        radius: i == index ? 1.5 : 0, y: 0.5)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                .fill(Palette.inset(scheme))
        )
        .padding(.horizontal, compact ? Space.l : Space.l)
    }
}
