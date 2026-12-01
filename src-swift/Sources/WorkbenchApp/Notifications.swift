import Foundation
import AppKit
import UserNotifications

/// 系统通知：收到非当前会话的消息时弹横幅。
///
/// 用 `UNUserNotificationCenter`（macOS 10.14+ 的标准通道）。
/// ad-hoc 签名的本地 App 也能用，但必须跑在 .app bundle 里——裸二进制调用
/// `UNUserNotificationCenter.current()` 会因拿不到 bundle proxy 抛异常，
/// 所以这里先判断运行形态，非 bundle 时直接降级为「Dock 图标跳动 + 提示音」。
final class NotifyService: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotifyService()

    /// 用户在设置里开关。
    static let enabledKey = "chat.notify"

    private var center: UNUserNotificationCenter?
    private var authorized = false
    private var prepared = false

    var enabled: Bool {
        UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true
    }

    // MARK: - 初始化

    /// 首次启动申请权限。用户拒绝后不再重复弹窗（系统也只允许问一次）。
    func prepare() {
        guard !prepared else { return }
        prepared = true
        guard Bundle.main.bundleURL.pathExtension == "app" else { return }
        let c = UNUserNotificationCenter.current()
        c.delegate = self
        center = c
        c.requestAuthorization(options: [.alert, .sound]) { [weak self] granted, error in
            self?.authorized = granted
            if let error = error {
                NSLog("WORKBENCH_NOTIFY_AUTH_ERROR \(error.localizedDescription)")
            }
        }
    }

    /// 当前是否已获授权（设置页展示用）。
    var isAuthorized: Bool { authorized }

    // MARK: - 发送

    /// 弹一条通知。同一会话复用同一个 identifier，避免刷屏堆叠。
    func notify(title: String, body: String, conversationId: String) {
        guard enabled else { return }

        // 应用在前台时由应用内浮条提示（见 Store.toast），这里不重复打扰。
        if NSApp.isActive {
            NSApp.requestUserAttention(.informationalRequest)
            return
        }

        // 系统通知拿不到授权时（ad-hoc 签名未在 LaunchServices 登记的常见情况），
        // 用「提示音 + Dock 图标跳动 + 角标」兜底，保证不会漏消息。
        NSSound(named: "Glass")?.play()
        NSApp.requestUserAttention(.criticalRequest)

        guard let center = center, authorized else { return }

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.threadIdentifier = conversationId

        let req = UNNotificationRequest(
            identifier: "msg-" + conversationId,
            content: content,
            trigger: nil
        )
        center.add(req) { error in
            if let error = error {
                NSLog("WORKBENCH_NOTIFY_ADD_ERROR \(error.localizedDescription)")
            }
        }
    }

    /// 订阅有新内容时的一次性提示（不用 conversationId，点了进内容页）。
    func notifyFeed(count: Int, sample: String) {
        let on = UserDefaults.standard.object(forKey: "feeds.notify") as? Bool ?? true
        guard on, count > 0 else { return }
        NSSound(named: "Glass")?.play()
        guard let center = center, authorized else {
            NSApp.requestUserAttention(.informationalRequest)
            return
        }
        let content = UNMutableNotificationContent()
        content.title = "订阅更新 \(count) 条"
        content.body = sample
        content.sound = .default
        content.threadIdentifier = "feeds"
        center.add(UNNotificationRequest(identifier: "feeds-new",
                                         content: content,
                                         trigger: nil))
    }

    // MARK: - UNUserNotificationCenterDelegate

    /// 前台也允许展示横幅（否则系统默认静默）。
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    /// 点通知后激活 App（会话切换由 Store 通过通知名处理）。
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let thread = response.notification.request.content.threadIdentifier
        if thread == "feeds" {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .switchTab, object: RailTab.entertainment)
            }
        } else if !thread.isEmpty {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .openConversationFromNotify, object: thread)
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        completionHandler()
    }
}

extension Notification.Name {
    static let openConversationFromNotify = Notification.Name("openConversationFromNotify")
}
