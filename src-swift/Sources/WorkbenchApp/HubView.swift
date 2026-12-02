import CoreKit
import SwiftUI
import AppKit

/// 中枢首页能跳去的地方。
enum HubDestination {
    case todo, memo, transfer, monitor, feeds, watch, collaborate
}

// MARK: - 中枢首页
//
// v0.6.25：改成**模块化小组件**布局（对齐 iOS / macOS 小组件的心智）。
//
// - 首页不再写死四张卡，而是一组可增删、可换尺寸、可拖动排序的小组件；
// - 每个小组件都是一块功能的「窗口」：待办、订阅、便签、局域网、资源、天气、
//   黄历、快捷入口、曲线、一起看、传文件、AI；诗词固定在页头问候语下面，
//   日期/黄历/天气从「协作」搬到了这里（协作只做聊天）；
// - 布局落 UserDefaults，首次给一套默认排版，随时可以恢复默认。

struct HubView: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var feeds = FeedsStore.shared
    @ObservedObject private var monitor = SystemMonitor.shared
    @ObservedObject private var layoutStore = HubLayoutStore.shared
    @Environment(\.layout) private var layout

    var onGo: (HubDestination) -> Void

    @State private var todos: [TodoItem] = TodoCache.items
    @AppStorage("ui.showPoem") private var showPoem = true
    @State private var editing = false
    @State private var picking = false
    /// 正在拖着跑的卡片（nil = 没在拖）。拖动全程卡片跟着指针连续移动。
    @State private var drag: HubDragState?
    /// 拖角调尺寸的会话：拖动中卡片 frame 逐帧跟指针，松手吸附到最近格档。
    @State private var resize: HubResizeState?

    private var open: [TodoItem] { todos.filter { $0.deletedAt == nil && !$0.done } }
    private var overdue: [TodoItem] {
        open.filter { (TodoDue.parse($0.due).map { $0 < Date() }) ?? false }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: layout.gap) {
                header
                grid
                if editing { editFooter }
            }
            .padding(.horizontal, layout.pagePad)
            .padding(.top, Metric.titlebarInset - 4)
            .padding(.bottom, Space.xxl)
            .frame(maxWidth: layout.contentMax)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .scrollIndicators(.hidden)
        .task { await reload() }
        // 中枢要显示 CPU/内存/磁盘，必须让采样器跑起来；离开中枢就停，省电。
        .onAppear { monitor.start(); ensureWarmLine() }
        // 每分钟看一眼时段变没变；没变不换句，避免随机句自己抖。
        .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { _ in ensureWarmLine() }
        .onDisappear { monitor.stop() }
        .onReceive(NotificationCenter.default.publisher(for: .todoChangedRemote)) { _ in
            Task { await reload() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .hubMoveWidget)) { note in
            guard let payload = note.object as? (HubWidgetKind, Int) else { return }
            withAnimation(Motion.layout) { layoutStore.move(payload.0, by: payload.1) }
        }
        .sheet(isPresented: $picking) {
            HubWidgetPicker()
                .environmentObject(store)
        }
    }

    // MARK: 页头

    private var header: some View {
        HStack(alignment: .top, spacing: Space.xl) {
            VStack(alignment: .leading, spacing: Space.m) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(greeting).font(Type.display)
                    // 问候语下面先来一句按时间段变的贴心话，再接诗词。
                    // 字号层次：贴心话(15) > 诗句(12.5 衬线) < 问候语大字。
                    Text(warmLine)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    // 诗词用宋体（衬线）呈现「文气」，与贴心话拉开一档字号。
                    if showPoem, !store.poem.isEmpty {
                        Text(store.poem)
                            .font(.system(size: 12.5, design: .serif))
                            .italic()
                            .foregroundStyle(.secondary.opacity(0.85))
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack(spacing: Space.s) {
                    summaryPill
                    if !overdue.isEmpty {
                        Chip(text: "\(overdue.count) 项已逾期", tint: Palette.danger)
                    }
                    if !store.otherPeers.isEmpty || feeds.newCount > 0 {
                        dot
                        statusLine
                    }
                }
            }
            Spacer(minLength: Space.l)
            // 右侧一列：编辑/添加按钮在上，黄历小块贴在诗句那一行的最右边。
            VStack(alignment: .trailing, spacing: Space.m) {
                HStack(spacing: Space.s) {
                    Button {
                        withAnimation(Motion.snap) { editing.toggle() }
                        if !editing { picking = false }
                    } label: {
                        HStack(spacing: 4) {
                            Icon.settings.body(size: 9)
                            Text(editing ? "完成" : "编辑")
                                .font(Type.caption)
                        }
                        .padding(.horizontal, Space.m)
                        .frame(height: 24)
                        .background(Capsule().fill(editing ? Palette.accent.opacity(0.16)
                                                          : Color.primary.opacity(0.05)))
                        .foregroundStyle(editing ? Palette.accent : Color.secondary)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help(editing ? "退出编辑" : "编辑中枢布局：换尺寸、删除、拖动排序")

                    Button { picking = true } label: {
                        Icon.plus.body(size: 10)
                            .foregroundStyle(Palette.accent)
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(Palette.accent.opacity(0.12)))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("添加小组件")
                }
                .padding(.top, 4)

                HeaderAlmanacChip()
                    .environmentObject(store)
                    .frame(maxWidth: 250)
                    .padding(.top, 2)
            }
            .frame(maxWidth: 260)
        }
        .padding(.bottom, Space.xs)
    }

    @ViewBuilder
    private var summaryPill: some View {
        // 没有待办时不再占一行字（空着比一句「没事」更干净）。
        if !open.isEmpty {
            Button { onGo(.todo) } label: {
                HStack(spacing: Space.xs) {
                    Text("\(open.count) 项待办在等你")
                        .font(Type.callout)
                        .foregroundStyle(.secondary)
                    Icon.chevron.body(size: 9).foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("打开待办")
        }
    }

    private var statusLine: some View {
        HStack(spacing: Space.s) {
            if !store.otherPeers.isEmpty {
                Button { onGo(.collaborate) } label: {
                    Text("\(store.otherPeers.count) 台设备在线")
                        .font(Type.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("打开协作")
                dot
            }
            if feeds.newCount > 0 {
                Button { onGo(.feeds) } label: {
                    Text("\(feeds.newCount) 条新内容")
                        .font(Type.caption)
                        .foregroundStyle(Palette.warn)
                }
                .buttonStyle(.plain)
                .help("打开订阅")
            } else {
                Text("\(feeds.items.count) 条内容已缓存")
                    .font(Type.caption)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var dot: some View {
        Circle().fill(Color.primary.opacity(0.22)).frame(width: 2.5, height: 2.5)
    }

    /// 按时间段分问候 + 一池贴心话（随机出一句，衔接问候语气）。
    /// 独立天气卡已下架：天气直接并进问候语（「晚上好，当前所在 xx 天气 0°」）。
    private var dayPhase: (title: String, warms: [String]) {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5..<11: return ("早上好", [
            "新的一天，慢慢来，不着急。",
            "清晨的风不错，先喝口温水。",
            "今天也要照顾好自己呀。",
            "太阳出来了，心情也跟着亮了。",
            "把第一件事做顺，今天就赢了一半。"
        ])
        case 11..<14: return ("中午好", [
            "忙了一上午，记得好好吃饭。",
            "中午眯一会儿，下午更有精神。",
            "饭要好好吃，事要慢慢做。",
            "留十分钟给自己，晒晒太阳。",
            "别对付午饭，你值得好好一餐。"
        ])
        case 14..<18: return ("下午好", [
            "泡杯茶，让节奏慢下来。",
            "下午容易犯困，起来走两步。",
            "顺手理理桌面，思路也会清爽。",
            "再撑一会儿，傍晚就不远了。",
            "累了就歇口气，不着急。"
        ])
        case 18..<23: return ("晚上好", [
            "今天辛苦了，做点喜欢的事吧。",
            "夜色不错，适合放松一下。",
            "没做完的事先放放，明天更有劲。",
            "吃点好的，犒劳一下今天。",
            "今晚早点收工，给自己留点空闲。"
        ])
        default: return ("夜深了", [
            "放下一天的疲惫，早点休息。",
            "夜深了，手机可以放下了。",
            "好觉比什么都重要，去睡吧。",
            "明天还有力气，今晚先睡好。",
            "被子盖好，晚安。"
        ])
        }
    }

    /// 问候语主行：天气取得到就并进来（「晚上好，当前所在海淀天气 0°」），
    /// 取不到就退回纯问候，不让页头空着等天气。
    private var greeting: String {
        let base = dayPhase.title
        if let w = store.weatherNow {
            return "\(base)，当前所在\(w.place)天气 \(w.tempText)"
        }
        return base
    }

    /// 贴心话：进中枢页时从池子里随机挑一句；时段切换（早→午→晚→深夜）后再换一句。
    @State private var warmLine = ""
    @State private var warmPhaseKey = ""
    private func ensureWarmLine() {
        let key = dayPhase.title
        if key != warmPhaseKey || warmLine.isEmpty {
            warmPhaseKey = key
            warmLine = dayPhase.warms.randomElement() ?? ""
        }
    }

    // MARK: 小组件网格（一行四格，卡片可竖向占两行）

    /// 单行的标准高度。
    private var cellH: CGFloat { layout.isCompact ? 148 : 158 }

    private var grid: some View {
        GeometryReader { geo in
            let unit = max((geo.size.width - layout.gap * 3) / 4, 40)
            let rowStep = cellH + layout.gap
            // 拖动中（未落定）时，被拖的卡不参与装箱 —— 其余卡片先合拢，
            // 被拖的卡由「浮起来的副本」带着跟指针走。
            let floating = drag?.settling != true ? drag?.kind : nil
            let flowPos = HubGrid.pack(layoutStore.items.filter { $0.kind != floating })
            let fullPos = HubGrid.pack(layoutStore.items)

            ZStack(alignment: .topLeading) {
                // 动画层：网格本体。重排/换尺寸的弹簧都只作用于这一层。
                ZStack(alignment: .topLeading) {
                    ForEach(layoutStore.items) { item in
                        if let p = slot(for: item, flowPos: flowPos, fullPos: fullPos) {
                            cardView(item,
                                     pos: p,
                                     unit: unit,
                                     rowStep: rowStep,
                                     invisible: drag?.kind == item.kind)
                        }
                    }
                }
                .animation(Motion.layout,
                           value: posKey(flowPos, items: layoutStore.items.filter { $0.kind != floating }))
                // 浮层放在动画层**外面**：位移每帧直赋逐帧跟手；
                // 重排动画帧也不会把它往槽位方向「拽」（v6.30 抖动修复点）。
                if let d = drag, let item = layoutStore.items.first(where: { $0.kind == d.kind }) {
                    floatingCard(item, d: d, unit: unit, rowStep: rowStep)
                }
            }
        }
        .frame(height: gridHeight)
    }

    /// 容器高度：按完整装箱的行数算，拖动期间不抖。
    private var gridHeight: CGFloat {
        let fullPos = HubGrid.pack(layoutStore.items)
        let rows = HubGrid.rows(of: fullPos, items: layoutStore.items)
        return CGFloat(rows) * cellH + CGFloat(max(rows - 1, 0)) * layout.gap
    }

    /// 每张卡的槽位：正常走装箱结果；拖动中的卡停在自己被拿起时的位置（隐形接手势）。
    private func slot(for item: HubWidgetItem,
                      flowPos: [String: HubGridPos],
                      fullPos: [String: HubGridPos]) -> HubGridPos? {
        if let d = drag, d.kind == item.kind {
            return d.settling ? fullPos[item.kind.rawValue] : HubGridPos(col: d.originCol, row: d.originRow)
        }
        return flowPos[item.kind.rawValue] ?? fullPos[item.kind.rawValue]
    }

    /// 动画键：所有卡片的槽位 + 尺寸拼成一个字符串，任何一处变化都会触发重排动画。
    private func posKey(_ pos: [String: HubGridPos], items: [HubWidgetItem]) -> String {
        items.map { item -> String in
            let p = pos[item.kind.rawValue]
            return "\(item.kind.rawValue):\(p?.col ?? -1),\(p?.row ?? -1),\(item.size.rawValue)"
        }
        .joined(separator: "|")
    }

    private func cardView(_ item: HubWidgetItem,
                          pos: HubGridPos,
                          unit: CGFloat,
                          rowStep: CGFloat,
                          invisible: Bool) -> some View {
        // 拖角调尺寸中：宽高逐帧直赋跟随指针（不经过动画），松手才吸附到格档。
        let r = resize?.kind == item.kind ? resize : nil
        let cellW = CGFloat(item.size.w) * unit + CGFloat(item.size.w - 1) * layout.gap
        let cellHgt = item.size.height(rowH: cellH, gap: layout.gap)
        let width = r.map { max(unit, $0.baseW + $0.tx) } ?? cellW
        let height = r.map { max(cellH, $0.baseH + $0.ty) } ?? cellHgt
        let x = CGFloat(pos.col) * (unit + layout.gap)
        let y = CGFloat(pos.row) * rowStep
        let shell = HubWidgetShell(item: item,
                                   subtitle: subtitle(for: item.kind),
                                   editing: editing,
                                   onOpen: { open(item.kind) },
                                   onCycleSize: { withAnimation(Motion.layout) { layoutStore.cycleSize(item.kind) } },
                                   onRemove: { withAnimation(Motion.layout) { layoutStore.remove(item.kind) } }) {
            HubWidgetBody(item: item, onGo: onGo)
        }
        return Group {
            if editing {
                // 拖动（换位 + 拖角调尺寸）只在编辑态开放：
                // 平时卡片就是内容，误拖会打断点开 / 滚动，也不怕布局被无意打乱。
                shell
                    .overlay(alignment: .bottomTrailing) {
                        HubResizeHandle(
                            onStart: {
                                // 记下按下那一刻的格档宽高（连续调尺寸的基准）。
                                resize = HubResizeState(kind: item.kind, baseW: cellW, baseH: cellHgt)
                            },
                            onChanged: { t in
                                resize?.tx = t.width
                                resize?.ty = t.height
                            },
                            onCommit: { t in
                                commitResize(item, translation: t, unit: unit)
                            },
                            previewLabel: { t in
                                targetSize(item, translation: t, unit: unit).label
                            }
                        )
                        .padding(7)
                    }
                    .gesture(cardDrag(item: item, width: cellW, height: cellHgt, unit: unit, rowStep: rowStep))
            } else {
                shell
            }
        }
        .frame(width: width, height: height)
        .offset(x: x, y: y)
        // 拖动中本体隐形但留着接手势（浮层在它上面动）；松手落定后原样显形。
        .opacity(invisible ? 0 : 1)
    }

    /// 按当前位移算出的目标格档（用于气泡显示与松手吸附）。
    private func targetSize(_ item: HubWidgetItem, translation: CGSize, unit: CGFloat) -> HubWidgetSize {
        let baseW = resize?.baseW ?? 0
        let baseH = resize?.baseH ?? 0
        let cw = max(unit, baseW + translation.width)
        let ch = max(cellH, baseH + translation.height)
        let w = max(1, min(CoreGrid.columns, Int(((cw + layout.gap) / (unit + layout.gap)).rounded())))
        let h = max(1, min(2, Int(((ch + layout.gap) / (cellH + layout.gap)).rounded())))
        return HubWidgetSize(w: w, h: h)
    }

    /// 松手吸附：从连续 frame 落到最近的格档。格档没变就只收会话，不动布局。
    private func commitResize(_ item: HubWidgetItem, translation: CGSize, unit: CGFloat) {
        defer { resize = nil }
        guard resize?.kind == item.kind else { return }
        let size = targetSize(item, translation: translation, unit: unit)
        guard size != item.size else { return }
        // posKey 含尺寸 → 卡片以弹簧从连续宽度滑回格档宽度，收尾干净。
        withAnimation(Motion.layout) { layoutStore.setSize(item.kind, size) }
    }

    /// 拖动中的浮层副本：位置 = 拿起时的槽位 + 指针位移，逐帧跟随。
    /// 果冻挤压：放大一档 + 沿运动方向拉伸、垂直方向压扁（幅度随速度），
    /// 松手落定时反向轻压一下再弹回 —— 被「捏起来」的实体感。
    private func floatingCard(_ item: HubWidgetItem, d: HubDragState, unit: CGFloat, rowStep: CGFloat) -> some View {
        let width = CGFloat(item.size.w) * unit + CGFloat(item.size.w - 1) * layout.gap
        let height = item.size.height(rowH: cellH, gap: layout.gap)
        let speed = min(sqrt(d.vx * d.vx + d.vy * d.vy) / 2200, 0.055)
        let horizontal = abs(d.vx) >= abs(d.vy)
        let sx: CGFloat = d.settling ? 1.0 : 1.02 + (horizontal ? speed : -speed * 0.55)
        let sy: CGFloat = d.settling ? 0.982 : 1.02 + (horizontal ? -speed * 0.55 : speed)
        return HubWidgetShell(item: item,
                              subtitle: subtitle(for: item.kind),
                              editing: editing,
                              lifted: true,
                              onOpen: nil,
                              onCycleSize: {},
                              onRemove: {}) {
            HubWidgetBody(item: item, onGo: onGo)
        }
        .frame(width: width, height: height)
        .offset(x: d.originX + d.tx, y: d.originY + d.ty)
        .scaleEffect(x: sx, y: sy)
        .animation(Motion.snap, value: d.settling)
        .zIndex(20)
        .allowsHitTesting(false)
    }

    // MARK: 实时拖动换位（仅编辑态）

    /// 动画触发条件（备查）：
    /// 1. 指针位移每帧直接赋给浮层 → 浮层连续跟随，不经过动画；
    /// 2. 悬停格换算出的**目标顺序**与当前顺序不同 → withAnimation(Motion.layout)
    ///    实时重排其余卡片（弹簧 0.34s），它们连续滑开让位；
    /// 3. 松手 → 浮层用同一条弹簧回到自己（已重排后）的槽位，落定后浮层移除。
    ///
    /// 防抖（v6.30）：目标顺序一律以**拿起那一刻的快照**为基准计算（desiredOrder），
    /// 同一指针位置永远得到同一顺序 —— 重排之后顺序变了也不会把目标算到另一个值，
    /// 从根上消灭「卡片在两个位置之间来回抽搐」。
    private func cardDrag(item: HubWidgetItem, width: CGFloat, height: CGFloat,
                          unit: CGFloat, rowStep: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { v in
                // 拖角调尺寸进行中：换位手势让路（右下角是手柄的地盘）。
                if resize != nil { return }
                if drag == nil {
                    // 边界处理：右下角是「拖角调尺寸」手柄的地盘，
                    // 从那里开始的拖动不做换位，避免一边变大一边跑。
                    if v.startLocation.x > width - 26, v.startLocation.y > height - 26 { return }
                    // 记下拿起那一刻的槽位、坐标与卡片顺序（重排目标的基准）。
                    let flowPos = HubGrid.pack(layoutStore.items)
                    guard let p = flowPos[item.kind.rawValue] else { return }
                    drag = HubDragState(
                        kind: item.kind,
                        originCol: p.col, originRow: p.row,
                        originX: CGFloat(p.col) * (unit + layout.gap),
                        originY: CGFloat(p.row) * rowStep,
                        orderSnapshot: layoutStore.items.map(\.kind))
                }
                guard drag?.kind == item.kind, drag?.settling != true else { return }
                // 果冻挤压的输入：本次事件相对上次的位移增量（速度）。
                drag?.vx = v.translation.width - (drag?.tx ?? 0)
                drag?.vy = v.translation.height - (drag?.ty ?? 0)
                // 浮层逐帧跟指针：不包动画，直接赋值 —— 移动过程连续可见。
                drag?.tx = v.translation.width
                drag?.ty = v.translation.height
                guard let desired = desiredOrder(for: item,
                                                 translation: v.translation,
                                                 unit: unit, rowStep: rowStep) else { return }
                if layoutStore.items.map(\.kind) != desired {
                    withAnimation(Motion.layout) { layoutStore.reorder(desired) }
                }
            }
            .onEnded { _ in
                settleDrag(unit: unit, rowStep: rowStep)
            }
    }

    /// 拖动落定：浮层用弹簧滑回自己最终的槽位，落定后移除浮层、本体显形。
    private func settleDrag(unit: CGFloat, rowStep: CGFloat) {
        guard let d = drag, !d.settling else { return }
        let fullPos = HubGrid.pack(layoutStore.items)
        guard let p = fullPos[d.kind.rawValue] else { drag = nil; return }
        let homeX = CGFloat(p.col) * (unit + layout.gap)
        let homeY = CGFloat(p.row) * rowStep
        withAnimation(Motion.layout) {
            drag?.tx = homeX - d.originX
            drag?.ty = homeY - d.originY
            drag?.settling = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            if drag?.kind == d.kind, drag?.settling == true { drag = nil }
        }
    }

    /// 目标顺序：以拿起那一刻的快照为基准，把被拖卡插到悬停格对应的位置。
    /// 其余卡片的位置也按快照（不含被拖卡）装箱 —— 与当前顺序无关，天然幂等。
    private func desiredOrder(for item: HubWidgetItem,
                              translation: CGSize,
                              unit: CGFloat, rowStep: CGFloat) -> [HubWidgetKind]? {
        guard let d = drag else { return nil }
        let others = d.orderSnapshot.filter { $0 != item.kind }
        guard !others.isEmpty else { return nil }
        let byKind = Dictionary(uniqueKeysWithValues: layoutStore.items.map { ($0.kind, $0) })
        let othersItems = others.compactMap { byKind[$0] }
        let pos = HubGrid.pack(othersItems)
        let cellX = unit + layout.gap
        let tCol = max(0, min(CoreGrid.columns - item.size.w,
                              d.originCol + Int((translation.width / cellX).rounded())))
        let tRow = max(0, d.originRow + Int((translation.height / rowStep).rounded()))
        let order = tRow * CoreGrid.columns + tCol
        let index = others.filter { (pos[$0.rawValue]?.order ?? .max) < order }.count
        return Array(others[0..<index]) + [item.kind] + Array(others[index...])
    }

    private func subtitle(for kind: HubWidgetKind) -> String {
        switch kind {
        case .todo: return open.isEmpty ? "清空了" : "\(open.count) 项未完成"
        case .feeds: return feeds.newCount > 0 ? "\(feeds.newCount) 条未看" : "\(feeds.items.count) 条已缓存"
        case .device: return store.otherPeers.isEmpty ? "只看到本机" : "\(store.otherPeers.count) 台在线"
        case .system: return "\(monitor.cores) 核"
        case .memo: return MemoStore.shared.memos.isEmpty ? "" : "\(MemoStore.shared.memos.count) 张"
        case .monitor: return "近 90 秒"
        case .ai: return store.aiProfiles.isEmpty ? "" : "\(store.aiProfiles.count) 个"
        default: return ""
        }
    }

    /// 点卡片：能直接进对应页面。
    private func open(_ kind: HubWidgetKind) {
        switch kind {
        case .todo: onGo(.todo)
        case .feeds: onGo(.feeds)
        case .memo: onGo(.memo)
        case .device, .ai: onGo(.collaborate)
        case .system, .monitor: onGo(.monitor)
        case .watch: onGo(.watch)
        case .transfer: onGo(.transfer)
        case .quick:
            break   // 本身就是内容，不跳转
        }
    }

    // MARK: 编辑态页脚

    private var editFooter: some View {
        HStack(spacing: Space.m) {
            Text("拖动卡片可排序 · 左上角胶囊换跨度（一格～整行） · 右上角叉号删除")
                .font(Type.caption)
                .foregroundStyle(.tertiary)
            Spacer(minLength: Space.m)
            Button {
                withAnimation(Motion.layout) { layoutStore.reset() }
            } label: {
                Text("恢复默认布局")
                    .font(Type.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, Space.m)
                    .frame(height: 24)
                    .background(Capsule().fill(Color.primary.opacity(0.05)))
            }
            .buttonStyle(.plain)
        }
        .padding(.top, Space.xs)
    }

    // MARK: 数据

    private func reload() async {
        if let list: [TodoItem] = try? await store.apiCall("/api/todos") {
            todos = list
            TodoCache.items = list
            TodoCache.loaded = true
            TodoReminder.shared.reschedule(list)
        }
    }
}

// MARK: - 添加小组件

/// 一个轻量选择面板：列出还没加进布局的小组件，点一下就加到末尾。
struct HubWidgetPicker: View {
    @ObservedObject private var layoutStore = HubLayoutStore.shared
    @Environment(\.dismiss) private var dismiss

    private let columns = [GridItem(.flexible(), spacing: Space.m),
                           GridItem(.flexible(), spacing: Space.m)]

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("添加小组件").font(Type.heading)
                    Text("共 \(HubWidgetKind.allCases.count) 个可用功能，已放 \(layoutStore.items.count) 个")
                        .font(Type.caption)
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                Button("完成") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }

            ScrollView {
                if layoutStore.available.isEmpty {
                    Text("所有小组件都已经在中枢上了。")
                        .font(Type.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, Space.xxl)
                } else {
                    LazyVGrid(columns: columns, spacing: Space.m) {
                        ForEach(layoutStore.available) { kind in
                            tile(kind)
                        }
                    }
                }
            }
            .scrollIndicators(.hidden)

            Divider()
            HStack {
                Text("布局会自动保存，随时可以恢复默认。")
                    .font(Type.caption)
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("恢复默认布局") {
                    withAnimation(Motion.layout) { layoutStore.reset() }
                }
                .buttonStyle(.plain)
                .font(Type.caption)
                .foregroundStyle(Palette.accent)
            }
        }
        .padding(Space.xl)
        .frame(width: 520, height: 480)
    }

    private func tile(_ kind: HubWidgetKind) -> some View {
        Button {
            withAnimation(Motion.layout) { layoutStore.add(kind) }
        } label: {
            HStack(alignment: .top, spacing: Space.m) {
                ZStack {
                    RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                        .fill(kind.tint.opacity(0.14))
                    kind.icon.body(size: 12).foregroundStyle(kind.tint)
                }
                .frame(width: 26, height: 26)

                VStack(alignment: .leading, spacing: 2) {
                    Text(kind.title).font(Type.callout).fontWeight(.medium)
                    Text(kind.summary)
                        .font(Type.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Icon.plus.body(size: 9).foregroundStyle(kind.tint)
            }
            .padding(Space.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                .fill(Color.primary.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                .strokeBorder(Palette.cardStroke, lineWidth: 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 卡内行

/// 卡片里的一行：统一 32pt 行高、整行可点、悬停底色。
struct HubRow<Content: View>: View {
    var action: (() -> Void)?
    @ViewBuilder var content: () -> Content

    @State private var hot = false

    var body: some View {
        Group {
            if let action {
                Button(action: action) { row }.buttonStyle(.plain)
            } else {
                row
            }
        }
        .onHover { hot = $0 }
    }

    private var row: some View {
        HStack(spacing: 8) { content() }
            .padding(.horizontal, 8)
            .frame(height: 31)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(hot ? Color.primary.opacity(0.05) : Color.clear)
            )
            .contentShape(Rectangle())
    }
}

// MARK: - 快捷按钮

struct QuickAction: View {
    let title: String
    let icon: Icon
    let action: () -> Void

    @State private var hot = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.m) {
                ZStack {
                    RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                        .fill(Palette.accent.opacity(0.12))
                    icon.body(size: 12).foregroundStyle(Palette.accent)
                }
                .frame(width: 22, height: 22)
                Text(title).font(Type.callout)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Space.l)
            .frame(height: 38)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .fill(Palette.raised(scheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    .strokeBorder(hot ? Palette.accent.opacity(0.35) : Palette.cardStroke, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hot = $0 }
    }
}

// MARK: - 内容 · 一起看（左栏说明）

/// 一起看本身是全宽页面（视频需要宽度），左栏只放「怎么用」与当前房间状态。
struct WatchListView: View {
    @ObservedObject private var session = WatchSession.shared
    @EnvironmentObject private var store: Store

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ListHeader(title: "一起看",
                       subtitle: session.connected ? "房间 \(session.roomCode)" : "局域网同看视频",
                       topInset: 4)
            ScrollView {
                VStack(alignment: .leading, spacing: Space.l) {
                    if session.connected {
                        stateBlock
                    } else {
                        VStack(alignment: .leading, spacing: Space.l) {
                            step("1", "开房", "在右侧选「局域网」，点「开一个房间」，拿到 6 位房间码。")
                            step("2", "给地址", "把「你的地址」和房间码发给同看的人。")
                            step("3", "贴视频", "直接贴 m3u8 / mp4 直链；进度、倍速全房间同步。")
                        }
                    }
                    Text("视频流各端直连，服务端只转发进度与聊天，不中转画面。")
                        .font(Type.caption)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, Space.l)
                .padding(.bottom, Space.l)
            }
            .scrollIndicators(.hidden)
        }
    }

    private var stateBlock: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack(spacing: Space.s) {
                Circle().fill(Palette.online).frame(width: 6, height: 6)
                Text(session.users.joined(separator: "、"))
                    .font(Type.callout)
                    .lineLimit(2)
            }
            Text(session.videoTitle.isEmpty ? "还没选片" : session.videoTitle)
                .font(Type.subheading)
                .lineLimit(2)
            Button("退出房间") { session.leave() }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
        .padding(Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Radius.tile, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
    }

    private func step(_ n: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: Space.m) {
            Text(n)
                .font(Type.micro)
                .foregroundStyle(.white)
                .frame(width: 16, height: 16)
                .background(Circle().fill(Palette.accent.opacity(0.8)))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Type.subheading)
                Text(detail)
                    .font(Type.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
