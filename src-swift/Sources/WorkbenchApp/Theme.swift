import SwiftUI
import AppKit

// MARK: - 尺寸令牌
//
// v0.6.18 设计系统。规则只有三条：
// ① 间距只从 4 的倍数里取（2 除外，那是描边补偿）；
// ② 字号只有 8 档，正文 13、次要 11、注释 10；
// ③ 圆角只有 5 档：胶囊 6 / 控件 8 / 方块 10 / 卡片 14 / 面板 18。
// 之前散落 26 种字号、13 种内边距，是"看起来乱"的主要来源。

/// 间距阶梯。命名按用途记忆：s=6 m=8 l=12 xl=16 xxl=24。
enum Space {
    static let xxs: CGFloat = 2
    static let xs: CGFloat = 4
    static let s: CGFloat = 6
    static let m: CGFloat = 8
    static let l: CGFloat = 12
    static let xl: CGFloat = 16
    static let xxl: CGFloat = 24
    static let xxxl: CGFloat = 32

    /// 页面左右留白（宽屏 28 / 窄屏 20，见 Layout）。
    static let page: CGFloat = 28
    /// 分组之间的垂直间距。
    static let section: CGFloat = 22
    /// 卡片内边距。
    static let card: CGFloat = 16
}

/// 圆角阶梯。
enum Radius {
    static let chip: CGFloat = 6
    static let control: CGFloat = 8
    static let tile: CGFloat = 10
    static let card: CGFloat = 14
    static let panel: CGFloat = 18
}

/// 全站尺寸常量。保留原有名字，值收敛到同一套阶梯。
enum Metric {
    /// 左侧导航栏宽度（宽屏态）。窄屏由 Layout 收到 64 的图标条。
    static let railWidth: CGFloat = 184
    static let railButtonW: CGFloat = 168
    static let railButtonH: CGFloat = 36
    /// 隐藏标题栏后为窗口红绿灯预留的顶部内边距。
    static let titlebarInset: CGFloat = 46

    static let listMin: CGFloat = 248
    static let listIdeal: CGFloat = 300
    static let listMax: CGFloat = 380

    static let headerH: CGFloat = 58
    /// 标准行高：列表行、表单行都用它对齐。
    static let rowH: CGFloat = 56
    /// 紧凑行高：卡片内的小行。
    static let rowCompact: CGFloat = 32

    static let rScreen: CGFloat = Radius.panel
    static let rCard: CGFloat = Radius.card
    static let rField: CGFloat = Radius.control
    static let rBubble: CGFloat = 16
}

// MARK: - 颜色令牌

enum Palette {
    static var accent: Color { .accentColor }

    /// 内容画布底色。
    /// 不能用 `.windowBackgroundColor` 这类动态系统色——在 vibrancy 上下文里
    /// 它会被当作"可透"颜色渲染，导致壁纸透到正文上。这里给显式不透明 RGB。
    static func canvas(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.110, green: 0.110, blue: 0.118)
            : Color(red: 0.945, green: 0.945, blue: 0.953)
    }

    /// 侧边栏底色（玻璃回退时用）。
    static func sidebar(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.082, green: 0.082, blue: 0.090)
            : Color(red: 0.918, green: 0.918, blue: 0.929)
    }

    /// 中栏列表底色：比正文略暗，形成层次。
    static func list(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.094, green: 0.094, blue: 0.102)
            : Color(red: 0.961, green: 0.961, blue: 0.969)
    }

    /// 正文区底色：三栏里最亮，承载内容。
    static func content(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.137, green: 0.137, blue: 0.145)
            : Color(red: 1.0, green: 1.0, blue: 1.0)
    }

    /// 卡片表面：比画布抬一层。用实色而不是材质——
    /// 材质在深色下几乎与画布同值，卡片边界全靠描边撑，读起来"糊成一片"。
    static func raised(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.172, green: 0.172, blue: 0.184)
            : Color.white
    }

    /// 卡内凹槽（输入框、进度条底、分段控件底）。
    static func inset(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.05)
            : Color.black.opacity(0.045)
    }

    /// 侧边栏玻璃的着色，让玻璃在不同壁纸下也稳定。
    static func railTint(_ scheme: ColorScheme) -> NSColor {
        scheme == .dark
            ? NSColor(calibratedWhite: 0.0, alpha: 0.22)
            : NSColor(calibratedWhite: 1.0, alpha: 0.30)
    }

    /// 自己的气泡：强调色渐变。
    static var mineBubble: LinearGradient {
        LinearGradient(
            colors: [Color.accentColor, Color.accentColor.opacity(0.82)],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    /// 对方气泡。
    static var peerBubble: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(calibratedWhite: 1.0, alpha: 0.10)
                : NSColor(calibratedWhite: 1.0, alpha: 0.78)
        })
    }

    /// 细分隔线，比系统 separator 更轻。
    static var hairline: Color { Color.primary.opacity(0.07) }

    /// 卡片描边。
    static var cardStroke: Color { Color.primary.opacity(0.075) }

    /// 选中态底色（侧边栏列表行）。
    static var selectionFill: Color { Color.accentColor.opacity(0.13) }

    static let online = Color(red: 0.20, green: 0.82, blue: 0.36)
    static let warn = Color(red: 1.00, green: 0.62, blue: 0.16)
    /// 有待办/逾期这类需要被看见的红色标记。
    static let danger = Color(red: 0.92, green: 0.26, blue: 0.28)
    /// 信息蓝（与强调色区分，用于"提示"而非"可点"）。
    static let info = Color(red: 0.24, green: 0.56, blue: 0.98)
    /// 辅助色：让工具图标之间靠颜色也能分开，不必读字。
    static let mint = Color(red: 0.16, green: 0.68, blue: 0.62)
    static let violet = Color(red: 0.55, green: 0.44, blue: 0.92)
}

