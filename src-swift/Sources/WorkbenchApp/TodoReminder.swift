import Foundation
import AppKit
import UserNotifications

/// 待办到期提醒。
///
/// 之前待办只有「逾期变红」，从不主动提醒——实测一条到期两周的待办一直躺着。
/// 这里补两条通道，互相兜底：
/// 1. **定点提醒**：每条未完成待办按 `due` 预约一条本地通知（App 关掉也会响）；
/// 2. **启动补发**：启动时发现有已逾期的，当天只补一条汇总（不逐条轰炸）。
///
/// 约束：通知只能在 .app bundle 里用（裸二进制拿不到 bundle proxy），
/// 与 `NotifyService` 同一套判断；不满足时静默降级，不影响主流程。
@MainActor
final class TodoReminder {
    static let shared = TodoReminder()

    /// 逾期汇总每天最多一条，记录上一次发送的日期（yyyy-MM-dd）。
    private static let overdueDayKey = "todo.overdue.notifiedDay"
    private static let identifierPrefix = "todo."

    /// 用户可在「设置 → 协作与提醒」关掉；关掉后不再排程也不再补发。
    private var enabled: Bool {
        UserDefaults.standard.object(forKey: "todo.notify") as? Bool ?? true
    }

    private var center: UNUserNotificationCenter? {
        guard enabled, Bundle.main.bundleURL.pathExtension == "app" else { return nil }
        return UNUserNotificationCenter.current()
    }

    /// 重新排程：先算出「应该存在的提醒」，再删掉多余的，最后补缺。
    ///
    /// 全量重排而不是增量追加，是因为改期 / 取消完成 / 删除都只保证「当前状态」，
    /// 增量维护极容易留下幽灵提醒（任务都删了半夜还弹）。
    func reschedule(_ raw: [TodoItem]) {
        guard let center = center else { return }

        let items = raw.filter { $0.deletedAt == nil && !$0.done }
        let now = Date()
        var wanted: [String: (TodoItem, Date)] = [:]
        for item in items {
            guard let due = TodoDue.parse(item.due) else { continue }
            // 超过 60 天的先不排：本地通知队列有上限，远期任务到时候会重排。
            guard due.timeIntervalSince(now) > 5, due.timeIntervalSince(now) < 60 * 86400 else { continue }
            wanted[Self.identifierPrefix + item.id] = (item, due)
        }

        center.getPendingNotificationRequests { pending in
            let stale = pending
                .map(\.identifier)
                .filter { $0.hasPrefix(Self.identifierPrefix) && !$0.hasPrefix(Self.identifierPrefix + "overdue") }
                .filter { wanted[$0] == nil }
            if !stale.isEmpty {
                center.removePendingNotificationRequests(withIdentifiers: stale)
            }

            for (identifier, pair) in wanted {
                let (item, due) = pair
                let content = UNMutableNotificationContent()
                content.title = "待办到期"
                content.body = item.title
                content.sound = .default
                content.threadIdentifier = "todo"
                content.userInfo = ["todoId": item.id]

                let interval = max(due.timeIntervalSinceNow, 1)
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval: interval, repeats: false)
                center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
            }
            NSLog("WORKBENCH_TODO_SCHEDULED n=\(wanted.count)")
        }
    }

    /// 启动补发：有逾期且今天还没提醒过，就发一条汇总。
    /// 返回逾期条数，界面可直接用它显示角标。
    @discardableResult
    func notifyOverdueIfNeeded(_ raw: [TodoItem]) -> Int {
        let now = Date()
        let overdue = raw.filter {
            $0.deletedAt == nil && !$0.done && (TodoDue.parse($0.due).map { $0 < now } ?? false)
        }
        guard !overdue.isEmpty else { return 0 }

        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        let today = fmt.string(from: now)
        let last = UserDefaults.standard.string(forKey: Self.overdueDayKey) ?? ""
        guard last != today else { return overdue.count }
        // 拿不到通知中心（非 .app 运行）时不要标记「今天已提醒」，否则会白白吞掉一整天。
        guard let center = center else { return overdue.count }

        let content = UNMutableNotificationContent()
        content.title = "有 \(overdue.count) 项待办已逾期"
        content.body = overdue.prefix(3).map(\.title).joined(separator: "、")
            + (overdue.count > 3 ? " 等" : "")
        content.sound = .default
        content.threadIdentifier = "todo"
        // 启动就弹会盖住首屏，留 8 秒让界面先落定。
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 8, repeats: false)
        center.add(UNNotificationRequest(identifier: Self.identifierPrefix + "overdue",
                                        content: content,
                                        trigger: trigger)) { error in
            // 只有真的排进队列才记「今天提醒过」；权限被拒时下次仍会尝试。
            if let error {
                NSLog("WORKBENCH_TODO_OVERDUE_FAIL \(error.localizedDescription)")
            } else {
                UserDefaults.standard.set(today, forKey: Self.overdueDayKey)
                NSLog("WORKBENCH_TODO_OVERDUE n=\(overdue.count)")
            }
        }
        return overdue.count
    }
}
