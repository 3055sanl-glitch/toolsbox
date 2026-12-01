import SwiftUI
import AppKit

/// 背景材质类型。
enum GlassKind {
    /// 侧边栏（全高，贴在窗口左缘）。
    case sidebar
    /// 窗口底色。
    case window
    /// 悬浮元件：输入框、卡片、弹层。
    case floating
}

/// macOS 26（Tahoe）的原生 Liquid Glass 背板。
///
/// App 用 macOS 15 SDK 编译，拿不到 `glassEffect()`；
/// 这里在运行时探测 `NSGlassEffectView`，存在就用真玻璃，
/// 不存在（macOS 14/15）回退到 `NSVisualEffectView` 的系统材质。
struct GlassSurface: NSViewRepresentable {
    var kind: GlassKind = .floating
    var cornerRadius: CGFloat = 0
    var tint: NSColor? = nil

    func makeNSView(context: Context) -> GlassHostView {
        let v = GlassHostView()
        v.apply(kind: kind, cornerRadius: cornerRadius, tint: tint)
        return v
    }

    func updateNSView(_ nsView: GlassHostView, context: Context) {
        nsView.apply(kind: kind, cornerRadius: cornerRadius, tint: tint)
    }
}

/// 承载玻璃层并负责在两种实现间切换。
final class GlassHostView: NSView {
    private var current: NSView?
    private var currentKey: String = ""

    /// macOS 26 是否提供原生玻璃视图。
    static let hasNativeGlass: Bool = NSClassFromString("NSGlassEffectView") != nil

    /// 系统开启「降低透明度」时不应使用玻璃。
    static var reduceTransparency: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil } // 纯背景，不拦截点击

    func apply(kind: GlassKind, cornerRadius: CGFloat, tint: NSColor?) {
        let key = "\(kind)-\(Int(cornerRadius))-\(tint.map { "\($0.hashValue)" } ?? "nil")-\(Self.reduceTransparency)"
        guard key != currentKey else { return }
        currentKey = key

        current?.removeFromSuperview()

        if Self.reduceTransparency {
            current = makeOpaque(kind: kind, cornerRadius: cornerRadius)
        } else if let glass = Self.makeGlass(kind: kind, cornerRadius: cornerRadius, tint: tint) {
            current = glass
        } else {
            current = makeVisualEffect(kind: kind, cornerRadius: cornerRadius)
        }

        guard let v = current else { return }
        v.translatesAutoresizingMaskIntoConstraints = false
        addSubview(v)
        NSLayoutConstraint.activate([
            v.leadingAnchor.constraint(equalTo: leadingAnchor),
            v.trailingAnchor.constraint(equalTo: trailingAnchor),
            v.topAnchor.constraint(equalTo: topAnchor),
            v.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    // MARK: - 原生玻璃

    private static func makeGlass(kind: GlassKind, cornerRadius: CGFloat, tint: NSColor?) -> NSView? {
        guard hasNativeGlass,
              let cls = NSClassFromString("NSGlassEffectView") as? NSView.Type else { return nil }
        let v = cls.init(frame: .zero)
        // cornerRadius / tintColor 通过 KVC 设置，避免依赖 SDK 里的属性声明。
        if v.responds(to: NSSelectorFromString("setCornerRadius:")) {
            v.setValue(NSNumber(value: Double(cornerRadius)), forKey: "cornerRadius")
        }
        if let tint = tint, v.responds(to: NSSelectorFromString("setTintColor:")) {
            v.setValue(tint, forKey: "tintColor")
        }
        // 玻璃视图要求有一个内容视图才能正确布局。
        if v.responds(to: NSSelectorFromString("setContentView:")) {
            v.setValue(NSView(frame: .zero), forKey: "contentView")
        }
        v.wantsLayer = true
        v.layer?.cornerRadius = cornerRadius
        v.layer?.masksToBounds = cornerRadius > 0
        return v
    }

    // MARK: - 回退：视觉特效视图

    private func makeVisualEffect(kind: GlassKind, cornerRadius: CGFloat) -> NSView {
        let v = NSVisualEffectView()
        switch kind {
        case .sidebar:
            v.material = .sidebar
            v.blendingMode = .withinWindow
        case .window:
            v.material = .contentBackground
            v.blendingMode = .withinWindow
        case .floating:
            v.material = .popover
            v.blendingMode = .withinWindow
        }
        v.state = .active
        v.wantsLayer = true
        if cornerRadius > 0 {
            v.layer?.cornerRadius = cornerRadius
            v.layer?.masksToBounds = true
            v.layer?.cornerCurve = .continuous
        }
        return v
    }

    // MARK: - 回退：不透明

    private func makeOpaque(kind: GlassKind, cornerRadius: CGFloat) -> NSView {
        let v = NSView()
        v.wantsLayer = true
        switch kind {
        case .sidebar:
            v.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        case .window:
            v.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        case .floating:
            v.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        }
        if cornerRadius > 0 {
            v.layer?.cornerRadius = cornerRadius
            v.layer?.masksToBounds = true
            v.layer?.cornerCurve = .continuous
        }
        return v
    }
}

// MARK: - 窗口外观

/// 把窗口配置成 macOS 26 的「无标题栏 + 全高侧边栏 + 半透明」形态。
///
/// 用 `viewDidMoveToWindow` 而不是 async：视图刚创建时 window 还是 nil，
/// 之前的 async 写法偶尔拿不到窗口，导致最小尺寸、标题栏样式没生效。
struct WindowChrome: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { ChromeView(frame: .zero) }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

final class ChromeView: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let w = window else { return }
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.styleMask.insert(.fullSizeContentView)
        w.titlebarSeparatorStyle = .none
        w.isMovableByWindowBackground = false
        // 内容区保持不透明，只有侧边栏做玻璃层——保证正文可读性。
        w.backgroundColor = .windowBackgroundColor
        w.isOpaque = true
        w.hasShadow = true
        w.appearance = nil

        // 兜底最小尺寸：窗口被系统恢复到很窄时，三栏会被挤出边界（侧边栏看不见）。
        w.minSize = NSSize(width: 900, height: 580)
        if w.frame.width < 900 || w.frame.height < 580 {
            var f = w.frame
            f.size.width = max(f.width, 900)
            f.size.height = max(f.height, 580)
            w.setFrame(f, display: true)
        }

        // 验收用：--w=1280 --h=800 直接指定窗口尺寸，用来核对多档宽度的排版。
        if let rawW = LaunchConfig.value("w"), let width = Double(rawW) {
            let height = Double(LaunchConfig.value("h") ?? "") ?? 800
            // setFrame 会被随后到来的窗口状态恢复覆盖，所以等一轮再钉一次。
            for delay in [0.0, 0.12, 0.35] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak w] in
                    guard let w else { return }
                    var f = w.frame
                    f.size = NSSize(width: width, height: height)
                    w.setFrame(f, display: true)
                }
            }
        }
    }
}

extension View {
    /// 挂在根视图上，应用窗口外观。
    func windowChrome() -> some View {
        background(WindowChrome().frame(width: 0, height: 0))
    }
}