// MARK: - 字体阶梯
//
// 只有 8 档。层级靠"字号 + 字重 + 颜色"三者配合，而不是靠半磅的微差。

enum Type {
    /// 26：中枢问候这类只有一处的展示字。
    static let display = Font.system(size: 26, weight: .semibold)
    /// 20：页面标题。
    static let title = Font.system(size: 20, weight: .semibold)
    /// 15：区块标题（卡片标题、面板标题）。
    static let heading = Font.system(size: 15, weight: .semibold)
    /// 13 medium：强调正文（行标题、按钮）。
    static let subheading = Font.system(size: 13, weight: .medium)
    /// 13：正文。
    static let body = Font.system(size: 13)
    /// 12：正文次要（说明、摘要）。
    static let callout = Font.system(size: 12)
    /// 11：元信息（时间、计数、路径）。
    static let caption = Font.system(size: 11)
    /// 10：角标、单位、极小注脚。
    static let micro = Font.system(size: 10, weight: .medium)
    /// 数字：等宽圆体，避免数字跳动时宽度变化。
    static let number = Font.system(size: 24, weight: .semibold, design: .rounded)
    static let numberSmall = Font.system(size: 13, weight: .semibold, design: .rounded)
    static let mono = Font.system(size: 11, design: .monospaced)
}

/// 兼容旧调用点的别名（逐步替换为 Type.*）。
enum Typography {
    static let pageTitle = Type.title
    static let paneTitle = Type.heading
    static let section = Type.caption
    static let body = Type.body
    static let bodyStrong = Type.subheading
    static let caption = Type.caption
    static let micro = Type.micro
    static let number = Font.system(size: 17, weight: .semibold, design: .rounded)
    static let numberSmall = Type.numberSmall
}

// MARK: - 通用修饰器

/// 卡片容器：实色表面 + 细描边 + 极轻投影。
struct CardStyle: ViewModifier {
    var radius: CGFloat = Radius.card
    var padding: CGFloat = Space.card
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Palette.raised(scheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Palette.cardStroke, lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(scheme == .dark ? 0.0 : 0.04), radius: 3, y: 1)
    }
}

extension View {
    func card(radius: CGFloat = Radius.card, padding: CGFloat = Space.card) -> some View {
        modifier(CardStyle(radius: radius, padding: padding))
    }

    /// 统一的「无背景」按钮样式，配合 .contentShape 使用。
    func plainHit(_ shape: some Shape) -> some View {
        contentShape(shape)
    }

    /// 数字变化时做一次滚动替换（macOS 14 起可用）：
    /// 采样类数据每秒都在变，硬切会闪，滚一下既跟手又不吵。
    func numericRoll(value: Double) -> some View {
        contentTransition(.numericText(value: value))
            .animation(.snappy(duration: 0.22), value: value)
    }

    /// 页面横向内边距：随窗口宽度收放。
    func pagePadding(_ layout: Layout) -> some View {
        padding(.horizontal, layout.pagePad)
    }
}

// MARK: - 文本样式

