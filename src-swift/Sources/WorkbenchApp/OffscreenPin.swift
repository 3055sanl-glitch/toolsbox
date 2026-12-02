import AppKit

// MARK: - 离屏宿主窗口的「钉子」

// 离屏 WebView 宿主窗口放在屏幕外的负坐标上。以前只钉一次：
// 主窗口进出全屏（或空间切换）时，macOS 会重新排布窗口，
// 这类负坐标的无边框窗口会被「钳」回可视区域 —— 于是小红书/抖音的网页
// 以一个点不动（鼠标穿透）、也没有标题栏的窗口出现在桌面上，
// 只能杀掉 app 才能关掉。这里的职责就一件：被挪动就立刻送回屏幕外。

@MainActor
enum OffscreenPin {
    /// 屏幕外的锚点（两个屏幕外都要够远，避免多屏拼接时的「负屏」）。
    static let anchor = NSPoint(x: -8000, y: -8000)

    /// 把窗口放到锚点并挂上监听：进出全屏、屏幕参数变化、被拖动，都拉回锚点。
    static func attach(_ win: NSWindow) {
        win.setFrameOrigin(anchor)

        let center = NotificationCenter.default
        let names = [NSWindow.didMoveNotification,
                     NSWindow.didEndLiveResizeNotification,
                     NSApplication.didChangeScreenParametersNotification,
                     NSApplication.didChangeOcclusionStateNotification]
        for name in names {
            center.addObserver(forName: name, object: win, queue: .main) { _ in
                MainActor.assumeIsolated {
                    guard win.frame.origin != anchor else { return }
                    win.setFrameOrigin(anchor)
                }
            }
        }
    }
}
