import SwiftUI
import UniformTypeIdentifiers

/// 工具面板的布局偏好：自定义顺序、隐藏项、宫格/列表视图。
///
/// 全部落在 `UserDefaults`：`mini.order` / `mini.hidden` / `mini.listMode`，
/// 重启后保持；新版本新增工具时自动补到末尾，不会因为旧数据缺项而消失。
final class MiniLayout: ObservableObject {
    static let shared = MiniLayout()

    @Published private(set) var order: [MiniPage]
    @Published private(set) var hidden: Set<MiniPage>
    /// 拖拽中的页面，供 DropDelegate 计算目标位置。
    @Published var dragging: MiniPage?

    @Published var listMode: Bool {
        didSet { defaults.set(listMode, forKey: Self.listModeKey) }
    }

    private let defaults = UserDefaults.standard
    private static let orderKey = "mini.order"
    private static let hiddenKey = "mini.hidden"
    private static let listModeKey = "mini.listMode"

    private init() {
        let savedOrder = (defaults.array(forKey: Self.orderKey) as? [String]) ?? []
        var result: [MiniPage] = savedOrder.compactMap { MiniPage(rawValue: $0) }
        // 补上新增的、以及被删掉过的项，保证不丢页面。
        for page in MiniPage.allCases where !result.contains(page) {
            result.append(page)
        }
        order = result

        let savedHidden = (defaults.array(forKey: Self.hiddenKey) as? [String]) ?? []
        hidden = Set(savedHidden.compactMap { MiniPage(rawValue: $0) })
        listMode = defaults.bool(forKey: Self.listModeKey)
    }

    /// 实际展示的页面（按自定义顺序，去掉隐藏项）。
    var visible: [MiniPage] {
        order.filter { !hidden.contains($0) }
    }

    /// 被隐藏的页面（管理面板里可以恢复）。
    var hiddenPages: [MiniPage] {
        order.filter { hidden.contains($0) }
    }

    func isHidden(_ page: MiniPage) -> Bool {
        hidden.contains(page)
    }

    func toggleHidden(_ page: MiniPage) {
        if hidden.contains(page) {
            hidden.remove(page)
        } else {
            // 至少留一个，否则宫格会空掉。
            guard visible.count > 1 else { return }
            hidden.insert(page)
        }
        persistHidden()
    }

    func move(from source: MiniPage, to target: MiniPage) {
        guard source != target,
              let from = order.firstIndex(of: source),
              let to = order.firstIndex(of: target) else { return }
        withAnimation(Motion.soft) {
            var next = order
            let item = next.remove(at: from)
            next.insert(item, at: to)
            order = next
        }
        persistOrder()
    }

    /// 上下移动一格（拖拽之外的兜底操作方式）。
    func step(_ page: MiniPage, by delta: Int) {
        guard let idx = order.firstIndex(of: page) else { return }
        let target = idx + delta
        guard target >= 0, target < order.count else { return }
        withAnimation(Motion.soft) {
            var next = order
            next.swapAt(idx, target)
            order = next
        }
        persistOrder()
    }

    func reset() {
        withAnimation(Motion.soft) {
            order = MiniPage.allCases
            hidden = []
            listMode = false
        }
        persistOrder()
        persistHidden()
    }

    private func persistOrder() {
        defaults.set(order.map(\.rawValue), forKey: Self.orderKey)
    }

    private func persistHidden() {
        defaults.set(hidden.map(\.rawValue), forKey: Self.hiddenKey)
    }
}

// MARK: - 管理面板

/// 工具管理：拖拽或上下箭头排序，眼睛按钮控制显隐。
struct MiniLayoutManager: View {
    @ObservedObject var layout: MiniLayout
    var onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("管理工具")
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                Button("恢复默认") { layout.reset() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.top, 11)
            .padding(.bottom, 7)

            Text("拖动行可排序，眼睛按钮控制是否显示")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 12)
                .padding(.bottom, 8)

            Divider()

            ScrollView {
                VStack(spacing: 0) {
                    ForEach(layout.order) { page in
                        managerRow(page)
                        if page != layout.order.last {
                            Divider().padding(.leading, 40)
                        }
                    }
                }
            }.scrollIndicators(.hidden)
            // 行高 33pt，按页数撑开，不用滚动也不留空。
            .frame(height: CGFloat(layout.order.count) * 33 + 4)

            Divider()

            HStack {
                Spacer()
                Button("完成") { onClose() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
        }
        .frame(width: 292)
    }

    private func managerRow(_ page: MiniPage) -> some View {
        let isHidden = layout.isHidden(page)
        let idx = layout.order.firstIndex(of: page) ?? 0
        return HStack(spacing: 8) {
            Icon.drag.body(size: 12)
                .foregroundStyle(.quaternary)
                .frame(width: 12)

            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(page.tint.gradient)
                page.icon.body(size: 11).foregroundStyle(.white)
            }
            .frame(width: 22, height: 22)

            Text(page.label)
                .font(.system(size: 12))
                .foregroundStyle(isHidden ? .tertiary : .primary)

            Spacer()

            Button { layout.step(page, by: -1) } label: {
                Icon.upArrow.body(size: 9)
                    .foregroundStyle(.tertiary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(idx == 0)
            .help("上移")

            Button { layout.step(page, by: 1) } label: {
                Icon.downArrow.body(size: 9)
                    .foregroundStyle(.tertiary)
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(idx == layout.order.count - 1)
            .help("下移")

            Button { layout.toggleHidden(page) } label: {
                (isHidden ? Icon.eyeOff : Icon.eye).body(size: 12)
                    .foregroundStyle(isHidden ? Color.secondary : Palette.accent)
                    .frame(width: 20, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isHidden ? "显示" : "隐藏")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .contentShape(Rectangle())
        .onDrag {
            layout.dragging = page
            return NSItemProvider(object: page.rawValue as NSString)
        }
        .onDrop(of: [.text], delegate: MiniReorderDrop(target: page, layout: layout))
    }
}

/// 拖拽落点：进入目标行时即交换位置，手感跟系统列表一致。
private struct MiniReorderDrop: DropDelegate {
    let target: MiniPage
    let layout: MiniLayout

    func dropEntered(info: DropInfo) {
        guard let from = layout.dragging, from != target else { return }
        layout.move(from: from, to: target)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        layout.dragging = nil
        return true
    }
}