extension Text {
    func paneTitle() -> Text { font(Type.heading) }
    func sectionTitle() -> Text { font(Type.subheading) }
    func meta() -> Text { font(Type.caption) }
}

// MARK: - 主题（外观模式）

/// 主题切换：跟随系统 / 白天 / 黑夜。
/// 走 `NSApp.appearance` 整 App 生效——所有语义色（`Color.primary`、材质、
/// 动态 NSColor）都会跟随，不需要逐视图改。
enum AppearanceMode: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: String { rawValue }

    var label: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "白天"
        case .dark: return "黑夜"
        }
    }

    var symbol: String {
        switch self {
        case .system: return "gearshape.circle"
        case .light: return "sun.max"
        case .dark: return "moon"
        }
    }

    func apply() {
        switch self {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    static let storageKey = "appearance.mode"

    static var stored: AppearanceMode {
        AppearanceMode(rawValue: UserDefaults.standard.string(forKey: storageKey) ?? "") ?? .system
    }

    /// 启动时恢复上次选择。
    static func applyStored() { stored.apply() }
}

// MARK: - 动画

enum Motion {
    /// 轻快弹簧：列表选中、胶囊切换这类小位移。
    static let snap = Animation.spring(response: 0.28, dampingFraction: 0.86)
    /// 柔和过渡：显隐、透明度、小面积渐变。
    static let soft = Animation.easeInOut(duration: 0.18)
    /// 平滑弹性：卡片成型、面板出入这类大面积形变（比 easeInOut 更跟手）。
    static let smooth = Animation.spring(response: 0.34, dampingFraction: 0.9, blendDuration: 0.08)
    /// 布局重排：小组件换跨度 / 增删排序时的整片位移，稍慢一拍、收得干净。
    static let layout = Animation.spring(response: 0.38, dampingFraction: 0.88, blendDuration: 0.1)
}

// MARK: - 自适应布局参数
//
// 窗口宽度分三档，一套参数驱动栏宽、留白、列表列宽与网格列数：
//   紧凑 < 1080：左栏收成 64 图标条，列表 248，页面留白 20
//   标准 < 1440：左栏 184，列表 300，留白 28
//   宽屏 ≥ 1440：左栏 200，列表 320，留白 32，正文限宽 1120

struct Layout: Equatable {
    var windowWidth: CGFloat = 1280

    var isCompact: Bool { windowWidth < 1080 }
    var isWide: Bool { windowWidth >= 1440 }

    /// 侧栏固定为「纯图标竖列」：图标比文字省 2/3 宽度，正文能多放一列卡片。
    var railWidth: CGFloat { isCompact ? 56 : 64 }

    var listWidth: CGFloat {
        if isCompact { return 248 }
        return isWide ? 320 : 300
    }

    var pagePad: CGFloat {
        if isCompact { return 20 }
        return isWide ? 32 : 28
    }

    /// 正文最大阅读宽度：再宽行就太长，眼睛要来回扫。
    var contentMax: CGFloat { isWide ? 1120 : 980 }

    /// 卡片网格最小列宽。
    var cardMin: CGFloat { isCompact ? 260 : 300 }

    var gap: CGFloat { isCompact ? Space.l : Space.xl }
}

private struct LayoutKey: EnvironmentKey {
    static let defaultValue = Layout()
}

extension EnvironmentValues {
    var layout: Layout {
        get { self[LayoutKey.self] }
        set { self[LayoutKey.self] = newValue }
    }
}

// MARK: - 开发期启动参数

/// 仅用于开发期逐页截图验收：
/// 环境变量 `WB_TAB=settings`，或启动参数 `--tab=settings`。
/// 生产环境两者都不存在时返回 nil，行为与正式版一致。
enum LaunchConfig {
    static func value(_ name: String) -> String? {
        if let env = ProcessInfo.processInfo.environment["WB_" + name.uppercased()], !env.isEmpty {
            return env
        }
        let prefix = "--\(name)="
        for arg in CommandLine.arguments where arg.hasPrefix(prefix) {
            return String(arg.dropFirst(prefix.count))
        }
        return nil
    }

    static func flag(_ name: String) -> Bool {
        if ProcessInfo.processInfo.environment["WB_" + name.uppercased()] == "1" { return true }
        return CommandLine.arguments.contains("--\(name)")
    }

    /// 命令行里带了任意 `--xxx` 参数（验收钩子）。这类启动不参与单实例检查。
    static var anyFlag: Bool {
        CommandLine.arguments.dropFirst().contains { $0.hasPrefix("--") }
    }
}
